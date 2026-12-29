# Undo in tile-based paint apps

Research for issue #20. It feeds the grilling ticket #12 ("Undo model"). The question: how tile-based raster editors implement undo (tile snapshots vs. command/inverse), how deep history goes and what bounds it, whether undo tiles are compressed, what counts as one step, how layer operations fit in, and what of this suits a Swift app built from value types.

This note gives facts and trade-offs. It does not decide; #12 does.

Every claim is tagged with its source. **Unconfirmed** marks what could not be pinned to a primary source. Memory numbers marked _estimate_ are arithmetic from the tile sizes below, not measurements.

## Sources

| Tag | Source | Version used |
|---|---|---|
| `krita` | KDE Krita, https://github.com/KDE/krita (paths below under `libs/`) | `master` at `d2dc289` (2026-12-29) |
| `gimp` | GIMP, https://github.com/GNOME/gimp (paths under `app/`) | `master` at `c1415db` |
| `gegl` | GEGL, https://github.com/GNOME/gegl | `master` at `5a03c48` |
| `mypaint` | MyPaint, https://github.com/mypaint/mypaint (paths under `src/lib/`) | `master` at `95deec3` |
| `libmypaint` | libmypaint, https://github.com/mypaint/libmypaint | `master` at `d5a88fb` |
| `pinta` | Pinta, https://github.com/PintaProject/Pinta | `master` at `9fedfda` |
| `swift` | Swift `docs/OptimizationTips.rst`, https://github.com/swiftlang/swift | `main` at `6228f66` |

Line numbers refer to these versions. Paint.NET is closed source since 3.36; it was **not checked**.

---

## 1. Two families: tile snapshots and commands with inverses

Every editor checked uses **both**. The history is a list of command objects with `undo`/`redo`. Commands on pixels store old pixel data (a snapshot of the tiles they touched); commands on structure (add, remove, reorder layers, change properties) store just enough to reverse themselves.

The reason pixel commands store data: a brush dab composites over existing pixels and loses information (`over` with alpha, eraser, clamping), so there is no closed-form inverse. None of the four editors attempts one.

| Editor | Pixel step stores | Structure step stores | Source |
|---|---|---|---|
| Krita | Old tile data of every tile the transaction wrote (copy-on-write mementos) | `KUndo2Command` subclasses, e.g. `image/commands/kis_image_layer_add_command.cpp`, `kis_image_layer_remove_command.cpp`, `kis_node_property_list_command.cpp` | `krita` |
| GIMP | A `GeglBuffer` with the old pixels of the stroke's bounding rectangle, aligned out to tile edges | `GimpLayerUndo` holds the layer object, its old parent and position | `gimp` |
| MyPaint | A shallow copy of the layer's tile dictionary taken before the stroke, plus one taken after | `AddLayer`, `RemoveLayer`, `MoveLayer`, `SetLayerOpacity`, ... commands | `mypaint` |
| Pinta | Whole old layer surface, or a per-pixel diff of it (not tiled) | `AddLayerHistoryItem`, `DeleteLayerHistoryItem`, `SwapLayersHistoryItem`, ... | `pinta` |

---

## 2. Krita: copy-on-write tiles plus a memento manager

### Tiles

- Tile is 64 × 64 pixels (`image/tiles3/kis_tile_data_interface.h` 24–25, `__TILE_DATA_WIDTH 64`, `__TILE_DATA_HEIGHT 64`). At 4 bytes per pixel (RGBA8) a tile's data is **16 KiB**.
- A `KisTile` points to a `KisTileData` with a users count. Writing goes through `KisTile::lockForWrite` (`image/tiles3/kis_tile.cc` 221–262): if the data has more than one user (`lazyCopying()`, `m_usersCount > 1`, line 219), the tile clones the data, takes the clone, releases the old one and calls `mementoManager->registerTileChange(this)`. This is classic copy-on-write at tile granularity.

### Mementos

`image/tiles3/kis_memento_manager.h` and `.cc`:
- `registerTileChange` (`.h` 53–64 comment, `.cc` 113–133): when a tile gets new data through COW, the manager wraps it in a `KisMementoItem` in the **index** (the working set of the open transaction). On `commit()` the item becomes a co-owner of that tile data, "a rightful co-owner of the tileData and COW participant. It means that tileData won't be ever changed since then. Every write request to the original tile will lead to duplicating tileData and registering it here again" (`.h` 53–62).
- `commit()` (`.cc` 166–211): each indexed item gets a `parent` = the previous head version of that tile; the list becomes one revision appended to `m_revisions`; `m_headsHashTable` holds the newest version of each tile.
- `rollback()` (`.cc` 265–320): takes the last revision; for each item removes the current tile from the device's hash table and puts the **parent tile** back. No pixels are copied; undo is pointer swaps, O(tiles in the revision). The revision moves to `m_cancelledRevisions` for redo. `rollforward()` (`.cc` 322–351) does the reverse.
- `getMemento()` (`.cc` 229–255) starts a named transaction and clears the redo list (`m_cancelledRevisions.clear()`, 247): a new edit drops redo history.
- `purgeHistory(oldest)` (`.cc` 353–) drops all revisions older than a memento. `KisTransactionData`'s destructor calls it (`image/kis_transaction_data.cpp` 118), so when the undo stack deletes an old command, its tile history is freed.

### One undo step = one transaction

- `KisTransactionData::init` takes a memento from the paint device's data manager (`image/kis_transaction_data.cpp` 112); `undo()` calls `rollback(memento)` (297), `redo()` calls `rollforward(memento)` (273). The first `redo()` is a no-op because the work is already done when the command is pushed (249–259).
- A freehand stroke opens one `KisTransaction` per target device when it begins (`ui/tool/strokes/kis_painter_based_stroke_strategy.cpp` 311) and pushes `m_transaction->endAndTake()` when it finishes (457–464). So pen-down to pen-up is one step.
- The transaction also saves the device's offset and default pixel (`kis_transaction_data.cpp` 93–94; `kis_tiled_data_manager.h` 142–180), so "clear layer to a colour" is cheap: it changes the default pixel and drops tiles.

### Depth, merging, memory

- Undo stack limit default **200** steps (`ui/kis_config.cc` 192–194, `undoStackLimit`). `KUndo2QStack` deletes the oldest commands beyond the limit (`command/kundo2stack.cpp` 608–611). There is no byte budget on the stack itself.
- Optional "cumulative undo" merges nearby strokes; off by default (`ui/kis_config.cc` 202–204). Its defaults: keep the last 10 steps unmerged, merge steps older than 5000 ms, at most 1000 ms apart, groups at most 5000 ms long (`command/KisCumulativeUndoData.h` 24–27; logic in `kundo2stack.cpp` 777–828).
- Memory is bounded by the **tile store**, not the undo stack. Hard limit default 50 % of RAM, soft limit 2 % (`image/kis_image_config.cpp` 195–210). Above the limits, `KisTileDataSwapper` writes tile data to a swap file, first only "historical" tiles: data held only by history (`image/tiles3/swap/kis_tile_data_swapper.cpp` 148–151; `historical()` = "mementoed() && numUsers() <= 1", `kis_tile_data_interface.h` 176–181). Swap max 4096 MiB (`kis_image_config.cpp` 141–144).
- **Compression**: tiles going to swap are compressed with LZF (`tiles3/swap/kis_swapped_data_store.cpp` 29, 63; `kis_tile_compressor_2.cpp` 13, `"LZF"`). Tiles kept in RAM for undo are not compressed (no compression call was found on the memento path).
- A background `KisTileDataPooler` thread pre-clones tile data that is shared, so the COW clone at the first dab of a stroke does not allocate on the painting thread (`tiles3/kis_tile_data_pooler.h`; `commit()` and `rollback()` "kick" it, `kis_memento_manager.cc` 212, 319).

---

## 3. GIMP: copy the stroke's rectangle into an undo buffer

- At stroke start GIMP duplicates each target drawable's whole buffer (`paint/gimppaintcore.c` 432–433, `gimp_gegl_buffer_dup`). GEGL copies tile-aligned regions by sharing tiles copy-on-write: `gegl_buffer_copy` takes a COW path when formats and tile sizes match (`gegl/buffer/gegl-buffer-access.c` 2460–2575, `gegl_tile_dup` at 2557), and `gegl_tile_dup` shares `src->data` and marks both tiles cloned (`gegl/buffer/gegl-tile.c` 119–140). So the "copy" is cheap until the stroke writes.
- At stroke end (`gimp_paint_core_finish`, `gimppaintcore.c` 511–) GIMP intersects the stroke's bounding box `x1,y1,x2,y2` with the drawable, aligns it outward to tile edges (`GEGL_RECTANGLE_ALIGNMENT_SUPERSET`, 589–590), copies that rectangle out of the undo buffer into a new buffer and pushes it with `gimp_drawable_push_undo` (594–604), inside an undo group `GIMP_UNDO_GROUP_PAINT` (563–567). If the layer grew during the stroke, it stores the whole old buffer instead (606–).
- Undo and redo are the same operation: `gimp_drawable_undo_pop` calls `gimp_drawable_swap_pixels` (`core/gimpdrawableundo.c` 185–), which swaps the stored rectangle with the drawable's current pixels (`core/gimpdrawable.c` 1499–1520).
- Stored granularity is the **bounding rectangle**, not the touched tiles: a long diagonal stroke stores every tile in its bbox. **Unconfirmed:** whether untouched tiles inside that rectangle stay shared with the live layer (by GEGL COW they should) and whether `gimp_gegl_buffer_get_memsize` counts them anyway.
- Default GEGL tile is 128 × 128 (`gegl/gegl-config.c` 220–231) = 64 KiB at RGBA8.

### Depth and memory

- Two settings (`config/gimpcoreconfig.c` 573–594; blurbs `config/gimprc-blurbs.h` 771–778): `undo-levels` default **5**, the minimum number of steps always kept; `undo-size` default **1/8 of physical RAM**, the byte budget per image. (Fallback if RAM is unknown: `1 << 26` bytes = 64 MiB; the source comment says "64GB".)
- `gimp_image_undo_free_space` (`core/gimpimage-undo.c` 516–560): while the stack's total `memsize` exceeds `undo-size` or it has more than 1024 steps (hard-coded, `/* FIXME */`, 527), free the bottom step, but never go below `undo-levels`. Every undo object reports its own `memsize` (`gimpdrawableundo.c` 172–182: the size of its buffer).
- A removed layer counts toward the budget only while it is detached from the image (`core/gimplayerundo.c` 176–189).
- **Compression**: GEGL compresses tiles it writes to its swap file; GIMP's default is `"fast"` (`config/gimpgeglconfig.c` 41, 111–116). Undo buffers live in the GEGL tile cache like any other buffer, so they are swapped and compressed only under memory pressure. **Unconfirmed:** which codec `"fast"` maps to in GEGL.
- GIMP also merges consecutive undos of the same type when nothing is in redo (`gimp_image_undo_can_compress`, `gimpimage-undo.c` 438–460), used e.g. for repeated moves.

---

## 4. MyPaint: the tile dictionary as an immutable snapshot

This is the design closest to Swift value types.

- Tile is 64 × 64 (`libmypaint` `mypaint-config.h` 5, `MYPAINT_TILE_SIZE 64`), stored as `uint16` RGBA, premultiplied, 15-bit fixed point (`mypaint` `tiledsurface.py` 61–76): **32 KiB** per tile.
- `save_snapshot()` (`tiledsurface.py` 461–473) marks every tile read-only and makes a **shallow copy** of the `{(tx, ty): tile}` dictionary. "It's quick." Writing to a read-only tile copies that tile first (`_get_tile_numpy`, 324–350: `if t.readonly and not readonly: t = t.copy()`). This is persistent structural sharing: a snapshot and the live surface share every tile that was not painted since.
- `load_snapshot()` (475–496) swaps the dictionary back and marks the symmetric difference of the two dictionaries dirty for redraw.
- A stroke command `Brushwork` (`command.py` 250–) takes a snapshot before the first dab (`_check_recording_started`, 391–420) and after the last; `undo()` loads the before-snapshot, `redo()` the after-snapshot (353–375). `ClearLayer` does the same (714–732). Layer operations are plain commands with inverses; `RemoveLayer` keeps the removed layer object for undo (1025–1070).
- **One step**: not strictly pen-down to pen-up. libmypaint's `stroke_to` returns "split now" after about `4 + 3·pressure` seconds of painting (if pressure is not being released), or after `0.9 + 5·pressure` seconds of painting plus idling (`libmypaint` `mypaint-brush.c` 1505–1540). The GUI then closes the current `Brushwork` and opens a new one (`stroke_to` docstring, `command.py` 421–450). So long scribbles become several steps.
- Depth: count only, default **40** (`document.py` 59, `DEFAULT_UNDO_STACK_SIZE = 40`; `CommandStack.reduce_undo_history` drops the oldest, `command.py` 124–127). No byte budget, no compression of undo tiles. (The 1-bit zlib-compressed tiles in `strokemap.py` are stroke shapes for "pick brush from canvas", not undo data, `strokemap.py` 33–40.)

---

## 5. Pinta: whole-surface history with a diff

Not tiled; included as the simple baseline.

- `SimpleHistoryItem` (`Pinta.Core/HistoryItems/SimpleHistoryItem.cs` 36–80) keeps the old layer surface, or a `SurfaceDiff` of it. Undo and redo both call `Swap()`.
- `SurfaceDiff.Create` (`Pinta.Core/Classes/SurfaceDiff.cs`) finds the bounding box of changed pixels, builds a bitmask of changed pixels, and stores only those pixels; if that saves less than 10 % (`MINIMUM_SAVINGS_PERCENT = 10`) it gives up and the whole surface is kept.
- No depth or memory limit was found in `DocumentHistory.cs` (only redo truncation on push, 61–68, and `Clear`). **Unconfirmed** whether a limit exists elsewhere.

---

## 6. Summary of depth and budgets

| | Krita | GIMP | MyPaint | Pinta |
|---|---|---|---|---|
| Tile | 64², 16 KiB RGBA8 | 128², 64 KiB RGBA8 | 64², 32 KiB RGBA16 | none |
| Step limit | 200 (count) | ≥ 5 kept, ≤ 1024 | 40 (count) | none found |
| Byte budget | none on stack; tile store hard limit 50 % RAM, then swap | 1/8 RAM per image | none | none found |
| Undo data compressed | only when swapped (LZF) | only when swapped (GEGL `"fast"`) | no | changed pixels only (diff) |
| One stroke step | pen-down to pen-up; optional time-based merging | pen-down to pen-up (paint undo group) | auto-split every ~4–7 s of painting | per tool action |
| Undo cost | pointer swaps of tile refs | rectangle copy (COW tiles) | dictionary swap | diff apply or surface swap |

### Memory arithmetic (_estimate_)

Canvas 2480 × 3508 (Krita's default new-document size, `ui/kis_config.cc`, `defImageWidth`/`defImageHeight`): 39 × 55 = **2145 tiles** of 64². At RGBA8 one full layer is 2145 × 16 KiB ≈ **33.5 MiB**.

- A stroke across ~1000 px with a 30 px brush touches about 30–50 tiles: **0.5–0.8 MiB** of old tiles per step. 200 such steps ≈ 100–160 MiB.
- A bucket fill or clear of a full layer stores all 2145 old tiles: **33.5 MiB** per step. 200 such steps ≈ 6.5 GiB; 40 steps ≈ 1.3 GiB. A count-only limit gives no memory bound for fills; a byte budget (GIMP) or swap (Krita) does.
- Snapshots of untouched tiles are free when shared: only tiles a step actually wrote cost memory, and only while some history entry still references their old version.
- Storing a bounding rectangle (GIMP) instead of touched tiles costs more for diagonal strokes: a 1000 px diagonal has a bbox of ~16 × 16 = 256 tiles versus ~30–50 touched.

---

## Implications for cth_paint

Facts and trade-offs for #12; no decision here.

**Snapshots for pixels, commands for structure, is what every editor checked does.** A brush or fill has no pure inverse, so "command → inverse round-trips" (CLAUDE.md, Tests) can hold for pixel commands only if the command carries the old tiles. Layer add, remove, reorder, rename, opacity, visibility are cheap commands with real inverses; remove must keep the layer value.

**Swift COW gives MyPaint's design almost for free.** Swift's standard containers are copy-on-write: copying an `Array` or `Dictionary` retains its buffer, and the buffer is copied only when a shared one is mutated (`swift` `docs/OptimizationTips.rst` 242–255); composing a large value from stdlib containers is the recommended way to get COW (418–425). So with

- `struct Tile { var pixels: [UInt8] }` (64 × 64 × 4 = 16 KiB, or `[UInt16]` for more precision at 32 KiB),
- `struct Layer { var tiles: [TileCoord: Tile]; ... }`, `struct Canvas { var layers: [Layer]; ... }`,

keeping the old `Layer` (or the whole `Canvas`) value in the history is a snapshot whose untouched tiles are shared with the live value. Writing to a tile copies only that tile's 16 KiB. No class is needed, which fits "a class only where an Apple API requires one". The undo entry can be either:
1. the whole previous `Canvas` value (simplest; undo is assignment; each entry costs the dictionary storage of every layer plus only the tiles that changed), or
2. a `[TileCoord: Tile?]` of the old versions of the tiles a step wrote, per layer (like a Krita revision, without copying the dictionary; applying it and capturing the current tiles gives the redo entry, so undo and redo are one function, like GIMP's swap).

Trade-offs between 1 and 2:
- Option 1 copies each touched layer's dictionary storage once per step (2145 entries for the canvas above; it retains each tile buffer rather than copying pixels). **Unconfirmed:** the time this takes on M1; it should be measured before relying on it. Option 2 never copies the dictionary.
- Option 1 makes "undo = assign old value" trivially correct and makes layer operations snapshots too; option 2 keeps pixel and structure commands separate and makes memory per step exactly the touched tiles.
- Both depend on the history entry being the only other owner of the old tile; holding an extra copy anywhere (a render cache, a `let` captured in a closure) silently keeps old tiles alive.

**COW pitfalls to test early.** Mutating a tile in place through `layer.tiles[coord]!.pixels[i] = v` must not copy the whole dictionary or the whole tile each dab when they are not shared. Swift parameters are passed at +1, so a function that takes a value and returns a modified copy can trigger an unexpected copy (`OptimizationTips.rst` 257–). A test or benchmark that paints 1000 dabs into one tile and checks time (and, on the Mac, allocations) catches this. `isKnownUniquelyReferenced` needs a class, so in a class-free design the uniqueness check is the stdlib's own.

**What counts as one step** has three precedents: pen-down to pen-up (Krita, GIMP), time-based splitting of long strokes (MyPaint, ~4–7 s), and optional merging of quick successive strokes (Krita, off by default). Fill is one step everywhere. A layer operation is one step everywhere.

**Bounding history.** With 16 KiB tiles, strokes are cheap (under 1 MiB each, _estimate_) and full-layer fills are expensive (33.5 MiB each on a 2480 × 3508 canvas). A count limit alone (Krita 200, MyPaint 40) does not bound memory for fills; GIMP pairs a minimum count with a byte budget (1/8 of RAM). In a value-type design the byte cost of an entry is the bytes of tiles it alone references; computing that exactly needs reference counts, which Swift does not expose for arrays, so a budget would likely count "tiles written by this step × tile size" as an upper bound. **Unconfirmed:** whether that bound is good enough in practice.

**Compression and swap** are optional extras in every editor: Krita and GIMP compress only when swapping to disk under memory pressure, MyPaint never. Foundation has no LZ4/LZFSE API on Linux (`Compression` is an Apple framework, not Foundation), so compressing undo tiles in the headless core would need hand-written code or a dependency, which CLAUDE.md requires developer approval for. **Unconfirmed:** whether `NSData.compressed(using:)` is available in swift-corelibs-foundation on Linux.
