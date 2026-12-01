# agents.md

## Benchmarking and dumping against a live app

Never run `AXTool bench`, `AXTool dump`, or any other AX-heavy loop against the user's own running instance of an app (Messages or any other). They may be using it while the benchmark runs: the AX IPC load interferes with them, and their activity skews the timings.

Instead, launch a separate instance and target it by pid:

```sh
open -n -g -a Messages                # -n: new instance, -g: don't bring it to the front
pgrep -x Messages                     # the newest pid is the instance you just launched
swift run -c release AXTool bench --pid <pid> -n 10
```

When you're done, quit only that instance (`kill <pid>`), never the user's.

Benchmark output must stay content-free: print timings, counts, and roles, never other attribute values, identifiers, or message text.
