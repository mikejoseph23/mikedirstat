# Spike: Treemap Rendering at Scale (Milestone 3)

**Question:** can a squarified, cushion-shaded treemap of a multi-million node tree redraw fast enough, and with which renderer?

**Answer:** yes, by a wide margin, with either renderer. Layout is the larger cost, and culling keeps it bounded by pixels rather than nodes. At 5M nodes and 3000 x 1600, layout plus render takes about **10 ms with Core Graphics and 8 ms with Metal**, against a 150 ms budget. At 10M nodes and 5000 x 2800 the worst cell is 32 ms.

## Recommendation

- **Renderer: Core Graphics (Renderer A, CPU cushions in parallel bands, presented as a `CGImage`).** Metal is faster (3.6 ms against 6.2 ms at 10M, 3000 x 1600), but both are at least 10x under budget, so speed does not decide it. The CPU path is simpler: no drawable or `CAMetalLayer` lifecycle, no shader compile, it runs in CI without a GPU, and PNG export and pixel tests come for free. Keep the Metal renderer in the tree as the fallback if the 6K/8K displays or live re-render during resize ever need it. The two renderers' pixels match to 0.08% (tile edges only, see below), so switching later is cheap.
- **Culling threshold: 1 px² minimum tile area.** It draws 0.2M to 1.2M tiles, the cushion texture looks right, and every cost stays under 20 ms. 0.25 px² doubles layout cost for detail that is hard to see. 4 px² is the fallback if a slower machine needs it.
- **Layout runs in parallel over subtrees.** It is 5x to 8x faster than serial on large trees and gives identical output. Serial layout also fits the budget (69 ms at 10M, 3000 x 1600), so this is a margin, not a requirement.
- **Live resize:** let the layer scale the stale image (`contentsGravity = .resize`, done by the compositor on the GPU, no CPU cost), then re-render on settle. Settle latency is 9 ms at 5M and 13 ms at 10M. Scaling the stale image on the CPU with Core Graphics costs 16 ms per frame, which is more than a full re-render, so never do that.
- **Budgets:** every treemap and memory budget in the Architecture Overview holds (table below). The store measured 52 bytes per node including `sizeOrder`, half of the 104-byte budget.

## Machine and conditions

- Apple M3 Ultra, 32 cores (24 performance + 8 efficiency), 512 GB RAM, integrated GPU (Metal 4).
- Two 5120 x 2880 displays at "looks like" 2560 x 1440, so backing scale 2: a 1500 x 800 pt pane is 3000 x 1600 px.
- macOS 26.6.2, Swift 6.4 toolchain, `swift build -c release`.
- Timings taken 2026-11-17. Milestone 2 ran scans of 20+ cores from about 17:54 onward. Runs that overlapped them were thrown away. The final tables come from runs at 18:00 (10M) and 18:02 (1M, 5M), each with no Milestone 2 process above 30% CPU for the whole run (checked once a second by `.build/spike-out/retry10m.sh`). The synth table was taken while Milestone 2 was running; its `sizeOrder` numbers agree with the uncontended bench runs.
- Each cell is 20 timed runs after 2 warm-up runs, given as **median / worst**, in ms, unless noted.
- These numbers come from a high-end machine. A base M1/M2 with 8 cores would be roughly 3x to 4x slower on the parallel parts. That is still well inside budget.

Reproduce:

```bash
swift build -c release
.build/release/mds synth                      # shape, bytes per node, sizeOrder build
.build/release/mds bench                      # all tables below (1M, 5M, 10M)
.build/release/mds render --nodes 5M --size 3000x1600 --out-dir <dir>
```

## Synthetic trees (`mds synth`, seed 42)

| Nodes | Generate ms | Dirs | Files | Max depth | Max children | 100k+ folders | Extensions | Total GB |
|---|---|---|---|---|---|---|---|---|
| 1M | 154 | 105,260 | 894,740 | 26 | 150,000 | 150k, 100k | 200 | 2,692 |
| 5M | 868 | 579,609 | 4,420,391 | 33 | 400,000 | 400k, 250k, 150k, 100k | 200 | 10,050 |
| 10M | 1,779 | 1,175,500 | 8,824,500 | 37 | 1,000,000 | 1M, 300k, 200k, 120k | 200 | 21,168 |

Shape:

- File sizes are log-normal per extension (a median per type, for example video 100 MB+, source files a few KB), with a rare Pareto-like tail. They are rounded up to 4 KB blocks, and 2% are zero bytes.
- Extension popularity is Zipf-distributed over 200 extensions, with big-media types damped.
- Folders are bushy at the top, have about 2 subfolders on average below that, and 1% of them start deep "project" chains of 10 to 35 levels.
- Folders with 100k+ children are planted at fixed points (one of them has 1M children at 10M).
- Directories are listed in a random seeded order, as from a parallel scanner, and each listing is appended as one contiguous block.
- Depth peaks at about 10 to 20, deeper than a typical home folder. Totals run heavy (2.7 TB per million nodes). Neither affects the conclusions.

## Store: bytes per node (P1-01)

| Nodes | Columns | Name arena | Store | `sizeOrder` | **Total** | Total MB |
|---|---|---|---|---|---|---|
| 1M | 36.00 | 12.12 | 48.12 | 4.00 | **52.12** | 52 |
| 5M | 36.00 | 12.04 | 48.04 | 4.00 | **52.04** | 260 |
| 10M | 36.00 | 12.01 | 48.01 | 4.00 | **52.01** | 520 |

The columns, per node, total 36 bytes:

- `parent` 4
- `firstChild` 4
- `childCount` 4
- `size` 8
- `nameOffset` 4
- `nameLength` 1
- `ext` 2
- `flags` 1
- `mtime` 4 (UInt32 seconds)
- `itemCount` 4

Names are about 12 bytes each in a shared UTF-8 arena. These are counts times element size. Array capacity is not used because the allocator returned recycled blocks larger than requested, which inflated one column by 40% in a multi-tree process.

Store design as built:

- IDs are assigned on append and never change.
- Each directory's children are one contiguous block, in arrival order, unsorted.
- Child ID is always greater than parent ID, so totals roll up in one reverse pass (`rollUp()`).

Notes for Milestone 5:

- A real scanner cannot reserve exact capacity. Geometric array growth can briefly hold about 2x during a reallocation, and leaves up to about 1.5x slack afterwards unless the arrays are trimmed at finalize. At 52 bytes per node that still fits under 104.
- Headroom remains for a hard-link side table (only for files with more than one link), a logical size column if needed, and error or dataless flags.
- `firstChild`/`childCount` waste 8 bytes on every file. A directory-only side table would save about 7 bytes per node if memory ever gets tight.

## `sizeOrder` permutation (P2-01)

One `UInt32` per node, so exactly **4.00 bytes per node** (confirmed above). `order[firstChild[d] + k]` is the k-th largest child of `d`, reusing the child block's index range, so no offsets are needed. Ties are broken by ascending ID, so the order is deterministic.

Build: small groups are sorted in parallel in dynamic chunks. Groups larger than 65,536 children use a 16-way parallel sort plus a parallel pairwise merge, because the 1M-child folder would otherwise serialize the build.

| Nodes | Parallel (bench, uncontended) | Parallel (synth run) | Serial (synth run) |
|---|---|---|---|
| 1M | 4.31 / 4.83 | 5.01 / 5.26 | 21.14 / 21.25 |
| 5M | 13.53 / 14.59 | 13.85 / 17.82 | 105.96 / 108.21 |
| 10M | 25.58 / 26.99 | 27.35 / 30.25 | 229.64 / 231.09 |

## Layout and render matrix (threshold 1 px²)

"CG total" is band binning (serial), parallel cushion rasterization, and wrapping the buffer in a `CGImage` without copying. "Metal" is tile and palette upload plus encode, commit and `waitUntilCompleted` (wall clock). "Metal GPU" is the command buffer's GPU time.

| Nodes | Size | Tiles | Layout | CG total | CG raster only | Metal (upload + submit/wait) | Metal GPU | **Layout + CG** | **Layout + Metal** |
|---|---|---|---|---|---|---|---|---|---|
| 1M | 1500x800 | 116,392 | 1.60 / 3.40 | 1.25 / 1.38 | 0.51 / 0.59 | 1.44 / 1.51 | 0.21 / 0.22 | 2.89 / 4.65 | 2.93 / 4.91 |
| 1M | 3000x1600 | 227,235 | 2.38 / 2.49 | 3.03 / 3.09 | 1.61 / 1.64 | 1.91 / 2.20 | 0.40 / 0.41 | 5.41 / 5.53 | 4.31 / 4.59 |
| 1M | 5000x2800 | 336,875 | 3.09 / 3.21 | 6.50 / 6.72 | 4.33 / 4.37 | 2.46 / 2.65 | 0.62 / 0.63 | 9.59 / 9.91 | 5.53 / 5.80 |
| 5M | 1500x800 | 192,647 | 2.96 / 3.35 | 2.12 / 2.34 | 0.61 / 0.76 | 1.79 / 2.45 | 0.30 / 0.30 | 5.10 / 5.64 | 4.81 / 5.31 |
| 5M | 3000x1600 | 461,602 | 5.52 / 5.93 | 4.75 / 5.07 | 1.71 / 1.86 | 2.88 / 2.97 | 0.73 / 0.73 | **10.30 / 10.97** | **8.38 / 8.88** |
| 5M | 5000x2800 | 803,155 | 7.95 / 8.33 | 9.77 / 10.08 | 4.55 / 4.91 | 4.33 / 4.50 | 1.21 / 1.22 | 17.78 / 18.14 | 12.28 / 12.68 |
| 10M | 1500x800 | 243,369 | 4.42 / 5.68 | 2.47 / 2.53 | 0.58 / 0.61 | 2.02 / 2.28 | 0.38 / 0.39 | 6.86 / 8.16 | 6.46 / 7.65 |
| 10M | 3000x1600 | 653,709 | 9.96 / 12.35 | 6.18 / 6.46 | 1.81 / 2.09 | 3.65 / 3.89 | 0.93 / 0.94 | 16.17 / 18.70 | 13.60 / 16.09 |
| 10M | 5000x2800 | 1,228,957 | 15.77 / 19.42 | 12.74 / 13.17 | 4.72 / 5.36 | 5.87 / 6.67 | 1.83 / 1.97 | 28.52 / 32.27 | 21.79 / 25.36 |

Observations:

- Most of the CG time is the serial band binning and the 40-byte tile reads, not the cushion math (raster only is 1.6 to 4.7 ms). Binning can be parallelized if it ever matters.
- Metal GPU time is under 2 ms everywhere. Its wall time is mostly the tile buffer copy and the submit/wait round trip. Writing tiles straight into a shared `MTLBuffer` would remove the copy.
- Tile memory is 40 bytes per tile: 26 MB at 10M, 3000 x 1600, and 49 MB at 5000 x 2800. It is transient, or kept for hit testing.

### Layout: serial against parallel (3000x1600 shown; median of 5)

| Nodes | Serial | Parallel | Speedup | Identical tiles |
|---|---|---|---|---|
| 1M | 5.52 | 2.31 | 2.4x | yes |
| 5M | 32.60 | 5.49 | 5.9x | yes |
| 10M | 69.22 | 10.38 | 6.7x | yes |

At 5000 x 2800: 1M 7.59 against 2.84, 5M 45.39 against 7.77, 10M 92.52 against 17.13. Parallel mode lays out the top of the tree serially until a folder's rectangle is at most 1/512 of the view. It then lays out those subtrees concurrently and appends their tiles in a fixed order. A unit test checks that the result matches the serial layout.

## Sub-pixel culling: tiles actually drawn (3000x1600, median of 5)

A folder smaller than the threshold is drawn as one tile, in the color of its largest descendant. Because children are walked in size-descending order, once the next child would fall below the threshold, all remaining children become one "remainder" tile. Work is bounded by pixels: 4.8M pixels never need more than a few hundred thousand to a million tiles, whatever the node count.

| Nodes | Min area px² | Tiles drawn | Files | Culled folders | Remainders | Nodes folded away | Layout | CG | Metal |
|---|---|---|---|---|---|---|---|---|---|
| 1M | none | 876,725 | 876,725 | 0 | 0 | 0 | 5.33 | 7.71 | 4.22 |
| 1M | 0.25 | 371,706 | 333,311 | 113 | 38,282 | 607,104 | 3.48 | 4.38 | 2.65 |
| 1M | **1** | 227,235 | 193,140 | 223 | 33,872 | 726,231 | 2.44 | 3.03 | 1.93 |
| 1M | 4 | 116,392 | 90,752 | 293 | 25,347 | 764,249 | 1.53 | 2.42 | 1.48 |
| 1M | 9 | 68,539 | 48,510 | 252 | 19,777 | 736,864 | 1.05 | 2.15 | 1.17 |
| 5M | none | 4,331,946 | 4,331,946 | 0 | 0 | 0 | 18.16 | 27.11 | 16.41 |
| 5M | 0.25 | 933,866 | 746,050 | 1,175 | 186,641 | 3,820,153 | 9.73 | 8.91 | 4.85 |
| 5M | **1** | 461,602 | 319,228 | 1,559 | 140,815 | 3,908,868 | 5.76 | 4.99 | 3.12 |
| 5M | 4 | 192,647 | 101,853 | 1,133 | 89,661 | 3,422,159 | 2.92 | 3.21 | 1.83 |
| 5M | 9 | 108,331 | 43,378 | 785 | 64,168 | 2,936,447 | 1.91 | 2.70 | 1.46 |
| 10M | none | 8,648,194 | 8,648,194 | 0 | 0 | 0 | 37.20 | 47.19 | 32.45 |
| 10M | 0.25 | 1,444,207 | 1,106,921 | 2,980 | 334,306 | 7,724,555 | 17.22 | 12.45 | 6.57 |
| 10M | **1** | 653,709 | 420,911 | 2,736 | 230,062 | 7,336,034 | 10.05 | 6.20 | 3.60 |
| 10M | 4 | 243,369 | 105,949 | 1,778 | 135,642 | 5,884,819 | 4.79 | 3.82 | 2.10 |
| 10M | 9 | 131,807 | 38,820 | 1,100 | 91,887 | 4,787,150 | 2.80 | 2.98 | 1.61 |

"Nodes folded away" counts the direct children folded into culled folders and remainders (descendants of culled folders are not walked at all). Even with no culling, 10M fits the budget on this machine (37 + 47 ms), but its cost scales with node count, while culling's does not.

## Cushion shading

Cushion shading follows van Wijk and van de Wetering, with WinDirStat's parameters:

- Ridge height 0.38, scale factor 0.91 per level.
- Ambient light 0.13, brightness 0.88 against a palette brightness of 0.6.
- Light from (-1, -1, 10), normalized.

Every node below the layout root adds its own parabolic ridge. Each tile carries the accumulated coefficients (s2x, s1x, s2y, s1y). The linear terms are converted to **tile-local coordinates** during layout, in Double. That keeps Float precision on sub-pixel tiles far from the origin, where the global coefficients reach about 10^5 and the gradient would cancel badly in Float.

The palette ranks extensions by total bytes and cycles WinDirStat's 13-color palette, normalized to equal brightness. The same per-pixel formula runs in Swift (`cushionIntensity`) and in the Metal fragment shader.

## Renderers

- **A, Core Graphics.** Tiles are binned into 16-row bands (two-pass CSR). Bands are rasterized concurrently with `DispatchQueue.concurrentPerform` into one RGBA8 buffer, which is handed to a `CGImage` through a `CGDataProvider` that frees it (no copy). A pixel belongs to a tile when its center is inside the tile, half-open on the right and bottom, the same rule the GPU rasterizer uses.
- **B, Metal.** One instanced triangle-strip quad per tile. The vertex shader reads the 40-byte `Tile` struct (packed floats, which match Swift's `TreemapRect` layout), and the fragment shader evaluates the cushion at the pixel center. The target is a `.shared` RGBA8 texture.
- **Shader build: compiled from source at runtime** with `makeLibrary(source:)`, from a string in `MetalRenderer.swift`. It took 70 to 80 ms on the first compile after a while (Metal compiler service warm-up) and 1 to 3 ms when warm (system shader cache). There is no `Package.swift` change and no resource bundle. In the app, compile it once in the background at launch.
- **Pixel parity:** at 5M, 3000 x 1600, 3,946 of 4,800,000 pixels differ (0.082%). All of them are on tile edges that fall exactly on pixel centers, where Float rounding differs between the vertex transform and the CPU's ceil, so a pixel goes to the neighboring tile (maximum channel difference 255, mean 33). Not visible.

## Zoom: layout and render rooted at a subfolder (3000x1600)

| Nodes | Zoom root | Items under root | Tiles | Layout | CG | Metal |
|---|---|---|---|---|---|---|
| 1M | largest top-level folder | 485,414 | 184,885 | 2.01 / 2.10 | 2.70 / 2.75 | 1.69 / 1.94 |
| 1M | depth-5 folder | 58,299 | 29,363 | 0.46 / 0.50 | 2.14 / 3.70 | 1.00 / 1.08 |
| 1M | folder with 150k children | 150,000 | 139,435 | 1.52 / 1.66 | 2.61 / 2.76 | 1.45 / 2.20 |
| 5M | largest top-level folder | 552,166 | 338,601 | 3.94 / 4.41 | 3.50 / 3.55 | 2.36 / 2.52 |
| 5M | depth-5 folder | 461,512 | 127,424 | 1.29 / 1.38 | 2.51 / 2.73 | 1.55 / 1.68 |
| 5M | folder with 400k children | 400,000 | 324,401 | 3.34 / 3.51 | 3.35 / 3.45 | 2.21 / 2.72 |
| 10M | largest top-level folder | 2,230,104 | 624,229 | 9.66 / 10.20 | 5.10 / 5.14 | 3.51 / 3.66 |
| 10M | depth-5 folder | 724,303 | 157,004 | 1.53 / 1.69 | 2.70 / 2.85 | 1.67 / 9.48 |
| 10M | folder with 1M children | 1,000,000 | 610,785 | 10.33 / 12.91 | 5.34 / 5.60 | 3.43 / 3.57 |

A zoom render is cheaper than the full view, so the 150 ms crossfade in P1-19 has plenty of room.

## Exact rectangle lookup along the path (P1-18, P2-12; 3000x1600)

`SquarifiedLayout.exactRect` re-runs the squarify step at each level of the path, with no culling, and stops at the target. Its cost is the sum of the target's rank among its siblings at each level.

| Nodes | Target | Median / worst | Notes |
|---|---|---|---|
| 1M | smallest file in the 150k folder (rank 146,920) | 0.48 / 0.51 | rectangle 1.5e-2 px² |
| 1M | 1,000 random files | 0.00 / 0.51 | 0 of 2,000 drawn tiles mismatched |
| 5M | smallest file in the 400k folder (rank 392,020) | 1.15 / 1.20 | rectangle 2.0e-3 px² |
| 5M | 1,000 random files | 0.00 / 1.15 | 0 of 2,000 mismatched |
| 10M | smallest file in the 1M folder (rank 980,006) | 3.10 / 3.93 | rectangle 9.3e-4 px² |
| 10M | same, zoomed to that folder | 3.03 / 3.43 | |
| 10M | 1,000 random files | 0.00 / 3.53 | 0 of 2,000 mismatched |

Lookups were cross-checked against the drawn tiles and matched within 1e-3 px. The worst case (a 1M-child folder) is 4 ms, which is fine even on the main actor. P2-12's plan (off the main thread, reuse per-directory results) is safe but not needed for speed.

## Hit testing (100,000 random points, 3000x1600)

Hit testing uses a uniform grid of 32 px cells listing the overlapping tiles. Tiles never overlap, so the first containing tile wins. A click on a culled area returns the culled folder, or the remainder's parent folder (P1-18). Points that land in a one-ulp Float gap between adjacent tiles are retried with 0.01 px slack. Before that fix, 2 in 100,000 points missed.

| Nodes | Tiles | Index build | Index MB | Query + parent path (microseconds) | Misses |
|---|---|---|---|---|---|
| 1M | 227,235 | 2.16 / 2.28 | 1.1 | 0.17 / 12.5 | 0 |
| 5M | 461,602 | 4.17 / 4.51 | 2.1 | 0.33 / 10.2 | 0 |
| 10M | 653,709 | 5.89 / 6.03 | 3.0 | 0.33 / 12.6 | 0 |

The worst query, about 12 microseconds, is scheduler noise. Hit testing is about 3,000x under the 1 ms budget.

## Extension highlight overlay (3000x1600, most-drawn extension)

The overlay filters the tiles by extension and fills them into a transparent RGBA overlay bitmap that sits over the cached treemap, so cushions are never re-rasterized.

| Nodes | Extension | Tiles matched | Filter | Overlay raster | Total |
|---|---|---|---|---|---|
| 1M | .jpg | 125,094 | 0.30 / 0.34 | 1.57 / 1.69 | 1.88 / 2.03 |
| 5M | .jpg | 204,503 | 0.59 / 0.70 | 1.88 / 2.49 | 2.46 / 3.17 |
| 10M | .jpg | 294,480 | 0.87 / 0.95 | 2.25 / 2.44 | 3.13 / 3.39 |

Under the 16 ms budget with a 5x margin. Two gaps to resolve in Milestone 10:

- Matching files folded into a remainder or a culled folder are not highlighted, because those tiles carry only a representative extension.
- Sub-pixel matching tiles can cover zero pixels.

Options: give folded tiles a per-extension share, or draw a minimum-size mark.

## Live resize (3000x1600 dragged to about 2400x1300)

| Nodes | Stale-image scale per frame (CG on CPU) | Settle: layout + CG | Settle: layout + Metal |
|---|---|---|---|
| 1M | 16.02 / 19.06 | 4.52 / 5.37 | 4.26 / 4.41 |
| 5M | 16.89 / 19.10 | 8.77 / 10.39 | 7.53 / 7.95 |
| 10M | 15.73 / 18.01 | 12.99 / 14.67 | 10.84 / 15.66 |

Settle is cheaper than scaling the old image on the CPU. In the app:

- During the drag, keep the stale `CGImage` as the layer contents with `contentsGravity = .resize`, which the compositor scales for free.
- Re-render after the drag settles, debounced at about 100 ms. Throttled live re-render (about 30 Hz) is also affordable up to 5M.

## Budget verdicts (Architecture Overview, 5M nodes)

| Area | Budget | Measured | Verdict |
|---|---|---|---|
| Memory | 104 B/node or less | 52.0 B/node, store plus `sizeOrder`, count-based | Holds (2x headroom for growth slack, hard-link table, flags) |
| Finalize including first treemap render | 1 s or less | about 30 ms: `sizeOrder` 13.5 + palette/extension totals 5.9 + layout 5.4 + first render 5.1 (hard-link settle not included; that is Milestone 2 and 5 territory) | Holds |
| Full layout + render, about 3000 x 1600 | 150 ms or less | 10.3 ms CG, 8.4 ms Metal (worst 11.0); 10M: 16.2 / 13.6 | Holds |
| Selection or highlight change | 16 ms or less | Highlight overlay 2.5 ms (10M: 3.1) | Holds |
| Hit test | 1 ms or less | 0.3 microseconds | Holds |
| Expand folder with 100k children | 200 ms or less | Not in scope here (outline view, Milestone 8). `sizeOrder` already gives that folder's sorted children for free. | n/a |

## Code

- `Sources/DirStatCore/Model/FileTree.swift`: compact store.
- `Sources/DirStatCore/Model/SizeOrder.swift`: the permutation.
- `Sources/DirStatCore/Model/SyntheticTree.swift`: seeded generator.
- `Sources/DirStatCore/Model/Parallel.swift`: `parallelFor`.
- `Sources/DirStatCore/Treemap/SquarifiedLayout.swift`: layout, culling, `exactRect`.
- `Sources/DirStatCore/Treemap/Cushion.swift`: parameters, palette, shading.
- `Sources/DirStatCore/Treemap/CPURenderer.swift`: Renderer A.
- `Sources/DirStatCore/Treemap/MetalRenderer.swift`: Renderer B, with the shader source.
- `Sources/DirStatCore/Treemap/HitTest.swift`: hit index and highlight overlay.
- `Sources/mds/Synth.swift`, `Bench.swift`, `Render.swift`, `TreemapSupport.swift`: the CLI.
- `Tests/DirStatCoreTests/TreemapSpikeTests.swift` (9 tests) covers:
  - store invariants and roll-up
  - `sizeOrder` correctness, including the parallel big-group sort
  - full coverage of the view with and without culling
  - parallel layout matching serial
  - `exactRect` matching drawn tiles
  - hit-test round trip
  - zoomed layout staying inside the zoom root

Trees are regenerated in process from the seed. There is no on-disk tree format; deterministic generation made one unnecessary.
