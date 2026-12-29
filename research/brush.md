# How paint apps build a pressure brush

Research for issue #18, feeding the grilling ticket #9 "Brush v1". The question: how established paint engines build a round, pressure-sensitive brush. That covers dab stamping and spacing, hardness falloff, opacity and flow, the pressure curve and minimum size, smoothing and its latency, sub-pixel placement and anti-aliasing, and the eraser end.

The facts come from source code. Statements tagged **Derived** are my algebra on that code. Statements tagged **Unconfirmed** could not be pinned to a primary source. This document decides nothing. The last section lists what the choices mean for cth_paint.

## Sources

| Tag | Source | Version used |
|---|---|---|
| `mp-brush` | libmypaint `mypaint-brush.c`, https://github.com/mypaint/libmypaint | `d5a88fb` (2026-04-14) |
| `mp-surf` | libmypaint `mypaint-tiled-surface.c` | same |
| `mp-modes` | libmypaint `brushmodes.c` | same |
| `mp-map` | libmypaint `mypaint-mapping.c` | same |
| `mp-json` | libmypaint `brushsettings.json` (setting ranges, defaults, tooltips) | same |
| `mp-app` | MyPaint app `src/gui/device.py`, `src/gui/brushmanager.py`, https://github.com/mypaint/mypaint | `95deec3` |
| `kr-*` | Krita, https://github.com/KDE/krita (mirror of invent.kde.org) | `d2dc289` (2026-12-29) |
| `gimp-*` | GIMP, https://github.com/GNOME/gimp (mirror of gitlab.gnome.org) | `c1415db` (2026-12-29) |
| `lazy-brush` | dulnan/lazy-brush `src/LazyBrush.ts`, https://github.com/dulnan/lazy-brush | `master`, fetched 2026-12-29 |

Line numbers refer to these versions. Lazy Nezumi's own site (lazynezumi.com) was not reachable from this environment, so nothing here is taken from it.

---

## 1. Dab stamping and spacing

All three engines draw a stroke the same way. They place round **dabs** (stamps of the brush mask) at even steps along the polyline between input samples. They carry the leftover distance over from one input segment to the next, so spacing stays even across packet boundaries.

### libmypaint: dabs per radius, fractional carry-over

- `count_dabs_to` (`mp-brush` 1253–1290) returns how many dabs fit between the current state and the new sample. It is a sum of three terms:
  `dist / actual_radius * dabs_per_actual_radius + dist / base_radius * dabs_per_basic_radius + dt * dabs_per_second`.
- Defaults (`mp-json`): `dabs_per_actual_radius = 2.0`, `dabs_per_basic_radius = 0`, `dabs_per_second = 0`. Two dabs per radius means **spacing = 0.25 of the diameter**. **Derived.**
- `mypaint_brush_stroke_to` (`mp-brush` 1427–1500) loops while `partial_dabs + dabs_todo >= 1`. Each step moves the state by `frac = step_ddab / dabs_todo` of the remaining way, linearly interpolating x, y, pressure, time and tilt. It draws one dab, then recounts with the new radius. The remainder is saved in `STATE PARTIAL_DABS` for the next event (`mp-brush` 1499). The code comment says "linear interpolation (nonlinear variant was too slow, see SVN log)" (`mp-brush` 1433).
- The spacing is recounted after every dab because the radius can change from dab to dab, with pressure for example (`mp-brush` 1477–1481).

### Krita: spacing as a fraction of dab size, with a 0.5 px floor

- `KisPaintOpUtils::paintLine` (`kr-libs/image/brushengine/kis_paintop_utils.h` 53–104) asks `KisDistanceInformation::getNextPointPosition` for the next `t` along the segment, mixes the two paint-information samples at `t` (`KisPaintInformation::mix`), and paints.
- `getNextPointPositionIsotropic` (`kr-libs/image/kis_distance_information.cpp` 460–490): `nextPointDistance = spacing - accumulatedDistance`. If that fits in the segment, `t = nextPointDistance / segmentLength` and the accumulator resets. Otherwise the whole segment length is added to the accumulator. The spacing has a floor of `MIN_DISTANCE_SPACING = 0.5` px (same file, line 21).
- `effectiveSpacing` (`kr-libs/image/brushengine/kis_paintop_utils.cpp` 18–45): `spacing = max(dabWidth, dabHeight) * spacingVal` in isotropic mode. In **auto spacing** mode it is `coeff * sqrt(size)` for sizes ≥ 1 px and `coeff * size` below 1 px (`calcAutoSpacing`, `kis_paintop_utils.h` 162–165). With auto spacing, large brushes get relatively denser dabs.
- The auto brush's default `spacing = 0.05`, `autoSpacingCoeff = 1.0`, `useAutoSpacing = false` (`kr-libs/brush/KisBrushModel.h` 38–40).
- `KisBrushOp::paintAt` returns a new spacing after every dab, computed from that dab's pressure-scaled size (`kr-plugins/paintops/defaultpaintops/brush/kis_brushop.cpp` 103–145). So spacing follows the current size, as in libmypaint.

### GIMP

- The default `brush-spacing` is `0.1`, with a range of 0.01–50 (`gimp-app/paint/gimppaintoptions.c` 47, 233–236).
- `gimp_brush_core_interpolate` (`gimp-app/paint/gimpbrushcore.c` 555–612) measures movement in the brush's own axes, scaled and rotated, so spacing is relative to the brush size. With dynamic spacing, the set value is the minimum and the dynamics push it up to 200 % (`gimpbrushcore.c` 542–552).

### What spacing does to the look

- If the spacing is too wide, the edge of a hard stroke shows scallops ("beads"). If it is too tight, the cost goes up, and opacity per dab compounds faster (section 3).
- Typical defaults: 0.25 of the diameter in libmypaint, 0.05 in Krita's auto brush, 0.1 in GIMP.

---

## 2. Hardness falloff (the dab mask)

### libmypaint: two linear segments in squared distance

`render_dab_mask` (`mp-surf` 374–480), `calculate_opa` (`mp-surf` 356–371). With `rr = (d / r)^2` and hardness `h`:

```
segment1 (rr <= h):  opa = 1 - rr * (1/h - 1)          // 1 at the centre, h at rr = h
segment2 (rr >  h):  opa = h/(1-h) * (1 - rr)          // h at rr = h, 0 at rr = 1
rr > 1:              opa = 0
```

(Coefficients from `mp-surf` 408–411. The `softness` factor, default 0, multiplies both segments by `1 - softness`.) The default hardness is 0.8 (`mp-json`). At hardness 1 the second segment is never used. The tooltip says hardness 0 "will draw nothing" (`mp-json`).

### Krita default circle mask: solid core, linear fade in squared distance

`KisCircleMaskGenerator::valueAt` (`kr-libs/image/kis_circle_mask_generator.cpp` 71–91) returns 0 for opaque and 255 for transparent: `n = (x/rx)^2 + (y/ry)^2`, `nf = n` scaled by the fade coefficients, and `value = 255 * n * (nf - 1) / (nf - n)` when `nf >= 1`.

**Derived:** for a round brush with fade `f` (1 = hard), the dab is fully opaque for `d/r < f`. Between `d = f*r` and `d = r`, alpha falls linearly in `(d/r)^2` from 1 to 0. That is the same shape family as libmypaint's segment 2, with a flat core instead of segment 1.

Krita also ships Gaussian and curve-based ("soft") circle generators (`kis_gauss_circle_mask_generator.cpp`, `kis_curve_circle_mask_generator.cpp`).

### GIMP

GIMP brushes are mask images. The parametric ("generated") brush is outside the files read here (`app/core/gimpbrushgenerated.c` was not checked). **Unconfirmed:** the exact GIMP hardness formula.

---

## 3. Opacity vs flow within one stroke

Overlapping dabs compound. On the stroke's centre line each pixel is covered by about `1/spacing` dabs. With per-dab alpha `a`, the result after `N` dabs is `1 - (1 - a)^N`. Engines handle this in one of two ways.

### A. Per-dab alpha with a linearisation correction (libmypaint)

- The final per-dab opacity is `opaque * opaque_multiply`, clamped to [0, 1] (`mp-brush` 1042–1047). By convention `opaque_multiply` is the one mapped to pressure. That mapping is "responsible to stop painting when there is zero pressure" (`mp-json`, `opaque_multiply`).
- `opaque_linearize` (default 0.9) rewrites the per-dab alpha so that the user's opacity means the opacity of the **finished stroke** (`mp-brush` 1049–1073):

  ```
  n          = (dabs_per_actual_radius + dabs_per_basic_radius) * 2      // dabs per pixel, estimated
  n          = max(n, 1)
  n          = 1 + opaque_linearize * (n - 1)
  alpha_dab  = 1 - (1 - opaque)^(1/n)
  ```

  With the defaults, `n = 1 + 0.9 * (4 - 1) = 3.7`. **Derived.** The code comment admits the estimate ignores radius changes during the stroke.
- The dab is composited straight onto the layer, source-over, in premultiplied 15-bit fixed point (`draw_dab_pixels_BlendMode_Normal_and_Eraser`, `mp-modes` 297–320). So there is no stroke buffer, and a stroke that crosses itself darkens where it crosses.

### B. A stroke buffer with an opacity ceiling (GIMP "constant" mode, Krita "wash")

- **GIMP**, default non-incremental mode (`GIMP_PAINT_CONSTANT`, `gimp-app/paint/gimppaintcore.c` 1294–1330): each dab's mask is merged into a per-stroke `canvas_buffer`, and the buffer is applied to the layer. The merge (`gimp-app/paint/gimppaintcore-loops.cc` 1320–1336) is:

  ```
  if (paint_opacity > canvas) canvas += (paint_opacity - canvas) * mask * paint_opacity
  ```

  So within one stroke a pixel approaches `paint_opacity` and never goes past it, however many dabs overlap. "Incremental" mode, and the stipple path (`canvas += (1 - canvas) * mask * opacity`), build up without a ceiling.
- **Krita** keeps two values per dab: **opacity** and **flow** (`KisFlowOpacityOption2::apply`, `kr-plugins/paintops/libpaintop/KisFlowOpacityOption.cpp` 40–46; `KisBrushOp::paintAt` passes `dabOpacity, dabFlow`, `kis_brushop.cpp` 128–140). The "alpha darken" composite (`kr-libs/pigment/compositeops/KoCompositeOpAlphaDarken.h` 60–100, 116–156) treats opacity as the ceiling the pixel's alpha may reach within the stroke and flow as how fast each dab moves the pixel towards it:
  - In the non-wash ("clamp") branch: `if src > dst: dst = lerp(dst, src, flow)`.
  - In the wash branch: `fullFlowAlpha = opacity > dst ? lerp(dst, opacity, mask) : dst`, and then `lerp(zeroFlowAlpha, fullFlowAlpha, flow)`, where `zeroFlowAlpha` is the union `src + dst - src*dst`.
  - In "hard" mode the wrapper multiplies the ceiling by flow (`KoAlphaDarkenParamsWrapperHard`: `opacity = flow * opacity`, `kr-libs/pigment/compositeops/KoAlphaDarkenParamsWrapper.h` 15–19). In "creamy" mode it does not (same file, 43–46).
- **Unconfirmed:** which Krita setting switches between direct "build-up" painting and indirect "wash" painting on a temporary layer. `KisFlowOpacityOption2` reads an `m_indirectPaintingActive` flag (line 43), but the code that sets it was not read.

### Trade-off in short

| | Per-dab alpha (A) | Stroke buffer with ceiling (B) |
|---|---|---|
| Overlap within a stroke | darkens | capped at the stroke's opacity |
| Pressure → opacity | pressure sets the dab alpha, which compounds | pressure sets the ceiling, flow the build-up |
| Memory | none extra | one buffer per stroke (layer-sized, or tiles touched) |
| Cost per dab | one blend into the layer | one blend into the buffer, plus compositing the buffer for display |
| Undo | still needs a copy of the touched region | the buffer *is* the stroke's change |

---

## 4. Pressure: mapping, curves, minimum size, zero pressure

- **libmypaint** maps every setting through piecewise-linear curves of its inputs and adds the results to a base value (`mypaint_mapping_calculate`, `mp-map` 146–186). Radius is logarithmic (`radius_logarithmic`, default 2.0, "0.7 means 2 pixels, 3.0 means 20 pixels", `mp-json`). The actual radius is `exp(radius_log)` (`mp-brush` 895–896), so a pressure mapping on it scales the size multiplicatively. `pressure_gain_log` multiplies raw pressure by `exp(gain)` (`mp-brush` 781; `mp-json`: range ±1.8). Pressure is clamped at 0 (`mp-brush` 1328).
- **Minimum size:** libmypaint clamps the radius to `[0.2, 1000]` px (`ACTUAL_RADIUS_MIN/MAX`, `mp-brush` 52–53, 897–898). Krita skips a dab whose `scale * width < 0.01` (`checkSizeTooSmall`, `kis_paintop_utils.h` 157–160).
- **Krita** has two curves in series:
  1. A global tablet pressure curve. Its default is the identity `"0,0;1,1;"` (`DEFAULT_CURVE_STRING`, `kr-libs/image/kis_cubic_curve.h` 21; `KisConfig::pressureTabletCurve`, `kr-libs/ui/kis_config.cc` 1693–1708). It is sampled into a 1025-entry table (`LEVEL_OF_PRESSURE_RESOLUTION = 1024`) and read with linear interpolation (`kr-libs/ui/tool/kis_painting_information_builder.cpp` 26, 47–48, 179–181).
  2. A per-option curve on each brush parameter (size, opacity, flow, …): a cubic spline through user control points (`KisCubicCurve`, `kis_cubic_curve.cpp`; `KisCurveOption`).
- **Zero pressure at contact.** libmypaint works around tablets that send no motion without pressure: if more than 100 ms passed and pressure goes from 0 to non-zero, it first moves to the new point at zero pressure, so pressure is not interpolated across the gap (`mp-brush` 1346–1351). Its optional `stroke_threshold` (default 0) has hysteresis: a stroke starts above `threshold` and ends below `0.9 * threshold` (`mp-brush` 754–765). The tooltip says "MyPaint does not need a minimum pressure to start drawing" (`mp-json`).
- **Interpolation between samples:** both libmypaint and Krita interpolate pressure linearly between dab positions (`step_dpressure = frac * Δpressure`, `mp-brush` 1443; `KisPaintInformation::mix`).

---

## 5. Smoothing and stabilising, and their latency

At about 133 Hz (unconfirmed for the CTH-480; see #4), one packet is about 7.5 ms apart. Every smoother below trades lag for steadiness. The lag figures are **Derived** from the code and the defaults.

| Algorithm | Where | What it does | Lag |
|---|---|---|---|
| **None** | Krita `NO_SMOOTHING` (`kis_tool_freehand_helper.cpp` 662–664) | straight segment from the previous sample to the new one | 0. Fast curves show polygon corners. |
| **Exponential (slow tracking)** | libmypaint `slow_tracking` (`mp-brush` 1393–1395) | `pos += (input - pos) * (1 - exp(-100*dt / S))`, so the time constant is `S/100` s. The `_per_dab` variant steps per dab, not per second (`mp-brush` 827–829). | about `v * S/100` behind the pen at speed `v`. The default `S = 0` disables it (range 0–10, i.e. τ up to 100 ms). |
| **Bezier between samples (Krita "Basic", the default type 1)** | `kis_tool_freehand_helper.cpp` 631–660, control points 387–470; default type `lineSmoothingType = 1` (`kis_config.cc` 2343–2346) | draws a cubic from the sample before last to the last sample, using tangents through the new sample | one input sample (≈7.5 ms at 133 Hz). Rounds the polygon corners. |
| **Weighted (Gaussian) average** | Krita `WEIGHTED_SMOOTHING` (`kis_tool_freehand_helper.cpp` 536–628); GIMP "Smooth stroke" (`gimp-app/paint/gimppaintcore.c` 1664–1720) | new position = Gaussian-weighted mean of past samples. Krita weights by **accumulated distance** back along the path, with σ = distance/3 (default 50 px, scaled by zoom; interpolated between min and max by speed). Krita's "tail aggressiveness" (default 0.15) shortens the window when pressure falls, so line ends are not cut. GIMP weights by accumulated velocity, with quality 20 samples and factor 50 by default (`gimppaintoptions.c` 79–80). Krita can smooth pressure too (off by default). | the output trails by part of the window. Roughly σ-scale distance when moving. Stroke ends come up short unless handled. |
| **Stabiliser (moving average on a clock)** | Krita `STABILIZER` (`kis_tool_freehand_helper.cpp` 798–815, 840–935) | a timer polls every 15 ms (50 ms on Windows; `stabilizerSampleSize`, `kis_config.cc` 2844–2854). It resamples input at 1 ms steps (`KisStabilizedEventsSampler`, default `sampleTime = 1`) and paints the **uniform average** of the last N samples (default N = 50, `lineSmoothingDistance`). It also smooths pressure ("stabilize sensors", default on). On pen-up it can "finish" the line by flushing the queue (default on, 937–950). | queue of 50 × 1 ms means ≈25 ms average lag at steady speed, plus up to 15 ms of polling. It keeps drifting after the pen stops. |
| **Dead zone ("delay distance")** | Krita stabiliser option, default on, 50 px divided by zoom (`kis_tool_freehand_helper.cpp` 882–897; outline drawn at 243–249) | samples within R of the last painted point are not painted | distance lag up to R. Small wobbles are swallowed entirely. |
| **Pulled string ("lazy brush")** | `lazy-brush` `LazyBrush.ts` 189–235 | the brush point stays still while the pointer is inside radius R. Outside, it moves toward the pointer by `distance − R` (with optional friction). | no time lag. A fixed **distance** lag of R. The stroke ends R short unless the end is snapped to the pen. Commercial "rope" stabilisers such as Lazy Nezumi are described the same way, but that is **Unconfirmed** here (site unreachable). |
| **Catmull-Rom event fill** | GIMP `gimp-app/display/gimpmotionbuffer.c` 396–416, 540–570 | when consecutive events are ≥ 6 px apart (`EVENT_FILL_PRECISION`, line 38), inserts points on a Catmull-Rom spline through the last 4 events | delays the output by one event. It is interpolation, not smoothing: it removes polygon corners at speed but not hand jitter. |

Notes:
- Krita measures its weighted smoothing in distance, not time, because "time measurements are too unstable in realworld environment" (`kis_tool_freehand_helper.cpp` 520–533). The code says the algorithm comes from GIMP and from https://bugs.kde.org/show_bug.cgi?id=281267.
- Smoothers that look back over history work in canvas pixels. Krita scales their distances by zoom by default (`useScalableDistance`, default true, `kis_config.cc` 2415).

---

## 6. Sub-pixel dab placement and anti-aliasing

- **libmypaint** evaluates the mask at pixel centres `(xp + 0.5, yp + 0.5)` relative to a float dab centre (`calculate_rr`, `mp-surf` 237–249). So every dab is positioned to sub-pixel precision with no cached masks. For radius < 3 px it uses an area-approximating `calculate_rr_antialiased` (`mp-surf` 277–354, chosen at 433–449). It also has an **`anti_aliasing`** setting (default 1.0 px) that lowers hardness and raises radius until the fade is at least 1 px wide, keeping the optical radius (`mp-brush` 1195–1215). `snap_to_pixel` (default 0) does the opposite, for pixel-art brushes (`mp-brush` 1217–1240).
- **Krita** splits the dab position into integer and fraction (`KisPaintOp::splitCoordinate`, `kr-libs/image/brushengine/kis_paintop.cc` 83–90) and renders the mask with the fraction as an offset (`centerX = hotSpot.x() - 0.5 + subPixelX`, `kr-libs/brush/kis_auto_brush.cpp` 323). Dabs smaller than 10 px are **supersampled** 3×3, and those below 1 px 6×6 (`shouldSupersample`, `kr-libs/image/kis_base_mask_generator.cpp` 117–125; `kr-libs/image/kis_brush_mask_scalar_applicator.h` 39–59). The circle generator adds 1 px when "antialias edges" is on (`kis_circle_mask_generator.cpp` 81–85; fade maker `kr-libs/image/kis_antialiasing_fade_maker.h` 52–78).
- **GIMP** caches sub-pixel copies of the mask. The fraction is quantised to `KERNEL_SUBSAMPLE + 1 = 5` steps per axis, and each copy is made with 3×3 kernels (`gimpbrushcore.h` 23; `gimpbrushcore-kernels.h` 10–12; `gimpbrushcore-loops.cc` 230–250). The "hard" mode (pencil) snaps to whole pixels instead (`gimp_brush_core_solidify_mask`, `gimpbrushcore.c` 1144–1148). Coordinates exactly on integers are nudged by 1e-5 to avoid rounding glitches (`gimpbrushcore.c` 425–445).
- **Precision:** libmypaint stores masks and pixels as 15-bit fixed point (`1<<15`, `mp-modes` 307–313), and Krita's mask is 8-bit (`quint8`). Low per-dab alpha in 8 bits can lose small increments and stall or band. **Derived** from the integer arithmetic.

---

## 7. The eraser end

- **Erasing is the same brush blended toward transparency.** libmypaint has an `eraser` setting from 0 to 1, "1.0 standard eraser, 0.5 pixels go towards 50% transparency" (`mp-json`). It is implemented as a target alpha in the same normal blend: `color_a = eraser_target_alpha` in `draw_dab_pixels_BlendMode_Normal_and_Eraser` (`mp-modes` 297–320). GIMP's eraser paints with the `ERASE` layer mode, or `ANTI_ERASE` when that option is set (`gimp-app/paint/gimperaser.c` 117–125).
- **The eraser end selects a separate, remembered brush.**
  - MyPaint: when the active device is an eraser (`Gdk.InputSource.ERASER`, or "eraser" in the device name, `mp-app device.py` 662–668), it switches to that device's last brush, or to a default eraser brush (`device.py` 404–405; `brushmanager.py` 63, 590–594: `deevad/kneaded_eraser_large`, with `eraser = 1.0` as fallback).
  - Krita: when the pointer type is `Eraser`, it loads the preset last used with the eraser on that tablet (`LastEraser_<tabletId>`, `kr-libs/ui/kis_paintop_box.cc` 921–935). Its separate "eraser mode" toggle can keep its own size and opacity (`kis_paintop_box.cc` 1141–1171, options `useEraserBrushSize`/`useEraserBrushOpacity`).
- So the common pattern has two layers. The pen end and the eraser end each remember their own tool and size. Erasing is a blend mode of the same dab engine, not a separate engine.

---

## 8. Implications for cth_paint

These are facts and options to bring to #9. They are not decisions.

1. **Input shape.** The CTH-480 gives position and 0–1023 pressure, with no tilt (#4). Every engine above needs only `(x, y, pressure, time)` per sample, so tilt-free is not a limitation for a round brush. Krita's pressure table is exactly 1025 entries, which matches 1024 levels one-to-one.
2. **Spacing algorithm.** libmypaint-style carry-over ("dabs owed, with the fraction kept") and Krita-style carry-over ("distance left until the next dab") are equivalent for a round brush. Either is a small pure function `(state, sample) -> (state, [Dab])`, which is easy to test headlessly in `PaintCore`. Spacing should follow the *current* dab size, recounted per dab. Typical values are 0.05–0.25 of the diameter.
3. **Hardness.** One parameter `h` with a flat core and a linear or squared-distance falloff (the Krita circle) is the simplest. libmypaint's two-segment curve gives a softer centre. Both are a few lines per pixel and need only Foundation math (`exp` and `pow` are in Foundation; no `simd` is needed for plain loops).
4. **Opacity model: the main fork.** Option A (per-dab alpha, with or without the `1-(1-α)^(1/n)` correction) needs no extra buffer, but strokes darken where they cross themselves. Option B (a stroke buffer with an opacity ceiling, plus flow) gives the "one stroke = flat opacity" look of GIMP and Krita. As a side effect, the stroke buffer is the natural undo unit and the natural live-preview layer. It costs a buffer per stroke and a composite step on display.
5. **Pressure curve.** A minimal setup is a global curve (identity by default, optionally a gamma or a 1025-entry table) feeding size and/or opacity mappings with a minimum size. libmypaint's floor is 0.2 px radius. A practical v1 floor is a "minimum size %" setting, as in Krita's curve range. **Unconfirmed:** how much pressure the CTH-480 reports at first contact. The recorder (`tools/record.swift`) can measure it.
6. **Smoothing and latency budget.** At about 7.5 ms per packet: Catmull-Rom or Bezier interpolation costs one packet of lag and fixes corners. A pulled string costs no time but a fixed distance. A Krita-style stabiliser costs about 25–40 ms. A Gaussian average lags by part of its window. Smoothing can be deferred: a "none" or "interpolate only" v1 is how Krita and GIMP behave with smoothing off. A smoother placed between `TabletInput` and dab stamping is a pure function, so it can be added later without touching the dab code.
7. **Sub-pixel and AA.** Evaluating the mask analytically at pixel centres for a float centre (libmypaint) needs no mask cache and gives sub-pixel placement for free. Small dabs (< 3–10 px) need either supersampling (Krita: 3×3, 6×6) or an area approximation (libmypaint), or thin strokes turn dashed. A 1 px minimum fade (libmypaint `anti_aliasing = 1`) is a cheap guard. Use at least 16-bit or float accumulation if per-dab alpha is low.
8. **Eraser end.** The prevailing pattern is the same dab engine with an "erase" blend (destination alpha toward 0), with the eraser end remembering its own size and settings. The pen and eraser ends arrive as separate tools in the packet stream (#4), so the switch can be driven by the parser's tool field.
