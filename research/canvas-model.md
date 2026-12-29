# How paint apps model the canvas

Research for issue #17; it feeds the grilling ticket #8 "Canvas model". The question: how established raster paint programs hold a canvas in memory (tile size, sparse or fixed canvas, bits per channel, premultiplied alpha, colour space, memory per megapixel and per layer, maximum sizes), and what the numbers mean for cth_paint on an M1 with 8–16 GB of unified memory.

This note gives facts and trade-offs. It decides nothing; the decisions belong to #8.

Every claim is tagged with its source. **Unconfirmed** marks a claim that could not be checked against a primary source in this session.

## Sources

| Tag | Source | Version used |
|---|---|---|
| `krita` | KDE Krita, https://github.com/KDE/krita (`libs/image/tiles3`, `libs/image/kis_image_config.cpp`, `libs/pigment`, `libs/ui/forms/wdgnewimage.ui`) | `master` @ `d2dc289`, fetched 2026-12-29 |
| `libmypaint` | https://github.com/mypaint/libmypaint | `master` @ `d5a88fb` |
| `mypaint` | MyPaint app, https://github.com/mypaint/mypaint (`src/lib`, `Changelog.md`) | `master` @ `95deec3` |
| `gegl` | GNOME GEGL mirror, https://github.com/GNOME/gegl (`gegl/gegl-config.c`, `gegl/buffer`) | `master` @ `5a03c48` |
| `gimp` | GNOME GIMP mirror, https://github.com/GNOME/gimp (`libgimpbase`, `app/gegl`, `app/config`) | `master` @ `c1415db` |
| `metal` | Apple, *Metal Feature Set Tables*, https://developer.apple.com/metal/Metal-Feature-Set-Tables.pdf | dated October 23, 2026 |
| `apple-cg` | Apple docs, `CGImageAlphaInfo.premultipliedLast`, https://developer.apple.com/documentation/coregraphics/cgimagealphainfo/premultipliedlast | fetched 2026-12-29 |
| `adobe` | Adobe help pages on Photoshop file formats and Performance preferences. **helpx.adobe.com was not reachable from this session**; the figures below come from search-result quotes of those pages and from Adobe community threads | — |
| `procreate` | Procreate help articles "How large can I make a canvas?" and "What's my iPad's maximum layer limit?" (help.procreate.com). **Not reachable from this session**; figures from search-result quotes | — |

Line numbers refer to the versions above.

---

## 1. Summary table

| | Krita | MyPaint / libmypaint | GIMP (GEGL) | Photoshop | Procreate |
|---|---|---|---|---|---|
| Tile size | 64 × 64 px | 64 × 64 px | 128 × 128 px (GEGL default) | user setting, 128 KB to 1024 KB per tile (**unconfirmed**) | not public |
| Canvas | unbounded per layer: tiles in a hash table, a "default pixel" outside them | unbounded: dict keyed by `(tx, ty)`, a shared transparent tile outside | bounded image; each layer a `GeglBuffer` with its own extent, empty tiles shared | bounded, up to 300 000 px a side (PSB) | bounded, per-iPad limit |
| Bits per channel | 8, 16 int; 16, 32 float (also 64-bit float traits exist) | 15-bit fixed point stored in `uint16` (1.0 = 2^15) | 8, 16, 32 int; 16, 32, 64 float | 8, 16, 32 | not public (**unconfirmed**: commonly said to be 8-bit) |
| Alpha in storage | straight (non-premultiplied) | premultiplied | straight in layer storage; premultiplied float (`RaGaBaA float`) used for some processing | not public | not public |
| Colour space | any ICC profile per image (lcms2 engine: RGB, Gray, CMYK, Lab, XYZ, YCbCr) | sRGB-like, with an optional linear-light compositing mode | linear or perceptual ("non-linear") per image, ICC profile | ICC per document | sRGB or Display P3 (plus CMYK in newer versions) |
| Memory policy | in RAM up to a hard limit (default 50 % of RAM), then LZF-compressed swap file (default max 4096 MiB) | in RAM (Python objects + NumPy arrays) | tile cache (GIMP default: half of RAM), then swap file | scratch disk | layers limited so the document fits in iPad RAM |
| Undo | copy-on-write tiles (mementos) | snapshot = shallow copy of the tile dict, tiles marked read-only | per-operation tile copies (**not checked** here) | history states | not public |

Details and citations follow.

---

## 2. Krita

**Tiles.** A tile is 64 × 64 pixels: `#define __TILE_DATA_WIDTH 64`, `#define __TILE_DATA_HEIGHT 64` (`krita` `libs/image/tiles3/kis_tile_data_interface.h:24-25`). Pre-sized tile buffers are pooled for pixel sizes of 4, 8 and 16 bytes, i.e. RGBA 8-bit, RGBA 16-bit and RGBA 32-bit float (`kis_tile_data_interface.h:41-56`, the `SimpleCache` with `m_4Pool`, `m_8Pool`, `m_16Pool`). So one tile is 16 KiB at 8-bit, 32 KiB at 16-bit, 64 KiB at float.

**Sparse, unbounded canvas.** `KisTiledDataManager` keeps tiles in a hash table (`kis_tiled_data_manager.h:16-24`, `kis_tile_hash_table2.h`). Reading outside the stored tiles returns the device's *default pixel* (`kis_tiled_data_manager.h:80-82`, the comment at `:299`: "…outside the device's extent, the default pixel will be read"). The extent is tracked as tiles are added (`KisTiledExtentManager`, used at `kis_tiled_data_manager.h:110`). An empty layer therefore costs almost nothing, and a layer can hold pixels outside the image rectangle.

**Copy-on-write and undo.** Tile data is shared between tiles and copied on first write: "Increments usersCount of a TD and refs shared pointer counter. Used by KisTile for COW" (`kis_tile_data_interface.h:113-120`). A background thread pre-duplicates tile data "to make a COW faster" (`KisTileDataPooler`, comment at `kis_tile_data_interface.h:221`). Undo records the old tile data per transaction (`kis_memento_manager.*`, `kis_tiled_data_manager.h:137-162` saves and restores the default pixel with the memento).

**Memory limits and swap.** `KisImageConfig` defaults: `memoryHardLimitPercent` = 50 % of physical RAM, `memorySoftLimitPercent` = 2 %, `memoryPoolLimitPercent` = 0 %, `maxSwapSize` = 4096 MiB (`krita` `libs/image/kis_image_config.cpp:141-225`). The hard limit is converted to a tile count (`tilesHardLimit()`, `:172-184`). Tiles beyond the limits go to a swap file, compressed with LZF (`swap/kis_tile_compressor_2.cpp:8-18`, compression name `"LZF"`).

**Bit depth and colour.** The lcms2 colour engine ships RGB, Gray, CMYK, Lab, XYZ, YCbCr spaces in `u8`, `u16`, `f16` and `f32` variants (`plugins/color/lcms2engine/colorspaces/`: `rgb_u8`, `rgb_u16`, `rgb_f16`, `rgb_f32`, …). RGB pixels are laid out B, G, R, A (`libs/pigment/KoBgrColorSpaceTraits.h:15-20`, `blue_pos = 0`, alpha at position 3), with traits for `quint8`, `quint16`, `half`, `float` (`:68-89`).

**Straight alpha.** Krita stores colour channels non-premultiplied. The generic compositing op premultiplies inside the blend and divides by the new alpha before writing back: `dst[i] = BlendingPolicy::fromAdditiveSpace(div(result, newDstAlpha))` (`libs/pigment/compositeops/KoCompositeOpGeneric.h:193-218`). The same file notes the cost of this choice in half float: values below about 0.0153 "cannot pass a round-trip test for premultiplication operation, when alpha channel is 1.0/255.0", so F16 is processed in F32 (`:102-114`).

**Maximum size.** The New Image dialog's width and height fields accept 1 to 100 000 000 (`libs/ui/forms/wdgnewimage.ui:93-99`, `:151-157`; the unit may be pixels or a physical unit). In practice the limit is memory plus swap.

## 3. MyPaint and libmypaint

**Tiles.** `#define MYPAINT_TILE_SIZE 64` (`libmypaint` `mypaint-config.h:4-5`); the app reuses it (`mypaint` `src/lib/tiledsurface.py:42`, `TILE_SIZE = N = mypaintlib.TILE_SIZE`; `src/lib/tiledsurface.hpp:34`). Mipmaps go up to `MYPAINT_MAX_MIPMAP_LEVEL 4` (`mypaint-config.h:12-13`), i.e. extra surfaces at 1/2 … 1/16 scale for zoomed-out display (`tiledsurface.py:165-168`).

**Pixel format: 15-bit fixed point, premultiplied.** "rgba: A pointer to 16bit rgba data with premultiplied alpha. The range of each components is limited from 0 to 2^15." (`libmypaint` `brushmodes.c:29-30`). The app's tile class: "pixels are stored with premultiplied alpha. 15 bits are used, but fully opaque or white is stored as 2**15 (requiring 16 bits). This is to allow many calculations to divide by 2**15 instead of (2**16-1)." (`mypaint` `src/lib/tiledsurface.py:63-66`), storage `np.zeros((N, N, 4), "uint16")` (`:73`). The fixed-point helpers are in `src/lib/fix15.hpp:22-26` (`fix15_one = 1<<15`). The GEGL backend of libmypaint declares the same format as `R'aG'aB'aA` in type `u15` (`libmypaint` `gegl/mypaint-gegl-surface.c:229`): premultiplied, non-linear. One tile = 64 × 64 × 4 × 2 B = 32 KiB.

Some blend modes leave premultiplied space and come back: the spectral (pigment) mode "Un-premult alpha to obtain reflectance … convert back to RGB and premultiply alpha" (`brushmodes.c:105-117`).

**Sparse, unbounded canvas.** Tiles live in a Python dict keyed by `(tx, ty)` (`tiledsurface.py:117`, `:299`). A missing tile reads as a single shared read-only `transparent_tile` (`:83-84`, `:304-305`). Empty tiles can be dropped again ("Vacuum Empty Tiles" in `Changelog.md`; `tiledsurface.py:218-221`).

**Undo by tile sharing.** "Snapshotting marks all the tiles of the surface as read-only, then just shallow-copies the tiledict. It's quick." (`tiledsurface.py:461-473`). A write to a read-only tile copies it first. The cost of a snapshot is one dict entry per tile; the cost of a stroke is one tile copy per touched tile.

**Fixed alternative.** libmypaint also ships `MyPaintFixedTiledSurface`: one contiguous buffer of `tiles_width * tiles_height * tile_size` bytes allocated up front, `width*height*4*sizeof(uint16_t)` at least, with a `null_tile` for out-of-range reads (`mypaint-fixed-tiled-surface.c:19-56`, `:97-118`). The brush engine talks to both through the same tile-request interface.

**Colour.** MyPaint 2.0 added "Linear compositing" and "Spectral mixing (pigment mode)" (`mypaint` `Changelog.md:87-88`). Beyond that, no ICC colour management of the canvas was found in the files read (**unconfirmed**).

## 4. GIMP and GEGL

**Tiles.** GEGL's default tile size is 128 × 128 (`gegl` `gegl/gegl-config.c:219-233`, `gegl/buffer/gegl-buffer-config.c`, both default 128). No override of `tile-width` in GIMP's `app/` was found, so GIMP drawables use 128 × 128 (search over `app/` in `gimp`; `app/gegl/gimp-gegl-utils.c:385-401` only reads and copies the value). One tile is 64 KiB at RGBA 8-bit, 256 KiB at RGBA float.

**Empty tiles are shared.** A new empty tile up to `sizeof (gdouble) * 4 * 128 * 128` bytes (512 KiB) points at one global zero-filled buffer, flagged `is_zero_tile` and not counted toward the cache (`gegl/buffer/gegl-tile-handler-empty.c:123-160`). Memory is used only for tiles that were written.

**Bounded image, bounded layers.** A GIMP image has a fixed size from 1 to `GIMP_MAX_IMAGE_SIZE 524288 /* 2^19 */` pixels a side (`gimp` `libgimpbase/gimplimits.h:43-57`). Each layer is a `GeglBuffer` of the layer's own size (`app/core/gimpdrawable.c:697`, `:760`, `gimp_gegl_buffer_new (GEGL_RECTANGLE (0, 0, …))`).

**Bit depth and linearity.** Component types are `U8`, `U16`, `U32`, `HALF`, `FLOAT`, `DOUBLE` (`libgimpbase/gimpbaseenums.h:255-277`); each precision comes as linear, non-linear and perceptual (`:875-892`), 18 combinations.

**Alpha.** Layer storage is straight alpha: for 8-bit non-linear RGB with alpha, `gimp_babl_format` returns `babl_format_with_space ("R'G'B'A u8", space)` (`app/gegl/gimp-babl.c:843-861`). Premultiplied float (`RaGaBaA float`) is one of the formats GIMP converts to for processing (the format table at `gimp-babl.c:136-160`).

**Memory.** GEGL's own default tile cache is the available physical memory, at least 512 MB (`gegl-config.c:236-341`). GIMP sets its default to half of physical memory, capped at what one process can address (`app/config/gimpgeglconfig.c:133-151`). Tiles beyond the cache go to a swap file; the default swap compression is `"fast"` (`gegl-buffer-config.c`, `swap-compression` property).

## 5. Photoshop (public information only)

- Maximum document: 30 000 × 30 000 px and 2 GB for PSD; 300 000 × 300 000 px for PSB (Large Document Format) (`adobe`, Photoshop file-formats help page as quoted in search results; not fetched).
- Bit depths 8, 16 and 32 bits per channel (`adobe`; well known, not fetched in this session).
- Tiles: Performance preferences expose *Cache Levels* (1–8, default 4) and *Cache Tile Size*. Adobe's wording: bigger tiles speed up complex operations such as sharpening; "smaller changes, such as brush strokes, are more responsive with smaller tile sizes" (`adobe`, quoted in search results). The concrete tile-size options (reported as 128 K to 1024 K) are **unconfirmed**. Cache levels are a mipmap pyramid of downscaled copies for zoomed-out display (**unconfirmed** as to internals).
- Alpha representation, tile layout and colour handling inside the engine are not public.

## 6. Procreate (public information only)

- Canvas size is limited per iPad in two ways: a maximum total pixel count and a maximum longest edge. Example from the help page: the newest iPads reach about 67 MP, e.g. 8192 × 8192, with a 16 384 px longest edge (`procreate`, search-result quote; not fetched).
- The layer limit depends on the iPad's RAM and on the canvas's pixel dimensions; larger canvases give fewer layers (`procreate`). Third-party pages put the absolute ceiling at 999 layers (**unconfirmed**).
- Colour profiles: sRGB or Display P3 (`procreate` handbook, search-result quote).
- Bit depth, tile size and alpha representation are not public (**unconfirmed**). The published behaviour (fixed canvas, layer count tied to RAM) suggests every layer is kept resident in memory at full size; this is an inference.

## 7. Apple-side facts that bound the design

- **Metal texture size.** On M1-series GPUs (family Apple7) the maximum 2D texture is 16 384 × 16 384 px; Apple10 and later reach 32 768 (`metal`, "Maximum 2D texture width and height", page 7; M1 is listed as Apple7). A canvas larger than 16 384 px a side cannot be one texture on an M1.
- **Sparse textures.** Apple6 and later support sparse colour textures with automatic heap backing; all Apple7 macOS devices also support placement sparse textures (`metal`, notes 4, 5 and 9, pages 2–3). This is a GPU-side way to back only the touched regions of a big texture.
- **Render-pass tile memory** (32 × 32 without MSAA, `metal` page 9) is the GPU's on-chip tile, unrelated to canvas tiles.
- **Premultiplied on the display side.** CoreGraphics' `premultipliedLast`: "the color components have already been multiplied by this alpha value. For example, premultiplied RGBA." (`apple-cg`). Quartz bitmap contexts with RGBA support only premultiplied alpha (**unconfirmed** in this session; Quartz 2D Programming Guide, "Supported Pixel Formats"). The standard GPU "over" blend `src + dst × (1 − srcAlpha)` assumes premultiplied input.
- **PNG stores straight alpha** (PNG specification; **not re-checked** here, w3.org unreachable). So PNG export from a premultiplied canvas needs one un-premultiply pass, and from a straight canvas none.
- **VM page size.** Apple says page sizes on Apple silicon differ from Intel and must be read from `vm_page_size` (Apple, "Addressing architectural differences in your macOS code"). The value is 16 KiB (**unconfirmed** from a primary source here), which equals one 64 × 64 RGBA 8-bit tile.

---

## 8. The numbers

### Memory per layer (RGBA, fully painted, no compression)

| Canvas | Megapixels | 8-bit (4 B/px) | 16-bit int or half (8 B/px) | 32-bit float (16 B/px) |
|---|---|---|---|---|
| 2560 × 1600 (a Retina screen) | 4.1 | 16 MB | 33 MB | 66 MB |
| 4096 × 4096 | 16.8 | 67 MB | 134 MB | 268 MB |
| 8192 × 8192 | 67.1 | 268 MB | 537 MB | 1.07 GB |
| 16 384 × 16 384 (M1 texture limit) | 268 | 1.07 GB | 2.15 GB | 4.29 GB |

Rule of thumb: 4 MB per megapixel per layer at 8-bit, 8 MB at 16-bit, 16 MB at float. A sparse canvas pays only for tiles that hold paint, rounded up to whole tiles.

### What a layer budget buys on an M1

Assume the app allows itself half of RAM, as Krita and GIMP do by default (sections 2 and 4): 4 GB on an 8 GB Mac, 8 GB on a 16 GB Mac. Not all of it is layers: a composite (one more full layer), a display texture, and undo history take a share. Fully painted layers that fit in the whole budget, before those costs:

| Canvas, depth | per layer | 4 GB budget | 8 GB budget |
|---|---|---|---|
| 4096², 8-bit | 67 MB | ~60 | ~120 |
| 4096², 16-bit | 134 MB | ~30 | ~60 |
| 8192², 8-bit | 268 MB | ~15 | ~30 |
| 8192², 16-bit | 537 MB | ~7 | ~15 |

With a sparse canvas a layer that is half empty costs half. These are upper bounds on raw pixels only.

### Tile size trade-offs

| Tile | Pixels | 8-bit | 16-bit | float | Tiles on a 4096² canvas |
|---|---|---|---|---|---|
| 64 × 64 (Krita, MyPaint) | 4 096 | 16 KiB | 32 KiB | 64 KiB | 4 096 |
| 128 × 128 (GEGL) | 16 384 | 64 KiB | 128 KiB | 256 KiB | 1 024 |
| 256 × 256 | 65 536 | 256 KiB | 512 KiB | 1 MiB | 256 |

- **Small tiles** waste less on sparse layers and undo: a stroke copies only the tiles it touches. A 1000 px diagonal stroke with a 20 px brush touches roughly 30–35 tiles of 64² (about 0.5 MB at 8-bit) but roughly 8–10 tiles of 256² (about 2–2.5 MB). These are estimates from geometry, not measurements.
- **Large tiles** mean fewer map entries, fewer GPU upload calls and fewer seams for filters that read neighbours (blur, smudge). Adobe's own wording, quoted above: big tiles for filters, small tiles for brush strokes.
- **Bookkeeping is cheap at any size.** A map entry per tile is tens of bytes against a 16 KiB tile, well under 1 % (estimate).
- **Fill** (bucket fill, part of v1) crosses tile borders. Neighbour lookups at tile edges cost more with smaller tiles.

### Premultiplied versus straight alpha

| | Premultiplied (libmypaint, GPU blending, CoreGraphics) | Straight (Krita, GIMP layer storage, PNG) |
|---|---|---|
| "Over" compositing | one multiply-add per channel | needs a divide by the result alpha (Krita, `KoCompositeOpGeneric.h:213`) |
| Colour of fully transparent pixels | lost (all zero) | kept; matters for an eraser that is later undone by lowering opacity (**unconfirmed** whether that matters for v1) |
| Precision at low alpha, 8-bit | colour quantised to `alpha` steps: at alpha 1/255 only 2 colour values remain | full 8-bit colour at any alpha |
| PNG export | one un-premultiply pass | none |
| Metal / CoreGraphics display | direct | one premultiply pass, or a shader does it |

The precision problem of 8-bit premultiplied is one reason MyPaint uses 15-bit fixed point (`tiledsurface.py:63-66`).

---

## 9. Implications for cth_paint

Facts that bear on #8, without choosing:

1. **Both established open-source painters use 64 × 64 tiles**; the general image library (GEGL) uses 128 × 128. 64 × 64 at RGBA 8-bit is 16 KiB, the same as an Apple-silicon VM page (page size unconfirmed above).
2. **Sparse versus fixed is a choice between two proven designs.** Krita and MyPaint store only touched tiles and read a default or shared transparent tile elsewhere; that gives cheap empty layers and an unbounded canvas. GIMP and Procreate fix the canvas size; libmypaint even ships a fixed surface behind the same tile interface. A sparse map in the headless core is a `Dictionary` keyed by tile coordinates, which is Foundation-only and testable on Linux.
3. **Tile-level copy-on-write gives undo almost for free.** MyPaint's snapshot is a shallow copy of the tile map with tiles marked read-only; Krita does the same with reference-counted tile data. In Swift, a tile held as a value type backed by a copy-on-write buffer behaves the same way, and fits the repo's "updates return new values" rule. The memory cost of an undo step is then the tiles the stroke touched.
4. **Bit depth multiplies everything.** At 4096², one layer is 67 MB at 8-bit and 134 MB at 16-bit; a 16 GB M1 with a 50 % budget holds about 120 or 60 such fully painted layers. At 8192², the same budget holds about 30 or 15.
5. **Premultiplied matches the Mac display path**, straight matches PNG and Krita/GIMP layer storage. 8-bit premultiplied loses colour precision at low alpha (soft brush edges); MyPaint avoids this with 15-bit premultiplied storage at twice the memory.
6. **The M1 GPU caps one texture at 16 384 px a side.** A canvas up to that size can be mirrored in one texture; past it, or for cheaper uploads, the display side would also work per tile (or with Metal sparse textures). This is Platform-target territory, not the headless core.
7. **Colour space.** Every program surveyed lets the image carry a colour space; Procreate offers just sRGB or Display P3. A v1 that only exports PNG can pick one space and tag the PNG; working in linear light changes blend results (MyPaint 2.0 made it an option).

Open, not answered here: Photoshop's and Procreate's internal tile size and alpha representation (not public); exact Photoshop tile-size options and the Procreate per-device table (their help sites were not reachable from this session).
