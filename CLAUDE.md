# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

cth_paint is a simple, fast raster paint program for macOS 15 (Apple Silicon) with a built-in driver for one tablet, the Wacom CTH-480 (Intuos Pen & Touch S): the app reads the tablet over HID itself, no Wacom driver. v1 is a canvas, a pen with pressure, the pen's eraser end, layers, fill, undo and PNG export. While the app runs, the pen is the mouse for the whole computer (cursor and clicks everywhere); pressure is used only on the canvas.

**Status: planning.** There is no app code yet. The plan is a wayfinder map in the issue tracker: [cth_paint v1: the way to a buildable spec](https://github.com/mishazawa/cth_paint/issues/1) (label `wayfinder:map`); its tickets are sub-issues labelled `wayfinder:<type>`, ordered by GitHub's native "blocked by" links. Read the map before any task; decisions live in their closed tickets, the map only links them. Vocabulary is in [CONTEXT.md](CONTEXT.md); use its terms and avoid the ones it lists under _Avoid_. Once code exists, `docs/ARCHITECTURE.md` becomes the single source of truth and decisions go to `docs/adr/NNNN-title.md` (context, decision, consequences); a change that shifts the architecture updates them in the same change.

The conventions below come from `mishazawa/lovely-nodes`, translated to Swift ([Engineering conventions](https://github.com/mishazawa/cth_paint/issues/2)).

## Stack

- Swift 6 language mode with strict concurrency; warnings are errors. Swift Package Manager.
- Layers are SwiftPM targets, so the compiler enforces who imports whom. Proposed: `TabletInput` (packet parsing), `PaintCore` (canvas, layers, brush, fill, undo), `Platform` (IOKit HID, Metal), `App` (AppKit UI). The split is settled in the map's tickets.
- **Headless targets (`TabletInput`, `PaintCore`) import Foundation only**: no IOKit, CoreGraphics, AppKit, Metal, `os`, simd, Accelerate, Combine, no Objective-C runtime. They must build and test on Linux. Fixtures load through `Bundle.module`; persistence uses `Codable`. Mac-only code is kept out of what Linux builds or wrapped in `#if canImport(...)` ([Headless tests in the cloud](https://github.com/mishazawa/cth_paint/issues/5)).
- Dependencies: Apple frameworks only (Foundation, AppKit, Metal, IOKit, Swift Testing). **Any other package, runtime or dev, needs developer approval first**: propose it with what it does, why hand-written code falls short, and its size, then wait for an answer.

## Code style: moderate functional

Goal: a human opens any file and edits it without learning a framework.
- Data are `struct`s and `enum`s with associated values; variants are enums, not class hierarchies.
- Logic is pure functions; updates return new values and never mutate inputs.
- Side effects live at the edges: IOKit HID, Metal, AppKit, files.
- A class only where an Apple API requires one (`NSView`, IOKit callbacks).
- One concept per file, small functions with descriptive names.
- Readable beats clever: a plain loop beats a chained one-liner that takes effort to follow, and is what hot paths want anyway.
- No `Any`, no force-unwrap at boundaries: a raw tablet packet is parsed into an enum with an error case.

## Tests

- Every function in the headless targets ships with its tests in the same change; the core is developed test-first. Swift Testing.
- Commands: applying a command then its inverse returns the original state.
- Serialization: save → load round-trips, and files from older format versions still load.
- Golden tests: sample recordings from the real tablet (`tools/record.swift`) are parsed into the expected pen, touch and express-key events.
- No UI tests in v1; how it looks is checked by hand on the Mac.

## Branches and CI

- `develop` is the default and working branch; `main` takes releases only. Every change is a branch merged into `develop` by a pull request; nothing is committed directly on `develop` or `main`. Release: PR `develop` → `main`, then merge `main` back into `develop` with a merge commit.
- A change the user sees adds a line under `## Unreleased` in `CHANGELOG.md`, written for the user.
- No CI in v1: `swift test`, run locally, is the gate. A future workflow file sets `permissions: contents: read`, uses no caching, and gives every `actions/upload-artifact` step `retention-days: 1`.
- Claude pushes its branches, opens the pull requests into `develop` and merges them itself (merge commit); the developer does not review or merge them. Release PRs `develop` → `main` still wait for the developer's word.

## How we work

- Planning comes before code: settle a ticket's decision with the developer before building on it.
- Tracer bullets: first one thin slice end to end (sample recording → parser → pressure stroke on the canvas → visible in a window), then widen.
- When a task seems to need breaking the documented architecture, stop and ask the developer, with options.
- Talk to the developer in Russian, in plain words; code, docs, issues and commit messages are in English. Design questions come with options and a recommendation.
- Hardware steps (anything needing the tablet or the Mac) are the developer's: agent sessions run in a Linux cloud container and cannot reach the tablet.
