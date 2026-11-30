import AppKit
import ApplicationServices
import Combine
import Foundation

/// AX refcons are registry IDs rather than object pointers. The C callback looks a subscription up
/// and retains it under the lock, so cancelling on any thread can drop it immediately: a callback
/// already in flight on the observer's run loop holds its own reference and never sees freed memory
/// (it may still finish delivering after `cancel()` returns).
internal final class ObserverSubscriptionRegistry: @unchecked Sendable {
    static let shared = ObserverSubscriptionRegistry()

    private let lock = NSLock()
    private var nextID: UInt = 1
    private var subscriptions: [UInt: ObserverSubscription] = [:]

    func insert(_ subscription: ObserverSubscription) -> UInt {
        lock.withLock {
            defer { nextID += 1 }
            subscriptions[nextID] = subscription
            return nextID
        }
    }

    func subscription(for id: UInt) -> ObserverSubscription? {
        lock.withLock { subscriptions[id] }
    }

    func remove(_ id: UInt) {
        // the removed value is released after the lock is dropped: it may hold the last
        // reference to its observer
        let removed = lock.withLock { subscriptions.removeValue(forKey: id) }
        withExtendedLifetime(removed) {}
    }
}

internal final class ObserverSubscription {
    private let lock = NSLock()
    private var callback: Accessibility.Observer.Callback?
    private let observer: Accessibility.Observer
    private let element: Accessibility.Element
    private let notification: CFString

    init(
        observer: Accessibility.Observer,
        element: Accessibility.Element,
        notification: CFString,
        callback: @escaping Accessibility.Observer.Callback
    ) {
        self.observer = observer
        self.element = element
        self.notification = notification
        self.callback = callback
    }

    /// Registers `self` and passes its registry ID to `register` as the AX refcon, returning the
    /// token whose cancellation unregisters it. If `register` throws, it is unregistered immediately.
    func activate(
        _ register: (_ refcon: UnsafeMutableRawPointer) throws -> Void
    ) rethrows -> Accessibility.Observer.Token {
        let id = ObserverSubscriptionRegistry.shared.insert(self)
        do {
            // IDs start at 1, so the pointer is never nil
            // swiftlint:disable:next force_unwrapping
            try register(UnsafeMutableRawPointer(bitPattern: id)!)
        } catch {
            ObserverSubscriptionRegistry.shared.remove(id)
            throw error
        }
        return Accessibility.Observer.Token { self.cancel(id: id) }
    }

    func invoke(with info: [AnyHashable: Any]) {
        let cb = lock.withLock { callback }
        cb?(info)
    }

    private func cancel(id: UInt) {
        let oldCallback: Accessibility.Observer.Callback? = lock.withLock {
            let current = callback
            callback = nil
            return current
        }
        guard oldCallback != nil else { return }

        ObserverSubscriptionRegistry.shared.remove(id)

        // AXObserverRemoveNotification is a cross-process call that can block for the AX messaging
        // timeout, so run it on the observer's run loop instead of the caller's thread. The block
        // captures only the raw AX objects: if that run loop never runs again, dropping the block
        // releases them and nothing leaks.
        let (rawObserver, rawElement, notification) = (observer.raw, element.raw, notification)
        let removeNotification = { _ = AXObserverRemoveNotification(rawObserver, rawElement, notification) }
        let runLoop = observer.runLoop
        if CFEqual(CFRunLoopGetCurrent(), runLoop) {
            removeNotification()
        } else {
            CFRunLoopPerformBlock(runLoop, observer.runLoopMode.rawValue, removeNotification)
            CFRunLoopWakeUp(runLoop)
        }
    }
}

private func observerCallback(
    observer _: AXObserver,
    element: AXUIElement,
    notification _: CFString,
    info: CFDictionary,
    context: UnsafeMutableRawPointer?
) {
    guard let context,
          let subscription = ObserverSubscriptionRegistry.shared.subscription(for: UInt(bitPattern: context))
    else { return }
    var dict = info as? [AnyHashable: Any] ?? [:]
    // Include the element that triggered the notification
    dict["AXUIElement"] = Accessibility.Element(raw: element)
    subscription.invoke(with: dict)
}

internal final class ObserverPool: @unchecked Sendable {
    static let shared = ObserverPool()

    private struct Key: Hashable {
        let pid: pid_t
        let runLoop: ObjectIdentifier
        let mode: String
    }

    private struct WeakBox {
        weak var observer: Accessibility.Observer?
    }

    private let lock = NSLock()
    private var entries: [Key: WeakBox] = [:]

    func observer(
        pid: pid_t,
        on runLoop: RunLoop,
        mode: RunLoop.Mode,
        file: StaticString,
        line: UInt
    ) throws -> Accessibility.Observer {
        let key = Key(pid: pid, runLoop: ObjectIdentifier(runLoop.getCFRunLoop()), mode: mode.rawValue)
        if let existing = lock.withLock({ entries[key]?.observer }) {
            return existing
        }
        let created = try Accessibility.Observer(pid: pid, on: runLoop, mode: mode, file: file, line: line)
        return lock.withLock {
            if let existing = entries[key]?.observer {
                return existing
            }
            if entries.count >= 32 {
                entries = entries.filter { $0.value.observer != nil }
            }
            entries[key] = WeakBox(observer: created)
            return created
        }
    }
}

extension Accessibility {
    public struct Notification: AccessibilityPhantomName, @unchecked Sendable {
        public let value: String
        public let cfValue: CFString

        public init(_ value: String) {
            self.value = value
            self.cfValue = value as CFString
        }

        public init(_ cfString: CFString) {
            self.value = cfString as String
            self.cfValue = cfString
        }
    }

    public final class Observer {
        public final class Token: Cancellable {
            private let lock = NSLock()
            private var removeAction: (() -> Void)?

            internal init(remove: @escaping () -> Void) {
                self.removeAction = remove
            }

            public func cancel() {
                let action: (() -> Void)? = lock.withLock {
                    let current = removeAction
                    removeAction = nil
                    return current
                }
                action?()
            }

            deinit {
                cancel()
            }
        }

        public typealias Callback = (_ info: [AnyHashable: Any]) -> Void

        internal let raw: AXObserver
        internal let runLoop: CFRunLoop
        internal let runLoopMode: CFRunLoopMode

        // no need to retain the entire observer so long as the individual
        // tokens are retained
        public init(
            pid: pid_t,
            on runLoop: RunLoop = .current,
            mode: RunLoop.Mode = .common,
            file: StaticString = #fileID,
            line: UInt = #line
        ) throws {
            var raw: AXObserver?
            try check(AXObserverCreateWithInfoCallback(pid, observerCallback, &raw), file: file, line: line)
            guard let raw = raw else {
                throw AccessibilityError(.failure, file: file, line: line)
            }
            self.raw = raw
            self.runLoop = runLoop.getCFRunLoop()
            self.runLoopMode = CFRunLoopMode(rawValue: mode.rawValue as CFString)

            let src = AXObserverGetRunLoopSource(raw)
            CFRunLoopAddSource(self.runLoop, src, self.runLoopMode)
        }

        deinit {
            let src = AXObserverGetRunLoopSource(raw)
            CFRunLoopRemoveSource(runLoop, src, runLoopMode)
        }

        // the token must be retained
        public func observe(
            _ notification: Notification,
            for element: Element,
            file: StaticString = #fileID,
            line: UInt = #line,
            callback: @escaping Callback
        ) throws -> Token {
            try observe(cfNotification: notification.cfValue, for: element, file: file, line: line, callback: callback)
        }

        public func observe(
            _ notification: KeyPath<Notification.Type, Notification>,
            for element: Element,
            file: StaticString = #fileID,
            line: UInt = #line,
            callback: @escaping Callback
        ) throws -> Token {
            try observe(
                Notification.self[keyPath: notification],
                for: element,
                file: file,
                line: line,
                callback: callback
            )
        }

        @_disfavoredOverload
        public func observe(
            _ notification: NSAccessibility.Notification,
            for element: Element,
            file: StaticString = #fileID,
            line: UInt = #line,
            callback: @escaping Callback
        ) throws -> Token {
            try observe(cfNotification: notification.rawValue as CFString, for: element, file: file, line: line, callback: callback)
        }

        private func observe(
            cfNotification cfNotif: CFString,
            for element: Element,
            file: StaticString,
            line: UInt,
            callback: @escaping Callback
        ) throws -> Token {
            let subscription = ObserverSubscription(
                observer: self,
                element: element,
                notification: cfNotif,
                callback: callback
            )
            return try subscription.activate { refcon in
                try check(AXObserverAddNotification(raw, element.raw, cfNotif, refcon), file: file, line: line)
            }
        }
    }
}

extension NSAccessibility.Notification {
    public init(from accessibilityNotification: Accessibility.Notification) {
        self.init(rawValue: accessibilityNotification.value)
    }
}

extension Accessibility.Element {
    // the token must be retained
    public func observe(
        _ notification: Accessibility.Notification,
        on runLoop: RunLoop = .current,
        mode: RunLoop.Mode = .common,
        file: StaticString = #fileID,
        line: UInt = #line,
        callback: @escaping Accessibility.Observer.Callback
    ) throws -> Accessibility.Observer.Token {
        let pid = try pid(file: file, line: line)
        do {
            return try ObserverPool.shared
                .observer(pid: pid, on: runLoop, mode: mode, file: file, line: line)
                .observe(notification, for: self, file: file, line: line, callback: callback)
        } catch let error as AccessibilityError where error.code == .notificationAlreadyRegistered {
            // One AXObserver accepts each (element, notification) pair only once, so a second
            // subscription to the same pair gets its own observer, as every subscription did before
            // pooling. Its token keeps that observer alive and cancels independently.
            return try Accessibility.Observer(pid: pid, on: runLoop, mode: mode, file: file, line: line)
                .observe(notification, for: self, file: file, line: line, callback: callback)
        }
    }

    public func observe(
        _ notification: KeyPath<Accessibility.Notification.Type, Accessibility.Notification>,
        on runLoop: RunLoop = .current,
        mode: RunLoop.Mode = .common,
        file: StaticString = #fileID,
        line: UInt = #line,
        callback: @escaping Accessibility.Observer.Callback
    ) throws -> Accessibility.Observer.Token {
        try observe(
            Accessibility.Notification.self[keyPath: notification],
            on: runLoop,
            mode: mode,
            file: file,
            line: line,
            callback: callback
        )
    }

    // the token must be retained
    @_disfavoredOverload
    public func observe(
        _ notification: NSAccessibility.Notification,
        on runLoop: RunLoop = .current,
        mode: RunLoop.Mode = .common,
        file: StaticString = #fileID,
        line: UInt = #line,
        callback: @escaping Accessibility.Observer.Callback
    ) throws -> Accessibility.Observer.Token {
        try observe(
            Accessibility.Notification(notification.rawValue),
            on: runLoop,
            mode: mode,
            file: file,
            line: line,
            callback: callback
        )
    }

    public func publisher(
        for notification: Accessibility.Notification,
        on runLoop: RunLoop = .current,
        mode: RunLoop.Mode = .common,
        file: StaticString = #fileID,
        line: UInt = #line,
        callback: @escaping Accessibility.Observer.Callback
    ) throws -> AnyCancellable {
        AnyCancellable(try observe(notification, on: runLoop, mode: mode, file: file, line: line, callback: callback))
    }

    public func publisher(
        for notification: KeyPath<Accessibility.Notification.Type, Accessibility.Notification>,
        on runLoop: RunLoop = .current,
        mode: RunLoop.Mode = .common,
        file: StaticString = #fileID,
        line: UInt = #line,
        callback: @escaping Accessibility.Observer.Callback
    ) throws -> AnyCancellable {
        try publisher(
            for: Accessibility.Notification.self[keyPath: notification],
            on: runLoop,
            mode: mode,
            file: file,
            line: line,
            callback: callback
        )
    }

    @_disfavoredOverload
    public func publisher(
        for notification: NSAccessibility.Notification,
        on runLoop: RunLoop = .current,
        mode: RunLoop.Mode = .common,
        file: StaticString = #fileID,
        line: UInt = #line,
        callback: @escaping Accessibility.Observer.Callback
    ) throws -> AnyCancellable {
        AnyCancellable(try observe(notification, on: runLoop, mode: mode, file: file, line: line, callback: callback))
    }
}
