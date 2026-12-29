# cth_paint

A simple, fast raster paint program for macOS with a built-in driver for the Wacom CTH-480 (Intuos Pen & Touch S): open it and draw with pressure, no Wacom driver needed.

Status: planning. The plan lives in the issue tracker, starting from the map: [cth_paint v1: the way to a buildable spec](https://github.com/mishazawa/cth_paint/issues/1). Vocabulary is in [CONTEXT.md](CONTEXT.md).

## Recording samples from the tablet

`tools/record.swift` records raw packets from the tablet into a text file used as test fixtures. On the Mac, with the tablet plugged in:

```bash
xcode-select --install   # once, if swift is missing
swift tools/record.swift
```

Allow Input Monitoring for Terminal when macOS asks, then run it again and follow the steps. The file lands on the Desktop.
