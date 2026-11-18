# MikeDirStat Architecture Decisions (Milestone 4)

Locked 2026-11-17 from the Milestone 2 and 3 spikes, re-verified uncontended on the same Mac (M3 Ultra, 24 P-cores + 8 E-cores, macOS 26.6.2, release build). Evidence: `spike-apfs-sizes-findings.md`, `spike-treemap-rendering-findings.md`. Pending user sign-off (last section).

## Verification of the spike claims

Every claim reproduced. The M4 reruns ran with nothing else heavy on the machine.

| Claim | Spike | M4 rerun | Verdict |
|---|---|---|---|
| Fixture accuracy, 13 cases (`mds scan compare`) | A = du on every case; deep path A 100, du 0; nested mount skipped | identical, number for number | confirmed |
| Ground truth (`make-fixtures.sh --expected`) | per-case statfs, du, stat | identical after a fresh rebuild | confirmed |
| `/Applications`, A flags, 8 threads | 1.54 s | 1.56 s (tasks 1.55 s) | confirmed |
| `/Applications`, `du -sk` | 4.4 to 7.9 s (contended) | 6.89 s | A is 4.4x faster |
| Throughput peak, then collapse | peak 6 to 8, 32 workers 4.7 s | peak 8 (1.56 s), 12: 1.87, 16: 2.91, 32: 4.76 | confirmed |
| Threads vs cooperative pool | within noise | within 1% at every count | confirmed |
| Cost of private size and clone ID | about 40% (home) | 75% on `/Applications` at 6 workers (2.93 s vs 1.67 s), 3x at 32 | confirmed, worse than claimed |
| FileManager (B) vs A at 8 | 3.5 s vs 1.5 s | 3.43 s vs 1.56 s | confirmed |
| Home folder, A flags, 8 threads vs du | 23.1 s vs 110.5 s | 24.7 s vs 108.0 s; totals differ by 2 MiB in 2.19 TiB | confirmed (4.4x) |
| Mount status needed, device ID alone double-counts | `/System/Volumes/Data` same `st_dev` as `/` | same (16777234 both) | confirmed |
| errno split | EPERM privacy/SIP, EACCES POSIX | same (FDA shell; no-FDA run not repeated) | confirmed |
| Dataless never downloaded | thread policy overrides process ON; read fails `EDEADLK` in 0.1 ms | same (process policy 2, thread OFF, 11 dataless files, still dataless after) | confirmed |
| exFAT fallback | alloc returned; rounded logical = alloc | same (6 of 6) | confirmed |
| Store bytes per node | 52.0 counted | 52.0 counted; **64 B/node peak footprint** (322 MB for the 5M synth process) | confirmed |
| Layout + CG render, 5M, 3000x1600 | 10.30 / 10.97 ms | 10.13 / 10.33 ms | confirmed |
| Finalize steps, 5M | about 30 ms | 28.9 ms | confirmed |
| Highlight, hit test, exact rect, resize settle | 2.5 ms, 0.3 µs, 3.1 ms worst (10M), 9 ms | 2.4 ms, 0.25 µs, 3.2 ms, 8.3 ms | confirmed |

## Scanner

- **API: `getattrlistbulk` (spike scanner A).** Matches `du` on every fixture case, survives paths beyond `PATH_MAX`, gives mount, firmlink and dataless flags, and is 2.2x faster than FileManager at the same worker count.
- **Opens:** descriptor-relative `openat` with `O_DIRECTORY | O_NOFOLLOW`, component by component. Deep paths work and nothing is ever followed.
- **Options:** `FSOPT_ATTR_CMN_EXTENDED` only. Never `FSOPT_PACK_INVAL_ATTRS` (fakes zeros on exFAT) or `FSOPT_RETURN_REALDEV` (breaks the firmlink case). Parse every entry by its returned-attributes mask.
- **Attributes:** name, returned attrs, error, dev ID, object type, mod time, flags, file ID, dir mount status, file link count, total (logical) size, allocated size, `ATTR_CMNEXT_EXT_FLAGS`. Not private size, not clone ID (75% slower, no v1 use).

## Sizes

- **Size = `ATTR_FILE_ALLOCSIZE`** (data plus resource fork). This is exactly `du -sk`. Logical size (`ATTR_FILE_TOTALSIZE`) is kept for the tooltip. Extended attribute bytes are an accepted undercount (no bulk API reports them).
- **Clone policy (a): plain allocated size per file, clones over-counted like `du`.** Private size is meaningless with Time Machine local snapshots (2070 of 2183 GiB of the home folder is "not private"), partially modified clones have no link to their family, and the attributes cost 40% to 75% of scan time. Clones get a node flag from `EF_MAY_SHARE_BLOCKS` (0x1) or `EF_SHARES_ALL_BLOCKS` (0x40), and the Trash note says "may free less space than shown". "Count pure clone families once" goes to the backlog (it would have lowered this home folder by 2.5%).
- **Non-APFS fallback:** use allocated size whenever the mask has it; otherwise logical size rounded up to `statfs.f_bsize` and set "sizes approximate" on the result. exFAT returned allocated size for every file, so the fallback is a safety net, never the default.
- **File IDs are not identities off APFS:** exFAT re-synthesizes IDs for empty files on every listing. Use the file ID only as the hard link key, and only when link count is above 1.

## Hard links

- **Key:** (`ATTR_CMN_DEVID`, `ATTR_CMN_FILEID`) for regular files with link count above 1. Directories never count as hard links.
- **Owner rule: among the visible links of a group (seen in this scan and not tombstoned), the owner is the link whose full path is smallest by plain UTF-8 byte comparison.** It needs no saved state, does not depend on scan order or worker count, and is re-run as is after every trash and undo.
- Non-owners show the same size greyed ("hard link, counted at …") and add zero to ancestors and extension stats. The group table keeps `linkCount` and flags groups with fewer links seen than `linkCount` (424 of 17,669 groups in the home folder) for the P2-10 message.

## Volume boundaries

- **Another volume = `DIR_MNTSTATUS_MNTPOINT` set (primary), or `fstat` on the opened directory gives an `st_dev` different from the root's (fallback).** Device ID alone double-counts the startup disk, because `/System/Volumes/Data` reports the same logical device as `/`.
- Never entered; the node is "Other volume, not scanned", zero size, not expandable.
- **Root `/`:** scan normally. The sealed system volume is counted once, the Data volume once through the firmlinks (which need no special case), and `/System/Volumes/*` is skipped as mount points. The few Data-only folders no firmlink reaches are not scanned in v1 (backlog); the "Scanned X of Y used" tooltip covers the gap (P1-40).

## Cloud-only (dataless) items and the I/O policy

- **Each scanner thread sets `setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)` once at thread start.** It overrides a process-scope ON (which this shell had) and never leaks to other code.
- Detection: `SF_DATALESS` (0x40000000) in `ATTR_CMN_FLAGS`. A dataless file shows its allocated size (zero) with a cloud badge and its logical size in the tooltip. A dataless folder is never listed: flagged cloud-only, zero size, not expandable.
- `EDEADLK` from `open`, `getattrlistbulk` or `read` means "cloud-only, not downloaded", never an error.

## Inaccessible folders (errno at `open` of the folder)

- **`EPERM` = privacy protection** (no Full Disk Access), or SIP when the probe says access is granted. **`EACCES` = POSIX permissions.** Counted separately; the cause is stored per node.
- `EINTR` (seen under 32-worker load on other apps' containers) is retried up to 3 times before classifying.
- `ENOENT`, `ENOTDIR` and `ELOOP` (an entry swapped for a symlink under `O_NOFOLLOW`) mean the entry vanished: dropped and counted as "changed during scan", never inaccessible.

## Concurrency

- **Dedicated `Thread`s, not the cooperative pool.** Speed is identical either way (the work is kernel time), but only dedicated threads keep the thread-scoped I/O policy contained and can be abandoned when stuck in a consent prompt or a dead mount.
- **Worker count: min(8, performance core count), at least 2.** Throughput peaks at 6 to 8 and collapses beyond (32 workers: 3x slower, hundreds of seconds of kernel CPU). Never all cores.
- One directory per unit of work, a bounded handoff queue of completed directory batches, Swift concurrency only for orchestration.

## `FileTree` layout

- **Struct of arrays, integer node IDs assigned at append and never changed; each directory's children appended as one contiguous block when its listing completes; no renumber pass.** Selection, expansion and outline wrappers survive from scanning into loaded.
- **Columns per node:** parent 4, first child 4, child count 4, allocated size 8, logical size 8, name offset 4, name length 1, extension ID 2, flags 2, mtime 4 (UInt32 seconds), item count 4: 45 bytes, plus names in a shared UTF-8 arena (about 12 bytes). Directory state and the pending-descendant counter live in a directory-only side table; hard link groups in their own table.
- **`sizeOrder`:** one UInt32 per node reusing each child block's index range, size descending with ties by ascending ID, built in parallel at finalize (13 ms at 5M).
- **Tombstones:** a flag on the detached subtree's root; nodes stay in the store until the next scan, totals are subtracted from ancestors and extension stats, and every consumer skips them.
- **Growth without copies:** each column lives in a large virtual reservation (`mmap`, committed on first touch), so appending never reallocates, never doubles, and indexing stays flat.
- **Measured bytes per node:** spike store 52.0 counted (48 store + 4 `sizeOrder`, without logical size and with 1-byte flags), 64 peak footprint for the whole 5M process. Production estimate: about 62 counted, about 75 peak footprint.

## Treemap

- **Renderer: Core Graphics.** CPU cushion rasterizer over parallel 16-row bands into one RGBA8 buffer, wrapped as a `CGImage` without copying, shown as a layer's contents. Metal is faster (8.4 vs 10.1 ms at 5M) but both are 15x under budget, and CG needs no drawable lifecycle or shader compile, runs in CI, and gives PNG and pixel tests for free. The Metal spike stays in the repo unwired, as the fallback.
- **Culling threshold: 1 px² minimum tile area, in backing pixels.** A folder below it is one tile in its largest descendant's color; trailing children below it form one remainder tile. Tiles drawn stay bounded by pixels (462k at 5M, 654k at 10M). 4 px² is the documented fallback for slow machines.
- **Layout:** squarified, child order from `sizeOrder`, parallel over subtrees below 1/512 of the view (5x to 8x faster, identical output).
- **Live resize:** the layer scales the stale image (`contentsGravity = .resize`), re-render on settle, debounced about 100 ms. Never scale on the CPU (16 ms per frame, more than a re-render).
- **Extension highlight (decided for Milestone 10):** drawn tiles of the extension are lit by the overlay, inside 16 ms. Folded tiles (remainders, culled folders) that contain the extension get a lighter "contains" tint, computed off the main thread after the highlight changes: one parallel pass over the extension column, walking each match up to the tile that absorbed it. Matching tiles too small to cover a pixel center still light at least one pixel.

## Performance budgets (5M nodes)

Measured on the M3 Ultra, M4 rerun. Locked budgets leave about 5x headroom for a base M-series Mac (3x to 4x slower on parallel work).

| Area | Planned | Measured | Locked budget | Verified in |
|---|---|---|---|---|
| Scan throughput, warm cache | at least `du -sk` | 4.4x `du -sk` (home 24.7 vs 108.0 s; `/Applications` 1.56 vs 6.89 s) | at least 2x `du -sk` at the default worker count | M6, M17 |
| Memory | 104 B/node | 52.0 counted, 64 peak footprint (spike store) | 104 B/node peak during a scan, 80 B/node after finalize | M6, M15 |
| Main actor merge while scanning | about 8 ms per tick | not measured (no production scanner yet) | 8 ms per tick, unchanged | M6, M15 |
| Stop | 200 ms | not measured | 200 ms, unchanged | M6 |
| Finalize incl. first render | 1 s | 28.9 ms (excludes hard link settle and real `ExtensionStats`) | **250 ms** | M6, M12 |
| Full layout + render, 3000x1600 | 150 ms | 10.1 ms (10M: 15.8) | **50 ms** | M12 |
| Zoom layout + render, resize settle | n/a | 7.6 ms, 8.3 ms | 50 ms | M12 |
| Selection or highlight overlay | 16 ms | 2.4 ms | 16 ms, unchanged | M12 |
| Exact rectangle lookup | n/a | 1.2 ms (10M, 1M-child folder: 3.2) | 16 ms (may stay on the main actor) | M12 |
| Hit test | 1 ms | 0.25 µs | 1 ms, unchanged | M12 |
| Expand a folder with 100k children | 200 ms | not measured (outline view) | 200 ms, unchanged | M9 |

**No budget is missed.** Three are still unmeasured because their code does not exist yet (merge tick, Stop, 100k expand); they keep their planned values. Risks and mitigations already in the decisions above: memory growth (virtual reservations, no copy spike), slower Macs (worker cap by core count, 4 px² culling fallback, Metal fallback).

## Open verification items

| Item | Why open | Owner |
|---|---|---|
| Wi-Fi off, scan the home folder; no "downloading" in Finder, no `bird`/`fileproviderd` network activity | needs a person and the network off | Milestone 9 hands-on |
| Make a cloud-only iCloud folder ("Remove Download"), scan: shown as cloud-only, not expandable, still dataless afterwards | no dataless folder exists on this Mac | Milestone 9 hands-on |
| Mount an SMB share as yourself and scan it: completes, "sizes approximate" only if allocated size is missing | the only share belongs to another user (`EACCES`) | Milestone 9 hands-on |
| Repeat the worker-count curve on a base M-series Mac (4 to 6 P-cores) | only this M3 Ultra was available | Milestone 6 if a machine is at hand, else Milestone 17 |
| Production bytes per node and peak footprint on a real home scan | production store not built | Milestone 6 |

## For sign-off

1. **Is the cushion look right?** Fact: both screenshots are the same 5M synthetic tree at 3000x1600 with WinDirStat's shading parameters; CG and Metal differ in 0.08% of pixels. The big blue block at left is one folder of 400k same-type files, so its ripple is per-file cushion texture at near-pixel size.
2. **Is clone policy (a), plain allocated size matching `du`, acceptable?** Fact: the plan preferred clone-aware totals, but they are wrong on any Mac with Time Machine local snapshots and cost 40% to 75% of scan speed; on this home folder the over-count from clones is about 2.5%.
3. **Go or no-go for Milestone 5?** Fact: every measured budget holds with at least 5x margin; three manual checks (network off, cloud-only folder, SMB share) are open and owned by Milestone 9, none blocking.
