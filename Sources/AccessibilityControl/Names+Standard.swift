import AppKit
import ApplicationServices

// refer to AXAttributeConstants.h
// https://gist.github.com/p6p/24fbac5d12891fcfffa2b53761f4343e
// https://developer.apple.com/documentation/applicationservices/axattributeconstants_h/miscellaneous_defines
// https://github.com/tmandry/AXSwift/blob/main/Sources/Constants.swift

private enum CachedStandardNames {
    typealias AttributeName<T> = Accessibility.Names.AttributeName<T>
    typealias MutableAttributeName<T> = Accessibility.Names.MutableAttributeName<T>
    typealias ActionName = Accessibility.Names.ActionName

    static let rows = AttributeName<[Accessibility.Element]>(kAXRowsAttribute)
    static let children = AttributeName<[Accessibility.Element]>(kAXChildrenAttribute)
    static let childrenInNavigationOrder = AttributeName<[Accessibility.Element]>(
        NSAccessibility.Attribute.childrenInNavigationOrderAttribute.rawValue
    )
    static let selectedChildren = AttributeName<[Accessibility.Element]>(kAXSelectedChildrenAttribute)
    static let linkedElements = AttributeName<[Accessibility.Element]>(kAXLinkedUIElementsAttribute)
    static let sections = AttributeName<[[String: CFTypeRef]]>("AXSections")
    static let parent = AttributeName<Accessibility.Element>(kAXParentAttribute)
    static let valueDescription = AttributeName<Any>(kAXValueDescriptionAttribute)

    static let isExpanded = AttributeName<Bool>(kAXExpandedAttribute)
    static let isHidden = AttributeName<Bool>(kAXHiddenAttribute)

    static let className = AttributeName<String>("AXClassName")

    static let value = MutableAttributeName<Any>(kAXValueAttribute)
    static let placeholderValue = AttributeName<String>(kAXPlaceholderValueAttribute)

    static let position = MutableAttributeName<CGPoint>(kAXPositionAttribute)
    static let size = MutableAttributeName<CGSize>(kAXSizeAttribute)
    static let frame = AttributeName<CGRect>("AXFrame")

    static let title = AttributeName<String>(kAXTitleAttribute)
    static let titleUIElement = AttributeName<Accessibility.Element>(kAXTitleUIElementAttribute)
    static let localizedDescription = AttributeName<String>(kAXDescriptionAttribute)
    static let identifier = AttributeName<String>(kAXIdentifierAttribute)
    static let role = AttributeName<String>(kAXRoleAttribute)
    static let subrole = AttributeName<String>(kAXSubroleAttribute)
    static let roleDescription = AttributeName<String>(kAXRoleDescriptionAttribute)
    static let help = AttributeName<String>(kAXHelpAttribute)

    static let noOfChars = AttributeName<Int>(kAXNumberOfCharactersAttribute)

    static let isSelected = MutableAttributeName<Bool>(kAXSelectedAttribute)
    static let isFocused = MutableAttributeName<Bool>(kAXFocusedAttribute)
    static let isEnabled = AttributeName<Bool>(kAXEnabledAttribute)

    static let selectedRows = AttributeName<[AXUIElement]>(kAXSelectedRowsAttribute)
    static let selectedColumns = AttributeName<[AXUIElement]>(kAXSelectedColumnsAttribute)
    static let selectedCells = AttributeName<[AXUIElement]>(kAXSelectedCellsAttribute)

    static let press = ActionName(kAXPressAction)
    static let showMenu = ActionName(kAXShowMenuAction)
    static let cancel = ActionName(kAXCancelAction)
    static let scrollToVisible = ActionName("AXScrollToVisible")
    static let increment = ActionName(kAXIncrementAction)

#if DEBUG
    static let decrement = ActionName(kAXDecrementAction)
    static let minValue = AttributeName<Any>(kAXMinValueAttribute)
    static let maxValue = AttributeName<Any>(kAXMaxValueAttribute)
#endif

    // App-specific
    static let appWindows = AttributeName<[Accessibility.Element]>(kAXWindowsAttribute)
    static let appMainWindow = AttributeName<Accessibility.Element>(kAXMainWindowAttribute)
    static let appFocusedWindow = AttributeName<Accessibility.Element>(kAXFocusedWindowAttribute)
    static let focusedElement = AttributeName<Accessibility.Element>(kAXFocusedUIElementAttribute)

    // Window-specific
    static let windowIsMain = MutableAttributeName<Bool>(kAXMainAttribute)
    static let windowIsModal = AttributeName<Bool>(kAXModalAttribute)
    static let windowIsMinimized = MutableAttributeName<Bool>(kAXMinimizedAttribute)
    static let windowIsFullScreen = MutableAttributeName<Bool>("AXFullScreen")
    static let windowCloseButton = AttributeName<Accessibility.Element>(kAXCloseButtonAttribute)
    static let windowDefaultButton = AttributeName<Accessibility.Element>(kAXDefaultButtonAttribute)
    static let windowCancelButton = AttributeName<Accessibility.Element>(kAXCancelButtonAttribute)
}

public extension Accessibility.Names {
    var rows: AttributeName<[Accessibility.Element]> { CachedStandardNames.rows }
    var children: AttributeName<[Accessibility.Element]> { CachedStandardNames.children }
    var childrenInNavigationOrder: AttributeName<[Accessibility.Element]> { CachedStandardNames.childrenInNavigationOrder }
    var selectedChildren: AttributeName<[Accessibility.Element]> { CachedStandardNames.selectedChildren }
    var linkedElements: AttributeName<[Accessibility.Element]> { CachedStandardNames.linkedElements }
    // ["SectionObject": <AXUIElement 0x60000387e160> {pid=16768}, "SectionUniqueID": 11266711619528580561, "SectionDescription": Messages]
    var sections: AttributeName<[[String: CFTypeRef]]> { CachedStandardNames.sections }
    var parent: AttributeName<Accessibility.Element> { CachedStandardNames.parent }
    var valueDescription: AttributeName<Any> { CachedStandardNames.valueDescription }

    var isExpanded: AttributeName<Bool> { CachedStandardNames.isExpanded }
    var isHidden: AttributeName<Bool> { CachedStandardNames.isHidden }

    // this wont work without the com.apple.private.accessibility.inspection entitlement
    // https://stackoverflow.com/questions/45590888/how-to-get-the-objective-c-class-name-corresponding-to-an-axuielement
    var className: AttributeName<String> { CachedStandardNames.className }

    var value: MutableAttributeName<Any> { CachedStandardNames.value }
    var placeholderValue: AttributeName<String> { CachedStandardNames.placeholderValue }

    var position: MutableAttributeName<CGPoint> { CachedStandardNames.position }
    var size: MutableAttributeName<CGSize> { CachedStandardNames.size }
    var frame: AttributeName<CGRect> { CachedStandardNames.frame }

    var title: AttributeName<String> { CachedStandardNames.title }
    var titleUIElement: AttributeName<Accessibility.Element> { CachedStandardNames.titleUIElement }
    var localizedDescription: AttributeName<String> { CachedStandardNames.localizedDescription }
    var identifier: AttributeName<String> { CachedStandardNames.identifier }
    var role: AttributeName<String> { CachedStandardNames.role }
    var subrole: AttributeName<String> { CachedStandardNames.subrole }
    var roleDescription: AttributeName<String> { CachedStandardNames.roleDescription }
    var help: AttributeName<String> { CachedStandardNames.help }

    var noOfChars: AttributeName<Int> { CachedStandardNames.noOfChars }

    var isSelected: MutableAttributeName<Bool> { CachedStandardNames.isSelected }
    var isFocused: MutableAttributeName<Bool> { CachedStandardNames.isFocused }
    var isEnabled: AttributeName<Bool> { CachedStandardNames.isEnabled }

    var selectedRows: AttributeName<[AXUIElement]> { CachedStandardNames.selectedRows }
    var selectedColumns: AttributeName<[AXUIElement]> { CachedStandardNames.selectedColumns }
    var selectedCells: AttributeName<[AXUIElement]> { CachedStandardNames.selectedCells }

    // https://developer.apple.com/documentation/applicationservices/axactionconstants_h/miscellaneous_defines
    var press: ActionName { CachedStandardNames.press }
    var showMenu: ActionName { CachedStandardNames.showMenu }
    var cancel: ActionName { CachedStandardNames.cancel }
    var scrollToVisible: ActionName { CachedStandardNames.scrollToVisible }

    var increment: ActionName { CachedStandardNames.increment }

#if DEBUG
    var decrement: ActionName { CachedStandardNames.decrement }

    var minValue: AttributeName<Any> { CachedStandardNames.minValue }
    var maxValue: AttributeName<Any> { CachedStandardNames.maxValue }
#endif

    // App-specific
    var appWindows: AttributeName<[Accessibility.Element]> { CachedStandardNames.appWindows }
    var appMainWindow: AttributeName<Accessibility.Element> { CachedStandardNames.appMainWindow }
    var appFocusedWindow: AttributeName<Accessibility.Element> { CachedStandardNames.appFocusedWindow }
    var focusedElement: AttributeName<Accessibility.Element> { CachedStandardNames.focusedElement }

    // Window-specific
    var windowIsMain: MutableAttributeName<Bool> { CachedStandardNames.windowIsMain }
    var windowIsModal: AttributeName<Bool> { CachedStandardNames.windowIsModal }
    var windowIsMinimized: MutableAttributeName<Bool> { CachedStandardNames.windowIsMinimized }
    var windowIsFullScreen: MutableAttributeName<Bool> { CachedStandardNames.windowIsFullScreen }
    var windowCloseButton: AttributeName<Accessibility.Element> { CachedStandardNames.windowCloseButton }
    var windowDefaultButton: AttributeName<Accessibility.Element> { CachedStandardNames.windowDefaultButton }
    var windowCancelButton: AttributeName<Accessibility.Element> { CachedStandardNames.windowCancelButton }
}
