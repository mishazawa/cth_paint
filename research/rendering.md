# Low-latency canvas rendering on macOS

Research for [#21](https://github.com/mishazawa/cth_paint/issues/21), feeding the grilling ticket [#14 Rendering](https://github.com/mishazawa/cth_paint/issues/14). Facts, APIs and trade-offs only; the decision is the developer's.

Target: macOS 15, M1 MacBook Pro, native Swift, headless `PaintCore` in Foundation-only Swift (builds on Linux), tiled canvas, tablet read over IOKit HID by the app.

Sources were read on 2026-12-29. "Apple doc" means the page on developer.apple.com (read through its JSON endpoint `https://developer.apple.com/tutorials/data/documentation/<path>.json`).

## 1. The ways to get pixels on screen

| Path | What it is | Fit for a live painting canvas |
|---|---|---|
| `CAMetalLayer` (directly, or via `MTKView`) | Core Animation layer whose contents are Metal drawables from a pool of 2 or 3 | The path Apple points to for lowest latency; full control over pacing |
| `CALayer.contents` = `CGImage` / `IOSurface` | Hand Core Animation a finished bitmap | Works for CPU-rendered images; every change is a new image handed to Core Animation, no explicit pacing control |
| `CATiledLayer` | Core Animation asks for tiles on background threads, at several levels of detail | Built for static, zoomable content: updates are asynchronous and "the next display update will most likely not contain the updated content" ([Apple doc](https://developer.apple.com/documentation/quartzcore/catiledlayer)). Not for strokes under the pen |
| Core Graphics (`NSView.draw(_:)` into a `CGContext`) | CPU drawing, composited by AppKit | Simple; no pacing control; redraw cost grows with dirty area |
| Core Image | Filter graph, renders through Metal | Aimed at image filters, not incremental painting; adds a layer between the app and Metal |

What each does, per the primary docs:

- **`CALayer.contents`** takes a `CGImage` (or `NSImage`) and the layer uses it instead of its own backing store; if the layer belongs to a view, the view may replace it ([Apple doc](https://developer.apple.com/documentation/quartzcore/calayer/contents)).
- **IOSurface** is a shareable framebuffer object ([Apple doc](https://developer.apple.com/documentation/iosurface)); Metal can wrap one as a texture with `MTLDevice.makeTexture(descriptor:iosurface:plane:)` ([Apple doc](https://developer.apple.com/documentation/metal/mtldevice/maketexture(descriptor:iosurface:plane:))). This is a bridge between a CPU bitmap and a GPU texture with no copy.

Shipping apps: Procreate (iPad) says its engines are Metal-based ("Silica M" in Procreate 4, [procreate.com](https://procreate.com/insight/2017/meet-procreate-4); "Valkyrie" in Procreate 5, per [MacStories review](https://www.macstories.net/reviews/procreate-5-review-a-rebuilt-graphics-engine-drives-fantastic-animation-color-and-brush-tools-in-an-art-app-perfectly-tailored-to-the-ipad/)). Pixelmator Pro's App Store listing says its painting engine is "powered by Metal" ([App Store](https://apps.apple.com/app/pixelmator-pro/id1289583905)); at launch it used Metal 2 and Core Image ([AppleInsider](https://appleinsider.com/articles/17/11/29/pixelmator-pro-debuts-with-powerful-image-editing-tools-machine-learning-tech)). Neither publishes how tiles, dabs or compositing work; anything beyond "uses Metal" is **not public**.

## 2. CAMetalLayer and MTKView: the knobs that affect latency

All from Apple docs for [`CAMetalLayer`](https://developer.apple.com/documentation/quartzcore/cametallayer):

- **`maximumDrawableCount`**: 2 or 3 only (other values throw); default 3 ([doc](https://developer.apple.com/documentation/quartzcore/cametallayer/maximumdrawablecount)). Fewer drawables means fewer frames can queue between the pen and the screen; the price is that `nextDrawable()` blocks sooner when the GPU or the compositor falls behind.
- **`nextDrawable()`** blocks until a drawable is free, up to one second, then returns `nil` ([doc](https://developer.apple.com/documentation/quartzcore/cametallayer/nextdrawable())); `allowsNextDrawableTimeout` (default `true`) controls the timeout ([doc](https://developer.apple.com/documentation/quartzcore/cametallayer/allowsnextdrawabletimeout)). WWDC19 advice: get the drawable "as late as possible in the frame", submit off-screen GPU work before waiting for it ([WWDC19 606 "Delivering Optimized Metal Apps and Games"](https://developer.apple.com/videos/play/wwdc2019/606/)). For a paint app: stamp dabs into the canvas textures first, then take the drawable only for the final composite.
- **`displaySyncEnabled`** (macOS only): `true` (default) syncs to the display refresh; `false` presents "more quickly, but possibly with brief visual artifacts (screen tearing)" ([doc](https://developer.apple.com/documentation/quartzcore/cametallayer/displaysyncenabled)). **Unconfirmed**: how much `false` gains in a normal (composited) window, as opposed to full screen; Apple's doc does not say.
- **`presentsWithTransaction`**: default `false`, which presents "as quickly as possible and asynchronously to any Core Animation transactions". `true` ties the Metal frame to the current Core Animation transaction (needed only if AppKit/CA content drawn over the canvas must change in the same frame) and requires `commit()` → `waitUntilScheduled()` → `drawable.present()` ([doc](https://developer.apple.com/documentation/quartzcore/cametallayer/presentswithtransaction)). `true` costs latency; `false` means an overlay (cursor, UI) drawn in AppKit may be a frame off from the canvas.
- **`framebufferOnly`**: default `true`, drawables are render targets only, fastest for display; `false` allows sampling/writing them "at a cost to performance" ([doc](https://developer.apple.com/documentation/quartzcore/cametallayer/framebufferonly)). A canvas that keeps its own textures and composites into the drawable can leave it `true`.
- **Direct-to-display**: in full screen, with an opaque `CAMetalLayer` and RGB content, on Apple silicon, the hardware composites the drawable straight to the display "at a very low performance cost" ([Apple article "Managing your game window for Metal in macOS"](https://developer.apple.com/documentation/metal/managing-your-game-window-for-metal-in-macos)). In a normal window, the window server composites. The Metal HUD or Instruments shows whether a drawable went direct-to-display (same article; HUD via [`developerHUDProperties`](https://developer.apple.com/documentation/quartzcore/cametallayer/developerhudproperties), macOS 13+).
- **Pacing**: `present(afterMinimumDuration:)` (macOS 10.15.4+) presents once the previous drawable has been visible for at least the given time ([doc](https://developer.apple.com/documentation/metal/mtldrawable/present(afterminimumduration:))); WWDC21 shows it for even frame rates on variable-refresh displays ([WWDC21 10147 "Optimize for variable refresh rate displays"](https://developer.apple.com/videos/play/wwdc2021/10147/)).

`MTKView` wraps a `CAMetalLayer` ([doc](https://developer.apple.com/documentation/metalkit/mtkview)). It has three modes: timed (internal timer, default), draw notifications (`isPaused` + `enableSetNeedsDisplay`, redraw on `setNeedsDisplay()`), and explicit `draw()` ([doc](https://developer.apple.com/documentation/metalkit/mtkview/enablesetneedsdisplay)). `preferredFramesPerSecond` defaults to 60 and is rounded to a factor of the screen's maximum ([doc](https://developer.apple.com/documentation/metalkit/mtkview/preferredframespersecond)), so a 120 Hz screen needs it set to 120. `presentsWithTransaction` mirrors the layer's ([doc](https://developer.apple.com/documentation/metalkit/mtkview/presentswithtransaction)). Trade-off: `MTKView` is less code; a bare `CAMetalLayer` in an `NSView` gives full control over when the drawable is taken and presented.

## 3. Driving frames: display links

- **`CAMetalDisplayLink`** (macOS 14+): made for a `CAMetalLayer`; calls back `metalDisplayLink(_:needsUpdate:)` with a drawable, timed by `preferredFrameRateRange` and `preferredFrameLatency` ([doc](https://developer.apple.com/documentation/quartzcore/cametaldisplaylink)). `preferredFrameLatency` takes only 1.0 or 2.0 frames, and "the final latency may be bigger if the system needs more time, such as for windowed modes on macOS" ([doc](https://developer.apple.com/documentation/quartzcore/cametaldisplaylink/preferredframelatency)). Apple sample: ["Achieving smooth frame rates with a Metal display link"](https://developer.apple.com/documentation/metal/achieving-smooth-frame-rates-with-a-metal-display-link) ("pace rendering with minimal input latency"), tied to WWDC23 10123, which says the API "gives you fine-grained control to achieve lowest input and display latency" ([WWDC23 10123](https://developer.apple.com/videos/play/wwdc2023/10123/)).
- **`NSView.displayLink(target:selector:)`** (macOS 14+): a `CADisplayLink` synced to the display the view is on; not called when the view is hidden ([doc](https://developer.apple.com/documentation/appkit/nsview/displaylink(target:selector:))). `preferredFrameRateRange` defaults to the display's maximum ([doc](https://developer.apple.com/documentation/quartzcore/cadisplaylink/preferredframeraterange)).
- **`CVDisplayLink`**: the older Core Video timer ([doc](https://developer.apple.com/documentation/corevideo/cvdisplaylink)); on macOS 15 the two above replace it for new code.
- Event-driven alternative: render only when a new pen packet arrives (no display link), e.g. `MTKView` with `enableSetNeedsDisplay`. Fewer wasted frames when idle; presentation timing then depends on when packets arrive relative to vsync.

WWDC21 10147: a display link wakes at every vsync and gives the app the whole frame interval; an `NSTimer` drifts out of phase.

## 4. Refresh rate: 60 Hz vs ProMotion

- ProMotion (adaptive up to 120 Hz) came to the Mac with the 14- and 16-inch MacBook Pro (2021, M1 Pro / M1 Max) ([Apple specs](https://www.apple.com/macbook-pro-14-and-16/specs/), [MacRumors](https://www.macrumors.com/2021/10/18/new-macbook-pro-features-120hz-promotion-display/)). The 13-inch M1 MacBook Pro (2020) is, as far as known, a fixed 60 Hz panel (**not confirmed** from Apple's spec page in this session: support.apple.com was blocked). **Which M1 MacBook Pro the developer has decides whether 120 Hz exists at all**; `NSScreen.maximumFramesPerSecond` (macOS 12+) tells at runtime ([doc](https://developer.apple.com/documentation/appkit/nsscreen/maximumframespersecond)).
- One frame is 16.7 ms at 60 Hz and 8.3 ms at 120 Hz; each frame queued between input and photons adds that much.

## 5. Published latency numbers

- **No Apple-published pen-to-photon number for macOS** was found. Nothing public for Krita, Pixelmator Pro or Procreate on Mac either.
- iPad: Apple said at WWDC 2019 that Apple Pencil latency on ProMotion iPad Pro drops from 20 ms to 9 ms with iPadOS 13 (reported by [MacRumors](https://www.macrumors.com/2019/06/21/apple-pencil-latency-ipados-developers/), [Macworld](https://www.macworld.com/article/3402336/apple-pencil-changes-and-improvements-in-ipados-13.html)); third-party apps reportedly get less than PencilKit (13 ms figure, [iphonesoft.fr](https://iphonesoft.fr/2019/06/25/latence-reduite-apple-pencil-sera-13ms-devs-et-non-9ms)). These are reports of a keynote claim, not measurements, and they rely on touch prediction; they do not transfer to a Mac with a USB tablet.
- Research on perception (pen on screen, i.e. direct input): Annett et al., ["How Low Should We Go? Understanding the Perception of Latency While Inking"](https://graphicsinterface.org/proceedings/gi2014/gi2014-22/), GI 2014: people notice inking latency at about 50 ms; perception depends on seeing the hand/pen, not on the nib-to-ink gap. A companion paper (Ng et al., CHI 2014, High Performance Stylus System) reports commercial stylus systems at 65–120 ms end to end (as summarised in the search abstract; not read in full).
- Deber et al., "How Much Faster is Fast Enough?" CHI 2015 ([DOI 10.1145/2702123.2702300](https://doi.org/10.1145/2702123.2702300)): just-noticeable latency is reported (via a secondary source, [arXiv 2408.02525](https://arxiv.org/html/2408.02525v1)) as 11 ms direct vs 55 ms indirect for dragging; improvements of ~8 ms are noticeable. **The values were not checked against the paper itself.**
- Relevance: the CTH-480 is an **indirect** device (pen on a pad, cursor on a separate screen), which the studies above find more tolerant than direct input.

## 6. Unified memory, texture upload and tiles

- Apple silicon has unified memory; `shared` storage is CPU+GPU visible system memory, `private` is GPU-only, `memoryless` is on-chip tile memory ([Apple article "Choosing a resource storage mode for Apple GPUs"](https://developer.apple.com/documentation/metal/choosing-a-resource-storage-mode-for-apple-gpus)). `shared` is the default for buffers and textures on Apple silicon GPUs, and the app must synchronize CPU and GPU access itself ([doc](https://developer.apple.com/documentation/metal/mtlstoragemode/shared)). Note: `MTLTextureDescriptor.storageMode` defaults to `managed` on macOS ([doc](https://developer.apple.com/documentation/metal/mtltexturedescriptor/storagemode)), so set it explicitly.
- **`MTLTexture.replace(region:mipmapLevel:withBytes:bytesPerRow:)`** copies CPU pixels into a texture on the CPU, immediately, without syncing with the GPU; the app must make sure the GPU is not using that texture ([doc](https://developer.apple.com/documentation/metal/mtltexture/replace(region:mipmaplevel:withbytes:bytesperrow:))). Upload per dirty tile: copy only the tiles a stroke touched; avoid writing a tile the GPU is reading in a frame in flight (keep 2–3 copies, or wait on completion).
- **`MTLBuffer.makeTexture(descriptor:offset:bytesPerRow:)`**: a linear texture sharing the buffer's memory, so the CPU writes into memory the GPU samples with no copy; offset/bytesPerRow must meet `minimumLinearTextureAlignment(for:)`, and Metal "may not be able to optimize" such a texture ([doc](https://developer.apple.com/documentation/metal/mtlbuffer/maketexture(descriptor:offset:bytesperrow:))).
- **`MTLHeap`** suballocates many resources (e.g. one texture per tile) from one pool ([doc](https://developer.apple.com/documentation/metal/mtlheap)). **Sparse textures** (one big texture, memory mapped per tile) need Apple6+; M1 is Apple7 ([Metal feature set tables](https://developer.apple.com/metal/Metal-Feature-Set-Tables.pdf), tile size from [`sparseTileSizeInBytes`](https://developer.apple.com/documentation/metal/mtldevice/sparsetilesizeinbytes)).
- Max 2D texture size on Apple7 is 16,384 px per side (feature set tables; read from the PDF's column layout). A canvas larger than that, or many layers at full size, needs tiles anyway.
- Mipmaps for zoomed-out views: `MTLBlitCommandEncoder.generateMipmaps(for:)` on the GPU ([doc](https://developer.apple.com/documentation/metal/mtlblitcommandencoder/generatemipmaps(for:))); a tiled canvas then needs a border around each tile so filtering does not bleed (see Krita below).
- Apple GPUs are tile-based deferred renderers with on-chip tile memory; load/store actions decide what moves between tile memory and system memory ([WWDC20 10632 "Optimize Metal Performance for Apple silicon Macs"](https://developer.apple.com/videos/play/wwdc2020/10632/)). For a canvas: don't `load` attachments you overwrite, and keep compositing in one pass where possible.

## 7. CPU vs GPU dab stamping and compositing

**CPU stamping** (dabs written into tile pixel arrays in Swift):
- Can live in Foundation-only `PaintCore`, so it is test-first on Linux and gives exact, platform-independent pixels (golden tests, undo by tile snapshot, PNG export from the same data).
- Each changed tile must then reach the screen: upload dirty tiles (`replace(region:)`), or share memory (`makeTexture` from a buffer / IOSurface).
- Cost grows with brush area × dab count; big soft brushes are where CPU stamping gets slow. Krita works this way (CPU projection, GPU only for display; below) and ships at large sizes, so it is viable, but its CPU path is heavily optimized C++ (SIMD), which `PaintCore` cannot use (no simd/Accelerate per CLAUDE.md).

**GPU stamping** (dabs drawn as textured quads/points into tile textures):
- Fast per dab, blending in hardware (`isBlendingEnabled`, blend factors, [doc](https://developer.apple.com/documentation/metal/mtlrenderpipelinecolorattachmentdescriptor/isblendingenabled)); Apple GPUs also support **programmable blending** (read the destination colour in the fragment shader) from Apple2 on ([feature set tables](https://developer.apple.com/metal/Metal-Feature-Set-Tables.pdf)), handy for eraser and custom layer modes.
- The pixel logic lives in Metal shaders: not testable on Linux, and the stored image must be read back from the GPU for save, export, fill and undo.
- Example: MaLiang (MIT, iOS/Catalyst) draws dabs as point sprites (`[[point_size]]`) from a brush texture into an off-screen render target, then shows it in an `MTKView` ([github.com/Harley-xk/MaLiang](https://github.com/Harley-xk/MaLiang), `MaLiang/Classes/MetalBase/Shaders.metal`, `MetalView.swift`). It is a single screen-sized target, not a tiled, zoomable canvas.

**Hybrid** (common split): canvas data and stamping in the core, the platform layer only uploads dirty tiles and composites layers and zoom/pan on the GPU. Layer compositing for display on the GPU is cheap (one textured quad per visible tile per layer); the same compositing in the core is still needed for PNG export and fill-sample, so the CPU version exists either way.

## 8. Krita's canvas, for comparison

From KDE/krita `master` (commit `d2dc289d`):

- Image data lives in CPU tiles of **64×64 px** (`__TILE_DATA_WIDTH 64`, [`libs/image/tiles3/kis_tile_data_interface.h`](https://github.com/KDE/krita/blob/master/libs/image/tiles3/kis_tile_data_interface.h)); layers are merged on the CPU into a projection.
- The display is OpenGL: on macOS Krita asks for an **OpenGL 4.1 Core** context ([`libs/ui/opengl/kis_opengl.cpp`](https://github.com/KDE/krita/blob/master/libs/ui/opengl/kis_opengl.cpp)); OpenGL is deprecated on macOS, Krita has no Metal canvas there.
- Display textures are separate from image tiles: **256×256** by default (`openGLTextureSize`), with an overlap border of `1 << numMipmapLevels` px, default 4 mip levels → 16 px ([`libs/ui/kis_config.cc`](https://github.com/KDE/krita/blob/master/libs/ui/kis_config.cc)); the border keeps mipmap filtering from showing seams.
- On a change, Krita reads the dirty rect of the **projection** (`srcImage->projection()`), splits it per texture tile, converts colour space on the CPU, and uploads with `glTexSubImage2D`, optionally through a pool of pixel-buffer objects guarded by fences ([`KisOpenGLUpdateInfoBuilder.cpp`](https://github.com/KDE/krita/blob/master/libs/ui/opengl/KisOpenGLUpdateInfoBuilder.cpp), [`kis_opengl_image_textures.cpp`](https://github.com/KDE/krita/blob/master/libs/ui/opengl/kis_opengl_image_textures.cpp), [`kis_texture_tile.cpp`](https://github.com/KDE/krita/blob/master/libs/ui/opengl/kis_texture_tile.cpp)).
- So: CPU stamping + CPU compositing + dirty-tile upload + GPU zoom/pan/mipmaps. The Metal equivalent of each step: `replace(region:)` or shared buffers for upload, frames-in-flight instead of GL fences, `generateMipmaps` for levels.

## 9. What Foundation-only code can and cannot do

Can (headless, Linux-testable):
- Tile grid, dirty-tile tracking, dab stamping, blending maths, layer compositing, fill, undo, PNG data, stroke smoothing or prediction from pen samples.
- Produce plain byte buffers per tile (e.g. premultiplied RGBA8 or BGRA8) that the platform layer hands to Metal.

Cannot (must be in the Mac-only `Platform` / `App` targets):
- `CAMetalLayer`, `MTKView`, display links, `MTLTexture`/`MTLBuffer`/`MTLHeap`, shaders, IOSurface, `NSScreen`; anything GPU-side, including GPU stamping and GPU compositing.
- If dabs are stamped on the GPU, the only Linux-testable parts are the inputs (dab positions, sizes, opacity) and not the pixels.

## 10. Measuring on the Mac (developer's hardware steps)

- Metal HUD (`developerHUDProperties`, or the `MTL_HUD_ENABLED=1` environment variable, which is widely used but was not found in Apple docs here) and Instruments "Metal System Trace" show frame times, drawable waits and direct-to-display.
- Stamp the HID packet arrival time and the presented time (`MTLDrawable.addPresentedHandler` and `presentedTime`, [doc](https://developer.apple.com/documentation/metal/mtldrawable/addpresentedhandler(_:))) to get packet-to-present latency in software; true pen-to-photon needs a high-speed camera filming tablet + screen. Neither number was found published for macOS.

## Implications for cth_paint

- The canvas is a tile grid in `PaintCore` either way; the open choice is **where dabs are stamped**. CPU keeps pixels exact and testable on Linux (the CLAUDE.md test rules) and mirrors Krita; GPU is faster per dab but moves pixel logic out of the tested core and needs read-back for export, fill and undo.
- Whatever stamps, display through Metal (`CAMetalLayer` or `MTKView`) looks like the natural fit: dirty-tile upload into shared-storage textures is a cheap, documented path on M1, and zoom/pan/layer composite on the GPU is one quad per tile per layer. Core Graphics/`CALayer.contents` remain possible for a first tracer bullet but give no pacing control.
- Latency knobs to settle in #14: `maximumDrawableCount` 2 vs 3, `presentsWithTransaction` (keep `false` unless an AppKit overlay must match), display link (`CAMetalDisplayLink` with `preferredFrameLatency` 1) vs render-on-packet, `displaySyncEnabled`.
- The developer should check which M1 MacBook Pro it is: a 13-inch 2020 model is 60 Hz (16.7 ms per frame), a 14/16-inch has ProMotion (8.3 ms), and `MTKView.preferredFramesPerSecond` must be raised to use it.
- There is no published Mac latency target to copy; the CTH-480 is an indirect device, where research puts noticeable latency far higher than for pen-on-screen (tens of ms, values partly unverified). A measured number would have to come from a prototype on the Mac (#14 already allows for one).
- Tile size is open: Krita uses 64 px for data and 256 px (+16 px border) for display textures; the two need not match.
