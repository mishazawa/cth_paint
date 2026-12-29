# Flood fill algorithms for paint apps

Research for [#19](https://github.com/mishazawa/cth_paint/issues/19); feeds the grilling ticket [#11 Fill v1](https://github.com/mishazawa/cth_paint/issues/11). Facts, algorithms and costs only. The decisions belong to #11.

## Sources

All sources were read on 2026-12-29. Paths below are relative to each repository root.

| Ref | Source | Revision |
|---|---|---|
| K | Krita, `github.com/KDE/krita` (mirror of invent.kde.org) | `d2dc289dd16cae5493cdde6935c157ad784726e7` |
| G | GIMP, `github.com/GNOME/gimp` (mirror), files fetched raw from `master` | `master` on 2026-12-29 (the commit hash could not be read: the session has no API access to that repository) |
| M | MyPaint, `github.com/mypaint/mypaint` | `95deec31a4e17a77a16dc6878ed3d9172c6eed2c` |
| P1 | S. Fourey, D. Tschumperlé, D. Revoy, "A Fast and Efficient Semi-guided Algorithm for Flat Coloring Line-arts", https://hal.archives-ouvertes.fr/hal-01891876 | cited by GIMP `app/core/gimplineart.c:945-947`. **Not fetched.** |

**Could not be reached:** docs.krita.org, help.clip-studio.com, support.clip-studio.com and gitlab.gnome.org are blocked by this session's network settings. Krita and GIMP behaviour below therefore comes from source code, not from their manuals. The Clip Studio Paint (CSP) section is **unconfirmed**: it comes from web-search snippets, not from CSP's own manual. The classic scanline-fill papers (Smith 1979 "Tint Fill"; Heckbert, "A Seed Fill Algorithm", *Graphics Gems* 1990) are cited from memory and were **not fetched**.

## 1. Core algorithm: span (scanline) fill, not a per-pixel queue

All three open-source programs use a **span fill**. The algorithm scans a whole horizontal run of matching pixels, fills it, and queues runs (or the first pixel of each run) on the rows above and below. Pushing every pixel onto a queue (4-way BFS) appears only in the gap-closing parts.

**Krita, `KisScanlineFill`** (`libs/image/floodfill/kis_scanline_fill.cpp`)
- It keeps intervals `(start, end, row)` on a **forward stack** and records which intervals of the row it came from in a **backward map** (`KisFillIntervalMap`). It fills downwards until the stack is empty, then swaps direction (`swapDirection`, l.305-313) and turns the backward map into the new forward stack. The backward map crops each incoming interval (`processLine`, l.458), so rows already visited are not scanned again.
- `processLine` (l.453-526) walks the interval. On the first and last pixel it calls `extendedPass` (l.392-450) to grow the run left or right past the parent interval. Runs that pass the test are pushed for the next row.
- Pixel access goes through tile random accessors. It asks `numContiguousColumns` and walks a raw pointer inside one tile (l.474-484) to avoid a lookup per pixel.
- **Colour-test cache.** `OptimizedDifferencePolicy` (`libs/image/KisColorSelectionPolicies.h:55-85`) reads a 1/2/4/8-byte pixel as an integer key and memoises the difference in a `QHash`. The expensive colour-space difference then runs once per distinct colour, not once per pixel.
- **Fast mode.** The fill writes the colour straight into the layer, with no intermediate selection, when there is no selection, no pattern, opacity 100 %, composite op Over, spread 100, no anti-aliasing, grow, feather or close-gap, and the reference is the current layer (`plugins/tools/basictools/kis_tool_fill.cc:365-372`; `libs/image/kis_fill_painter.cc:234-261`). Otherwise it builds an 8-bit selection mask first (`createFloodSelection`, `kis_fill_painter.cc:349-412`), post-processes it and composites the fill colour through it.

**GIMP, `find_contiguous_region`** (`app/core/gimppickable-contiguous-region.cc:1109-1220`)
- A `GQueue` of segments `(y, old_y, start, end)`. `push_segment` (l.926-975) pushes only the set difference between the new segment and its parent, so the parent row is not rescanned.
- `find_contiguous_segment` scans left and right from a seed. An optional **diagonal neighbours** mode widens each run by one pixel on each side (l.1185-1192), which gives 8-connectivity.
- It reads source pixels through a GEGL sampler and the mask through 1×1 `gegl_buffer_get` calls (l.1150-1153). The output mask is a full-extent `"Y float"` buffer (l.178): 4 bytes per pixel.

**MyPaint, `Filler::fill`** (`src/lib/fill/floodfill.cpp:269-375`, driver `src/lib/floodfill.py`)
- It fills **one tile at a time** (N = `MYPAINT_TILE_SIZE`, 64 in libmypaint; the value was not checked in this pass). Inside a tile a seed queue drives a scanline pass left then right (l.300-345), and `check_enqueue` adds only the first pixel of each new run above or below (l.133-145).
- Runs that reach a tile edge are returned as **edge seed segments** (`_n/_e/_s/_w`), which the Python driver queues for the neighbouring tile.
- **Uniform-tile shortcut.** `tile_uniformity` (l.153-170) and `_TileFillSkipper` (`floodfill.py:535-603`) check whether a whole tile has one colour. If it does, the tile is answered as "fully filled with alpha a" without running the pixel loop, and a shared full tile object is reused. On a mostly empty canvas this skips most of the work.

**Cost.** Span fill is O(filled pixels + their boundary). Each pixel gets one colour test (or a cache hit) and one write. The stack or queue grows with the number of open runs, not with the area. Per-pixel 4-way BFS does the same asymptotic work, but it queues every pixel (about 8-16 bytes per entry) and touches each pixel up to four times, so its memory peak is proportional to the fill front. On a tiled canvas the real cost is mostly **tile lookups**. Krita and MyPaint both walk a raw pointer within a tile and switch tiles only at edges.

## 2. Tolerance: how "similar colour" is measured

| | Metric | Colour space | Alpha | Scale and default |
|---|---|---|---|---|
| **Krita** | Euclidean distance `sqrt(dL² + da² + db² + dA²)`, clamped to 0-255 (`differenceA`, `plugins/color/lcms2engine/LcmsColorSpace.h:418-460`, fetched raw from `master`) | **CIE L\*a\*b\*** via LCMS (each pixel is converted to Lab16) | alpha is scaled to 0-100, with the same weight as L. If either pixel is fully transparent, only the alpha difference counts (l.425-431) | slider 1-100 (`kis_tool_fill.cc:571`), default 8 (l.912). **Threshold 1 means an exact byte match** (`KisColorSelectionPolicies.h:31-40`). A pixel passes if `difference <= threshold` (l.181-184) |
| **GIMP** | **max of per-channel abs differences** (Chebyshev) in "Composite" mode (`pixel_difference`, `gimppickable-contiguous-region.cc:806-813`). Other modes compare a single channel: R, G, B, A, HSV H/S/V, LCH L/C/H (l.815-891) | Composite: the buffer's own model in **non-linear (perceptual) float** (`choose_format`, l.734-741). HSV or CIE LCH for the single-channel modes | by default fully transparent candidates are never selected; with "fill transparent", only the alpha difference counts (l.788-796) | threshold 0..1 in float, plus EPSILON (l.228-234) |
| **MyPaint** | **max of per-channel abs differences, alpha included** (`rgba::max_diff`, `src/lib/fill/fill_common.hpp:82-88`) | 15-bit fixed point, **un-premultiplied** sRGB-encoded values (`straightened`, `floodfill.cpp:69-76`) | two transparent pixels always match. Against a transparent target only the pixel's alpha counts (l.103-112) | 0..1, default 0.05 (`src/gui/fill.py:449`). Tolerance 0 means an exact match of the premultiplied values (l.105-106) |

**Soft edge from tolerance (an "anti-aliased" fill).** GIMP and MyPaint use the same ramp. With `d = diff / threshold`, coverage is 1 when `d ≤ 1`, falls linearly to 0 at `d = 1.5`, and is 0 beyond (GIMP l.905-916; MyPaint `floodfill.cpp:114-122`). Pixels just outside the tolerance get partial alpha, which blends into anti-aliased line art. Krita offers the same idea as **Spread** (`opacitySpread`, slider 0-100, default 100). `SoftSelectionPolicy` (`KisColorSelectionPolicies.h:190-214`) gives alpha `(threshold - diff) / (threshold * softness)`, where softness = 100 - spread. With the default of 100 the fill is hard.

**Cost.** Per-channel max on 8-bit premultiplied or straight RGBA takes a few integer operations per pixel. Lab ΔE needs a colour transform per distinct colour, which is affordable only with a cache like Krita's. Comparing straight (un-premultiplied) colour needs a divide per pixel unless the canvas stores straight colour. MyPaint does this divide.

## 3. Sampling: current layer, all visible layers, or labelled layers

- **Krita** has three reference modes (`kis_tool_fill.cc:259-296`). *Current layer* reads `currentNode()->paintDevice()`. *All layers* reads `currentImage()->projection()`, the composited image Krita already keeps. *Colour-labelled layers* merges the layers that carry chosen colour labels into a temporary device (`KisMergeLabeledLayersCommand`). The fill is always **written** to the current layer, and only the reference changes.
- **GIMP** uses "Sample merged" (`gimpdrawable-bucket-fill.c:190-199`). It reads from the image projection (or the image when "show all" is off) instead of the drawable.
- **MyPaint** uses "Sample Merged" (`src/lib/command.py:575`: "fill w. visual reference to the full layer stack"; `src/lib/document.py:1046`: "Use all visible layers when sampling"). The default is off (`src/gui/fill.py:451`).
- **CSP (unconfirmed):** "Multiple referencing" with options for all layers, a reference layer, the selected layers, or a folder.

**Cost.** Reading a cached composite costs the same as reading one layer. An app without a cached composite must flatten the visible layers first: about O(layers × canvas), or only the tiles the fill reaches if flattening is lazy and per tile. A separate reference raises a question the source code answers only by example: where the reference and the target differ (the target layer is empty under the line art), Krita and GIMP still decide everything from the reference and write the result as an alpha mask onto the target.

## 4. Edges and growing under line art

A strict-tolerance fill stops where anti-aliased line pixels begin, which leaves a light halo between the colour and the line. Programs handle this in four ways:

1. **Soft tolerance ramp** (section 2). It costs nothing extra.
2. **Grow (dilate) the mask by N pixels** after the fill. Krita: `KisGrowSelectionFilter`, a circular structuring element with per-column max buffers (`libs/image/kis_selection_filters.cpp:560-…`), slider -400..400 (`kis_tool_fill.cc:596`), with negative values shrinking. MyPaint: `offset` in [-64, 64] through `lib.morphology.morph` (`floodfill.py:228-229, 337-338`), a chord-based circular structuring element (`src/lib/fill/morphology.cpp`). Cost: O(area × radius) with Krita's method. The chord method is cheaper per pixel, but the exact complexity was not checked.
3. **Grow only "into" the line, up to its darkest or most opaque pixel.** Krita's `KisGrowUntilDarkestPixelSelectionFilter` (`kis_selection_filters.cpp:1210-…`) first grows normally, then keeps a grown pixel only if it is at least as opaque and no lighter than the neighbour it came from (`testSelectPixel`, l.1236-1258), using forward and backward passes over scanlines. GIMP's line-art mode floods into stroke pixels along an **increasing distance-transform value** (towards the centre of the stroke) for at most `max-grow` steps (default 3, range 1-100; `gimplineart.c:358`; loop in `gimppickable-contiguous-region.cc:520-702`). Colour therefore meets the middle of the line and does not cross it.
4. **Post-filters on the mask.** Krita: `KisFeatherSelectionFilter` (a separable Gaussian, `kis_selection_filters.cpp:510-540`) or `KisAntiAliasSelectionFilter`, an "AntiAlias filter for selections inspired by FXAA" (`kis_selection_filters.h:144-147`, `.cpp:1031-…`). Feather replaces anti-aliasing when both are set (`kis_fill_painter.cc:404-411`). MyPaint: `feather` in [0, 64], a Gaussian blur after the offset (`floodfill.py:340-342`, `src/lib/fill/blur.cpp`).

The common pipeline is **fill → binary or soft mask → grow/shrink → feather or AA → composite the colour through the mask**. Steps 2-4 all need the intermediate mask, which is why Krita turns fast mode off when any of them is set.

## 5. Gap closing in line art

### 5a. MyPaint and Krita: a "gap distance map" with a distance-aware fill

Krita's implementation (`kis_gap_map.cpp`, 2024, M. Jesionowski) states that it is "adapted from MyPaint source code, originally implemented by Jesper Lloyd" (l.8-20). The two share the algorithm.

**Gap map.** For every opaque (line, non-fillable) pixel P, the code searches four octants of a half-disc of radius `gap` for another opaque pixel Q (`gapDistanceSearch`, `kis_gap_map.cpp:280-317`; MyPaint `dist_search`, `src/lib/fill/gap_detection.cpp`). P's immediate neighbour must be transparent, otherwise the line simply continues. Every pixel on the segment P→Q, drawn two pixels wide, gets `distance = min(existing, |PQ|²)`. Pixels far from any gap keep `DISTANCE_INFINITE`. The result says, for each pixel, how narrow the nearest gap through it is.

**Distance-aware fill.**
- *Krita* (`kis_scanline_fill.cpp:529-619, 622-722`) runs a hybrid. The ordinary scanline fill handles pixels with infinite distance. When a scanline meets a pixel with finite distance, it stops there and pushes the pixel onto a **priority queue** keyed by `(!allowExpand, distance, y, x)` (l.37-52). `closeGapPass` takes pixels from that queue and spreads 4-way, but only to neighbours whose distance is less than 1.3 × the previous pixel's distance (`SpreadTolerance = 1.3f`, l.575). The fill can therefore move along or into narrowing regions but not through a gap into a wider region. Reaching an infinite-distance pixel hands control back to the scanline fill. An `allowExpand` flag on the first seed lets a fill that starts inside a narrow corner grow outwards. The gap size slider runs 0-32 px (`kis_tool_fill.cc:581`), default 0 (off).
- *MyPaint* (`src/lib/fill/gap_closing_fill.cpp:170-…`) runs a per-tile 4-way BFS that carries the smallest distance seen so far (`GC_TRACK_MIN`). It refuses to step from distance d₁ to d₂ when `sqrt(d₂) - sqrt(d₁) > 2.0` (`GC_DIFF_LIMIT`, l.93, l.250-256). After the fill, an optional **"retract seeps"** pass (`unseep`, l.290-374) erases fill that leaked into a gap mouth, walking back until distances grow again. Gap size is 1..64 (`floodfill.py:625`), default 5 (`src/gui/fill.py:460`).

**Cost.**
- The gap map is O(opaque pixels × gap²): each line pixel scans about πg²/2 positions. Each hit also writes a segment of length up to g, so the worst case approaches O(opaque × g³).
- Krita computes it **lazily per 64×64 tile, only for tiles the fill reaches**. Each tile loads the opacity of its 3×3 neighbourhood and uses a guard band of `min(gap, 31)` px (`kis_gap_map.cpp:218-223, 334-358`). Tiles whose neighbourhood is fully transparent are skipped (l.192-211).
- Memory: Krita stores 4 bytes per touched pixel (16-bit distance, 8-bit opacity, flags; `kis_gap_map.h`, `struct Data`). MyPaint uses one distance tile per filled tile.
- The gap-closing pass itself is a priority queue (Krita, O(n log n)) or a plain queue (MyPaint, O(n)) over pixels near gaps only. Open areas still use the span fill in Krita.
- Krita has a `MEASURE_FILL_TIME` switch that is off in the release build. No published timings were found.

### 5b. GIMP: "Fill by line art detection" (smart colorization)

`gimp_line_art_close` (`app/core/gimplineart.c:954-…`) implements the first step of paper P1 (l.945-947). It works on the **whole image** and runs asynchronously (`GimpAsync`); the result is cached until the input changes.
1. Binarise strokes by luminance, or by alpha in "select transparent" mode, with a threshold (default 0.92; l.351, l.1024-1051).
2. Remove noise: connected components smaller than a minimum area (l.1055).
3. Estimate stroke normals and curvature, and find curvature extremes as **end points** (l.1080-1130).
4. Close gaps by drawing **splines** (max length 100) between pairs of end points that face each other, then **straight segments** (max length 100) from remaining end points until they hit a stroke (l.1139-1290; `spline-max-length` and `segment-max-length`, l.372-385). A closure is kept only if it creates regions big enough (`gimp_line_art_allow_closure`).
5. Compute a distance transform of the closed line art (`gegl:distance-transform`, l.1341), which the fill uses to grow under the strokes (section 4, item 3).

The fill itself is an ordinary contiguous fill on the closed binary map. Closure pixels are invisible: they block the fill but are never painted.

**Cost.** One full-image pass: binarisation, connected components, normals, a spline search between end-point pairs (the pruning was not analysed here), and a distance transform. GIMP allocates per-image buffers: `closed` (u8), `distmap` (float, `width*height*4` B, l.1334) and, at fill time, a float `mask` (`width*height*4` B, `gimppickable-contiguous-region.cc:537`). The work is shared by all fills until the line art changes, so the first fill pays the cost and later fills are cheap.

### 5c. Clip Studio Paint (**unconfirmed**: from secondary web sources, not CSP's manual)

According to search snippets (CSP support FAQ 20190051; community tips), CSP's Fill tool has a "Close gap" checkbox with a block slider. Its maximum is said to be 50. Large values reportedly make the fill skip narrow details, and a companion option "Fill narrow areas" counteracts that. Related options are "Color margin" (tolerance), "Area scaling" (grow or shrink) and "Multiple referencing". CSP's algorithm is not public; nothing here says how it works.

## 6. Contiguous vs global ("similar colours")

All three also offer a non-contiguous mode that tests every pixel against the target colour: Krita `FillMode_FillSimilarRegions` (`createSimilarColorsSelection`, `kis_fill_painter.cc:476-…`, which splits the work into jobs over tiles); GIMP `gimp_pickable_contiguous_region_by_color` (`gimppickable-contiguous-region.cc:202-310`); MyPaint `Filler::flood` (`floodfill.cpp:378-385`). This mode is O(canvas), trivially parallel and needs no stack.

## 7. Cost summary for a 4096 × 4096 canvas (16.8 M px)

Arithmetic only; these are not measurements.

| Item | Memory | Work |
|---|---|---|
| 8-bit fill mask, full canvas | 16 MB | — |
| 8-bit mask, only tiles touched (64² tiles) | ≤ 16 MB, often far less | — |
| float mask (GIMP style) | 67 MB | — |
| span fill, full canvas | stack ∝ open runs (KB) | 16.8 M tests + writes |
| per-pixel BFS queue, worst-case front | tens of MB at 8-16 B per entry | same tests, about 4× the neighbour checks |
| gap map, 4 B/px over touched tiles | ≤ 67 MB | ∝ line pixels × g²; at g = 10 about 160 lookups per line pixel |
| dilate radius r (Krita method) | one extra mask | ∝ area × r |
| Gaussian feather radius r (separable) | one extra mask | ∝ area × 2(2r+1) |
| GIMP line-art precompute, full image | u8 + float + float, about 150 MB | one-time, async |

## Implications for cth_paint

These are observations for #11, not decisions.

- **The span fill is the baseline everywhere.** It fits a Foundation-only `PaintCore`: plain loops over a tile's pixel buffer, a stack of `(start, end, row)` structs, pure input → mask output, easy to unit-test on Linux.
- **The mask-first pipeline** (fill → mask → grow / feather / AA → composite) is what makes grow, soft edges and gap closing possible. Writing straight into the layer (Krita's fast mode) is faster but leaves no room for them. If v1 has none of those, either path works. If any is planned later, the mask is the seam. A mask is also a natural undo unit (the region plus the previous pixels), but undo is a separate ticket.
- **Tolerance metric options**, from cheapest to most perceptual: exact match; per-channel max on RGBA (GIMP, MyPaint); Euclidean ΔE in Lab with a per-colour cache (Krita). Whether the canvas stores premultiplied or straight colour decides whether a divide per pixel is needed (MyPaint divides).
- **Soft-edge ramp.** The 1.0-1.5 × tolerance ramp (GIMP, MyPaint) gives anti-aliased-looking fill edges for one extra comparison per pixel and needs no extra pass.
- **Sampling all visible layers** is cheap only if a composite of the visible layers already exists in the core or can be made per tile on demand. With per-layer data only, it costs one flatten.
- **Tiles.** A 64×64 tiled canvas lends itself to MyPaint's uniform-tile shortcut (a whole empty tile filled at once) and to Krita's lazy per-tile gap map. Both cut costs on large, mostly empty canvases.
- **Gap closing is the expensive, complex part.** The MyPaint/Krita distance-map approach is local and lazy, and has only a few hundred lines of core logic (`kis_gap_map.cpp`: 358 lines, plus about 200 in the scanline fill). GIMP's line-art closing is a global, asynchronous image analysis spread over 3000+ lines. Either could be deferred past v1. If one is built, the Krita and MyPaint code are reference **descriptions** only: both are GPL (Krita GPL-2.0-or-later, MyPaint GPL-2+, GIMP GPL-3+ per their file headers), and `develop` has no LICENSE file yet.
- **Still open, to check on the Mac if it matters:** real timings. No source gives benchmark numbers, and the costs in section 7 are arithmetic.
