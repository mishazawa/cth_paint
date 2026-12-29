# Layered file formats for a paint app

Research for [#22 Layered file formats for a paint app](https://github.com/mishazawa/cth_paint/issues/22),
feeding the grilling ticket [#13 File format](https://github.com/mishazawa/cth_paint/issues/13).
Done on 2026-12-29 in the agent cloud container. This note lists facts and trade-offs; it does
not pick a format.

Source versions read (all public, cloned from GitHub):

| Source | Commit |
|---|---|
| OpenRaster spec, site source [KDE/websites-openraster-org](https://github.com/KDE/websites-openraster-org) (`conf.py`: version 0.0.6) | `febacf9` (2023-12-16) |
| Krita [KDE/krita](https://github.com/KDE/krita) | `d2dc289` (2026-12-29) |
| MyPaint [mypaint/mypaint](https://github.com/mypaint/mypaint) | `95deec3` (2026-12-18) |
| GIMP [GNOME/gimp](https://github.com/GNOME/gimp) | `c1415db` (2026-12-29) |
| [swiftlang/swift-corelibs-foundation](https://github.com/swiftlang/swift-corelibs-foundation) | `a8b50ed` (2026-12-19) |
| [swiftlang/swift-foundation](https://github.com/swiftlang/swift-foundation) | `d113ddb` (2026-12-19) |
| PNG spec, W3C source [w3c/png](https://github.com/w3c/png) (`index.html`, 3rd edition) | `e200ab5` (2026-10-08) |
| RFC 1950/1951 as shipped in [madler/zlib](https://github.com/madler/zlib) `doc/` | HEAD |

Blocked by the container's network policy, so **not read directly**: openraster.org,
the Adobe Photoshop File Formats Specification (adobe.com), w3.org, rfc-editor.org, and
PKWARE's ZIP APPNOTE. The OpenRaster and PNG texts above are the specs' own source
repositories. PSD facts come from two working writers (GIMP, Krita) instead of Adobe's text;
where that matters it is marked.

## Short answer

- **OpenRaster** is a ZIP of `mimetype` + `stack.xml` + one PNG per layer + `mergedimage.png`
  + `Thumbnails/thumbnail.png`. Krita, GIMP and MyPaint read and write it. It has layers,
  groups, opacity, visibility, blend modes, offsets, and room for app-specific data.
- **PSD** is a big-endian binary format. A minimal layered RGBA PSD needs no zlib: layer and
  composite channels can be raw or PackBits RLE. Photoshop, Krita and GIMP open it. Groups and
  Unicode names need extra tagged blocks.
- **Own format** (package directory or ZIP, JSON manifest, PNG or raw tiles) gives full control
  and the simplest versioning, but no other app opens it.
- **Foundation on Linux has no compression API.** `NSData.compressed(using:)` and the
  `Compression` framework are Apple-only; `import zlib` fails on Linux. Verified with Swift 6.4.4.
- **Writing** PNG and ZIP with Foundation only is small: ~60 lines of hand-written Swift
  (CRC-32, Adler-32, stored deflate blocks, stored ZIP) produced a valid `.ora` here. The catch
  is size: stored PNGs are uncompressed (a 4096×4096 RGBA layer is 64 MiB).
- **Reading** files from other apps, and writing small files, needs real deflate/inflate:
  hand-written (several hundred lines, estimate), zlib through a SwiftPM system-library target
  (a C library, so the dependency rule applies), or ImageIO/Compression at the macOS edge only.

## 1. OpenRaster (.ora)

### Container

From `baseline/file-layout-spec.rst`:

- A ZIP file. "Only DEFLATED and STORED should be used." Names are case-sensitive UTF-8 (set
  the ZIP UTF-8 flag for non-ASCII names). ZIP64 is needed above 4 GB.
- Required entries:
  - `mimetype`: **first** entry, **STORED**, exactly `image/openraster`, no newline.
  - `stack.xml`: the layer stack, UTF-8 XML.
  - `Thumbnails/thumbnail.png`: required; non-interlaced, 8 bits per channel, at most 256×256,
    aspect ratio kept; must not be referenced from any XML.
  - `mergedimage.png`: required since 0.0.2; the final composite, 8 or 16 bits per channel.
- `data/`: by convention where layer files live, referenced by full path (`data/layer2.png`).
  "Other data files, indexed elsewhere" are allowed there too.

### Layer stack

From `baseline/layer-stack-spec.rst` and `openraster-standard/schema.rnc`:

- Root `<image version w h [xres yres]>`. `version` is mandatory, SemVer, and is the **spec**
  version the file conforms to. `xres`/`yres` default to 72 ppi.
- `<stack>` = group; **the first child is the topmost**. Non-root stacks may have `name`,
  `opacity`, `visibility`, `composite-op`, `isolation` (`isolate` default, or `auto`).
- `<layer src [name x y opacity visibility composite-op]>`. `x`/`y` are signed integer pixel
  offsets, so a layer PNG can be cropped to its content. Opacity is a float 0.0–1.0.
  Visibility is `visible`/`hidden`.
- `composite-op` values: `svg:src-over` (default), `svg:multiply`, `svg:screen`,
  `svg:overlay`, `svg:darken`, `svg:lighten`, `svg:color-dodge`, `svg:color-burn`,
  `svg:hard-light`, `svg:soft-light`, `svg:difference`, `svg:color`, `svg:luminosity`,
  `svg:hue`, `svg:saturation`, `svg:plus`, `svg:dst-in`, `svg:dst-out`, `svg:src-atop`,
  `svg:dst-atop`. Maths: W3C Compositing and Blending Level 1.
- Extensions on the site: `selected` and `edit-locked` layer attributes
  (`extensions/*.rst`). Proposals (not baseline): animation, palettes, undo history, filters.
- The proposal `proposals/png-data-requirements.rst` says layer PNGs should not be interlaced
  and should carry colour-management chunks. It is a proposal, not baseline.

### What real apps write

| | Krita | GIMP 3 | MyPaint |
|---|---|---|---|
| Files | `plugins/impex/ora/ora_converter.cpp`, `kis_open_raster_stack_save_visitor.cpp` | `plug-ins/python/file-openraster.py` | `src/lib/document.py` |
| ZIP entries | DEFLATED (KoQuaZipStore, `Z_DEFAULT_COMPRESSION`) | **STORED** (`zipfile.ZIP_STORED`) | **STORED** (`zipfile.ZIP_STORED`) |
| `version` written | `"0.0.1"` | not written | `"0.0.5"` (`OPENRASTER_VERSION`) |
| Layer files | `data/layer%1.png`, cropped to content with `x`/`y` | PNG per layer | PNG per layer |
| Extras | `selected`, `edit-locked`, `alpha-preserve`, Krita filter layers as `applications:krita:…` | reads/writes `selected`, `edit-locked`; maps GIMP modes to `svg:*` | namespace `http://mypaint.org/ns/openraster`: app version, `data/mypaint-settings.json`, frame, EOTF |

Notes:

- Krita writes group `x`/`y` as 0 because "MyPaint treats layer's x and y relative to the
  group's x and y while Gimp and Krita think those are absolute values" (comment in the save
  visitor). Spec 0.0.6 now says stack `x`/`y` are not allowed and layer offsets are absolute.
- Neither GIMP nor MyPaint compresses the ZIP; PNG is already compressed. So a writer that only
  emits STORED entries is in line with two of the three main apps.
- Readers must tolerate a missing or old `version` (GIMP omits it; Krita says 0.0.1).
- MyPaint stores its own app version as a namespaced attribute and runs a compatibility check
  on load (`_compat_check` → `lib.meta.compatibility`), warning when the file is from a newer
  MyPaint. That is a working model for app-level versioning inside ORA.
- Pixels come from other apps as normal deflated PNGs, so **opening** their ORA files needs a
  PNG decoder with inflate, and for Krita files also ZIP inflate.

## 2. PSD

Adobe's spec was not reachable. Structure below is from GIMP's writer
(`plug-ins/file-psd/psd-export.c`, functions `save_header`, `save_layer_and_mask`,
`write_pixel_data`, `save_data`, `pack_pb_line`) and Krita's (`libs/psd/`, `libs/psdutils/psd.h`).

Sections, in order, all big-endian:

1. **Header** (26 bytes): `8BPS`, version 1 (2 = PSB, large documents), 6 reserved zero bytes,
   channel count, height, width, depth (8/16/32), colour mode (RGB = 3).
2. **Colour mode data**: length 0 for RGB.
3. **Image resources**: a length-prefixed list of `8BIM` blocks (resolution, guides, paths…).
   GIMP always writes some; whether Photoshop accepts an empty section is **not confirmed** here.
4. **Layer and mask information**: length; layer info length; layer count (GIMP writes it
   **negative** when the merged image has alpha, meaning the first alpha channel is the
   merged-result transparency); then per layer: bounds (top, left, bottom, right), channel
   count, per channel an ID (`-1` alpha, `0..2` RGB, `-2` mask) and data length, `8BIM`,
   a 4-char blend key (`norm`, `mul `, …), opacity byte 0–255, clipping, flags (bit 1 hidden),
   filler, extra-data length, mask data (0), blending ranges (0), layer name as a Pascal string
   padded to 4 bytes (max 255 bytes), then tagged blocks: `luni` (UTF-16 name), `lyid`,
   `lsct` (group start/end markers; groups are flat records bracketed by section dividers named
   `</Layer group>`). Then each layer's channel image data.
5. **Merged image data**: compression code, then all channels of the composite.

Compression codes (Krita `psd_compression_type`): 0 raw, 1 RLE (PackBits), 2 ZIP,
3 ZIP with prediction. GIMP writes RLE: per channel, a table of per-row byte counts, then the
PackBits rows. GIMP's PackBits encoder (`pack_pb_line`) is about 50 lines of C.

Trade-offs:

- Opens in Photoshop, Krita and GIMP; widest reach of the three options.
- Needs **no zlib** for writing or for reading raw/RLE files. Reading files from Photoshop that
  use ZIP compression (codes 2/3) would need inflate.
- Fiddly: big-endian lengths that must be back-patched after writing, even-byte and 4-byte
  padding rules, an alpha channel convention, and blend-mode key tables. GIMP's full writer is
  3,300 lines; a minimal RGBA-layers-only writer is much smaller (no estimate verified here).
- PSD is capped at 30,000 px per side (Krita `MAX_PSD_SIZE = 30000`); PSB goes beyond.
- The spec is Adobe's; parts are undocumented (GIMP comments that nested groups use the
  undocumented `lsdk` key instead of `lsct`).
- No natural place for app data (brush settings, document version) other than custom tagged
  blocks or image resources that other apps ignore.

## 3. Own format

Shapes seen in practice: a directory package (`Name.cthpaint/` with `manifest.json` and one
file per layer) or the same thing zipped. On macOS a package directory is what
`NSDocument`/`FileWrapper` handle natively; the headless core only needs `FileManager` and
`Codable`, both available on Linux.

Pixel payload choices:

| Payload | Linux core needs | Size | Notes |
|---|---|---|---|
| PNG per layer (stored deflate) | ~30 lines (checksums + stored blocks) | uncompressed | any image viewer can open a layer |
| PNG per layer (real deflate) | deflate encoder, or zlib | small | same as ORA layers |
| Raw RGBA tiles + own RLE | ~30 lines | small for sparse layers | not viewable outside the app; tiles let a save write only changed tiles |
| Raw RGBA, no compression | nothing | uncompressed | fastest, largest |

Trade-offs: total freedom (premultiplied or straight alpha, tiles, extra metadata, undo
history) and the easiest versioning, but no interchange. ORA can carry the same extras in
`data/` plus namespaced attributes, as MyPaint does, so "own format" and "ORA with extensions"
are closer than they look.

## 4. Versioning so old files still load

What the sources show:

- **ORA**: `image@version` is the spec version, not the app's. App data goes in namespaced
  attributes and extra files (MyPaint: `mypaint:version`, `data/mypaint-settings.json`).
  Readers in the wild already ignore unknown attributes and accept missing `version`.
- **PSD**: header version 1/2 only says PSD vs PSB; app data would be custom blocks.
- **Own format**: a single integer `formatVersion` in the manifest, decoded first; each old
  version keeps its own `Codable` struct and a pure `migrate(vN) -> vN+1` function; the loader
  chains migrations up to the current model. A file newer than the app is either refused with a
  clear error or loaded best-effort with a warning (MyPaint's choice is the warning callback).

CLAUDE.md already requires "files from older format versions still load"; in practice that
means keeping one checked-in fixture file per released format version and a test that loads
each.

## 5. PNG and ZIP with Foundation only on Linux

### What Foundation offers

- swift-corelibs-foundation and swift-foundation contain **no** `compressed(using:)`,
  `decompressed(using:)` or `CompressionAlgorithm` (grep of both trees; only hit is a test
  helper). zlib appears only as a link dependency of curl in `FoundationNetworking`
  (`Sources/FoundationNetworking/CMakeLists.txt`, `Package.swift` `ZLIB_LIBRARY_PATH`), not as
  API.
- Apple docs: `NSData.compressed(using:)` and `NSData.CompressionAlgorithm.zlib` are macOS
  10.15+ / iOS 13+ only; the `Compression` framework is Apple-only. Its `COMPRESSION_ZLIB` is
  "the raw DEFLATE format as described in RFC 1951", encoder at level 5 only
  ([COMPRESSION_ZLIB](https://developer.apple.com/documentation/compression/compression_zlib)).
  So even on macOS a PNG or ZIP writer adds the zlib header and Adler-32 (PNG) itself.
- Checked with `swiftc -typecheck` on Linux, Swift 6.4.4 (recipe from
  `research/cloud-swift-tests.md`):

  | Code | Linux |
  |---|---|
  | `(data as NSData).compressed(using: .zlib)` | error: no member `compressed` |
  | `NSData.CompressionAlgorithm.zlib` | error: no member `CompressionAlgorithm` |
  | `import zlib` | error: no such module |
  | `import Compression` | error: no such module |

### What the formats require

- PNG (W3C spec, `index.html`): only compression method 0, "deflate compression with a sliding
  window of at most 32768 bytes", wrapped as a zlib datastream; blocks may be "raw
  (uncompressed) data" or Huffman-coded; the zlib trailer is Adler-32, chunk CRCs are CRC-32.
  PNG alpha is **not premultiplied** ("PNG does not use premultiplied alpha").
- Deflate (RFC 1951 §3.2.4): a non-compressed block (`BTYPE=00`) is a header, `LEN`, `NLEN`,
  then up to 65,535 literal bytes. zlib (RFC 1950): 2-byte header, data, Adler-32.
- ZIP: STORED entries need only local headers, a central directory, an end record and the
  same CRC-32 as PNG. (APPNOTE not reachable; layout verified by Python's `zipfile` reading
  the output below.)

### Verified prototype

A throwaway SwiftPM package (Foundation only, Swift 6 mode) with hand-written CRC-32, Adler-32,
a PNG writer using stored deflate blocks and filter type 0, and a STORED ZIP writer: **63 lines**
of code. It wrote a 64×48 RGBA PNG and a five-entry `.ora` (`mimetype` first). Checks:

- Python `zipfile.testzip()` passed; all entries method 0 (STORED); `file` reports
  "Zip data (MIME type "image/openraster"?)".
- Every PNG chunk CRC matched `zlib.crc32`; `zlib.decompress` of IDAT gave the expected
  12,336 bytes; Pillow opened it as RGBA 64×48 with the painted pixel values.
- 4096×4096 RGBA layer through the same path: 67,118,148 bytes in 0.43 s (release build).

Not tested: opening the `.ora` in Krita/GIMP/MyPaint (needs a desktop).

### The size problem and the options

Python zlib on a synthetic 4096×4096 layer with ~300 soft strokes (filter none):
stored 64.00 MiB, zlib level 1 0.32 MiB (0.09 s), level 6 0.10 MiB (0.17 s). Real paintings
will differ, but the gap is two orders of magnitude for sparse layers.

| Option | Linux core | Dependency rule | Cost |
|---|---|---|---|
| A. Stored deflate only | yes | none | huge files; cannot read other apps' PNG/ORA |
| B. Hand-written deflate encoder + inflate decoder | yes | none | estimate: a few hundred lines plus tests for inflate (Huffman tables, LZ77 back-references); a simple encoder (fixed Huffman, RLE of zeros) is smaller but compresses less. **Not prototyped.** |
| C. zlib via a SwiftPM `.systemLibrary` target (`module.modulemap` with `link "z"`) | yes | zlib is a C system library, not an Apple framework, so per CLAUDE.md it needs the developer's approval | Verified on Linux: `compress2` from zlib 1.3 linked and ran (1 MiB zeros → 1,039 bytes). Needs `zlib1g-dev` on Linux (already in the Swift image's apt list). That macOS SDK ships `zlib.h`/`libz` and the same modulemap works there is **not verified** in this session. |
| D. Codec at the edge: core produces layer buffers + manifest; macOS encodes with ImageIO (PNG) or Compression (+ own zlib header/Adler-32) | core yes, codec no | Apple frameworks only | Linux tests cover structure and round-trip only through a test codec (e.g. option A); real PNG bytes are only produced on the Mac |
| E. Own format with own RLE on raw tiles | yes | none | small for sparse layers, ~30 lines; files are not PNG and not interchangeable |

## Implications for cth_paint

Facts that bear on #13, without a choice:

- v1 already needs **PNG export**, so some PNG encoder exists whatever the save format is.
  The same encoder serves ORA layers; PSD would be a second, separate writer.
- With Foundation only, the Linux-testable core can **write** valid ORA/PNG/ZIP today with
  ~60 lines, but files are uncompressed. Small files need option B, C or D; **opening**
  ORA/PNG from other apps needs an inflate decoder (B or C) or ImageIO on the Mac (D).
- If PaintCore keeps premultiplied alpha internally, PNG (and so ORA) requires converting to
  straight alpha on save and back on load; round-trip tests should allow for the precision loss
  at low alpha.
- ORA's required `mergedimage.png` and thumbnail mean a save must also composite the whole
  document and downscale it, which costs time on large canvases.
- ORA offsets (`x`/`y`) allow cropping each layer to its painted bounds, which also shrinks
  stored files; Krita does this.
- An app version and settings fit into ORA via a namespaced attribute and a `data/*.json`
  file (MyPaint pattern), so ORA can serve both as the native format and for exchange;
  the trade-off is being bound to ORA's model (one PNG per layer, whole-file rewrite on save).
- PSD is the only option Photoshop opens, and it needs no zlib for writing, but it is the
  most work to get right and the least friendly to app-specific data.
- Whatever is chosen, CLAUDE.md's "older format versions still load" becomes one fixture per
  released version plus a load test.

## Open / unconfirmed

- Adobe's PSD text was not read; PSD details come from GIMP and Krita writers.
- Whether Photoshop opens a PSD with an empty image-resources section.
- Whether Krita/GIMP/MyPaint open the prototype `.ora` (not tried on a desktop).
- Whether the zlib system-library target builds unchanged on macOS 15 with the Xcode SDK.
- Line count for a hand-written inflate/deflate (option B) is an estimate, not measured.
