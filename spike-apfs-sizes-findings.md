# Spike: APFS size accuracy (Milestone 2)

Date: 2026-11-17. Machine: Mac Studio, Apple M3 Ultra (32 cores: 24 performance, 8 efficiency), 512 GB RAM, internal SSD, macOS 26.6.2, Swift 6.4. Data volume holds 2.7 TB with two Time Machine local snapshots. The terminal running the spike has Full Disk Access; the no-FDA checks were run through `launchctl submit` (launchd is then the responsible process).

Code: `Sources/DirStatCore/Scan/Spike*.swift` (scanner A, scanner B, driver), `Sources/mds/Scan*.swift` (`mds scan ...` subcommands), `scripts/make-fixtures.sh`. Throwaway quality; Milestone 5 rewrites it.

## TL;DR

- **API: scanner A (`getattrlistbulk`).** It matches `du` on every fixture case, also handles paths beyond `PATH_MAX` (FileManager and `du` both fail there), returns mount status, firmlink and dataless flags per entry, and is 1.6x to 2.3x faster than FileManager at the best worker count (2x at one worker).
- **Size: allocated size (`ATTR_FILE_ALLOCSIZE`, data plus resource fork), hard links counted once per (device ID, file ID).** This is exactly `du -sk`.
- **Clone policy: (a), plain allocated size per file.** Private size is useless on a real Data volume (Time Machine local snapshots make 99% of bytes "not private"), and partially modified clones have no link to their family. Flag clones; do not do clone-aware totals in v1.
- **Concurrency: dedicated threads, 8 workers, not all cores.** Throughput peaks at 6 to 8 workers and collapses beyond that (32 workers burn 396 s of kernel CPU for a 17 s scan). The hypothesis (dedicated threads) stands: the cooperative pool was exactly as fast, so it buys nothing, and it is worse for the thread-scoped I/O policy and for abandoning a stuck worker.
- **Do not request private size or clone ID in bulk:** they make the scan about 40% slower; the extended flags alone cost nothing.
- **Never downloads:** the thread-scoped `IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES` = OFF works and overrides a process-scope ON. Reading a dataless file fails in 0.1 ms with `EDEADLK`; listing directories never touched dataless files.
- **Speed vs `du -sk`, warm cache:** home folder (6.0 M entries, 2.2 TB) 23 s with 8 threads vs 111 s for du (4.8x); `/Applications` (686 k entries) 1.5 s vs 4.4 to 7.9 s for du (3x to 5x). Single-threaded, A is no faster than du: both are bound by the same kernel work, so the win comes from parallelism.

## 1. Fixture

`./scripts/make-fixtures.sh` builds three UDIF images in `build/fixtures/` (no sudo):

- `fixture.dmg` (APFS, 400 MB), mounted at `/Volumes/MDSFixture`, one folder per case: plain files, a sparse file, APFS clones with one partially modified, hard links (2 and 3 links across folders), symlinks (file, folder, `loopdir/up -> ..`, a two-link loop, dangling), an HFS-compressed file (`ditto --hfsCompression`), a 256 KiB extended attribute, a 512 KiB resource fork, an empty folder, a 25-level path of about 1275 bytes, a `chmod 000` folder (skipped as root), odd Unicode names (NFD, NFC, emoji with skin tone, RTL, newline, leading space and dash, zero-width joiner, CJK, a 255-byte name).
- `nested.dmg` (APFS, 40 MB, one 5 MiB file), attached with `-nobrowse` on `nested/mnt` inside the fixture.
- `exfat.dmg` (exFAT, 64 MB), mounted at `/Volumes/MDSFAT`.

Mounting rules: the fixed names are only for hands-on use and the script refuses to run if one is already mounted (so it never becomes "MDSFixture 1"). `--attach DIR` APFS-clones the images (`cp -c`, instant) and attaches the copy at `DIR` with `-nobrowse`, nested mount included; `--detach DIR` removes it; `--clean` detaches every image under `build/fixtures` (nested first) and deletes the copies. `--mount` re-mounts the existing images without rebuilding. `--expected` prints the ground truth.

Ground truth (`--expected`) per case: the `statfs` used-KiB delta around populating that case (`sync` plus a 1 s settle), `du -sk`, and the sum of `stat -f %b` per inode. APFS block accounting settled fast enough that the deltas are exact to the block.

## 2. Accuracy per fixture case

From `mds scan compare` (all KiB). A = getattrlistbulk, B = FileManager per directory. "hl-dedup" counts each (device, file ID) once. Clone b1 charges a pure clone family (same clone ID) once; b2 additionally charges a partial clone only its private size.

| case | statfs delta | du -sk | stat %b | A raw | A hl-dedup | A clone b1 | A clone b2 | B raw | B hl-dedup | notes |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| plain | 988 | 988 | 988 | 988 | 988 | 988 | 988 | 988 | 988 | |
| sparse | 1024 | 1024 | 1024 | 1024 | 1024 | 1024 | 1024 | 1024 | 1024 | logical 100 MiB |
| clones | 9224 | 32768 | 32768 | 32768 | 32768 | 16384 | 9216 | 32768 | 32768 | B sees only "may share" |
| hardlinks | 5120 | 5120 | 5120 | 13312 | 5120 | 5120 | 5120 | 13312 | 5120 | 2 groups, 5 paths |
| symlinks | 1028 | 1024 | 1024 | 1024 | 1024 | 1024 | 1024 | 1024 | 1024 | 6 links, none followed |
| compressed | 36 | 36 | 36 | 36 | 36 | 36 | 36 | 36 | 36 | logical 4 MiB |
| xattr | 260 | 4 | 4 | 4 | 4 | 4 | 4 | 4 | 4 | 256 KiB xattr invisible to all |
| rsrc | 516 | 516 | 516 | 516 | 516 | 516 | 516 | 516 | 516 | data 4 + rsrc 512 |
| empty | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | |
| deep | 108 | **0** | 100 | 100 | 100 | 100 | 100 | **0** | **0** | du and B: ENAMETOOLONG |
| unreadable | 1024 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | A and B: EACCES |
| unicode | 44 | 40 | 40 | 40 | 40 | 40 | 40 | 40 | 40 | 11 names round-trip |
| nested | 0 | **5120** | 5120 | 0 | 0 | 0 | 0 | 0 | 0 | A: mount status; B: isVolumeKey |

Rebuilding the fixture from scratch reproduced every ground-truth number exactly.

What the cases show:

- **Plain, sparse, compressed, resource fork, unicode: A = B = du = stat.** Sparse reports 1 MiB allocated for a 100 MiB logical file (and `EF_IS_SPARSE`). Compressed reports 36 KiB allocated for 4 MiB logical, with `UF_COMPRESSED` in the flags. `ATTR_FILE_ALLOCSIZE` and `totalFileAllocatedSizeKey` both include the resource fork (4 KiB data plus 512 KiB resource); `fileAllocatedSizeKey` and `ATTR_FILE_DATAALLOCSIZE` do not. Every odd name round-trips byte for byte (A copies raw UTF-8; nothing is normalized).
- **Hard links:** raw 13 MiB, deduped 5 MiB = du = statfs. On APFS `ATTR_CMN_FILEID` is the inode (same for every link) and `ATTR_CMNEXT_LINKID` is per link. B's `fileResourceIdentifierKey` is also equal across links, so B can dedupe too.
- **Clones:** the truth is 9 MiB (8 MiB shared plus 1 MiB rewritten), du and both scanners say 32 MiB. Only A can see clones: pure clones share `ATTR_CMNEXT_CLONEID` (26), have private size 0, refcount 3 and `EF_SHARES_ALL_BLOCKS`. The modified clone gets its **own** clone ID (30), refcount 1, private size 1 MiB, and nothing links it to family 26. b1 gives 16 MiB, b2 gives 9 MiB (correct here, see section 5 for why b2 is unsafe on real volumes). B has only `mayShareFileContentKey`.
- **Symlinks:** recorded, 0 bytes (APFS stores the target inline), never followed; the loops are harmless because nothing follows them. The 4 KiB statfs gap is directory metadata.
- **Extended attribute:** a 256 KiB xattr costs 256 KiB on disk (statfs) but no API reports it in allocated size: A, B, du and stat all show 4 KiB. Accepted undercount (summing xattr sizes needs `listxattr` per file). `EF_NO_XATTRS` being clear is the cheap tell that a file has some.
- **Deep path (about 1275 bytes):** A opens long paths component by component with `openat` and counts the 100 KiB file. **B fails with `ENAMETOOLONG`, and `du -sk` reports 0** (fts gives "File name too long").
- **Unreadable (`chmod 000`):** A and B both report `EACCES` and 0 bytes, du too. The 1 MiB inside is invisible to any non-root scanner; show "—", not zero.
- **Nested mount:** A skips `nested/mnt` via `DIR_MNTSTATUS_MNTPOINT`, B via `isVolumeKey`. `du -sk` (no `-x`) wrongly adds the other volume's 5 MiB.
- Whole volume: statfs delta 19376 KiB. A clone b2 gives 18068 KiB; the remaining 1308 KiB is the unreadable folder (1024), the xattr (256) and metadata. du says 46640 KiB.

## 3. Attributes and option flags (scanner A)

From `mds scan probe` (APFS fixture, home, exFAT):

- `ATTR_CMN_NAME` and `ATTR_CMN_RETURNED_ATTRS` are mandatory (`EINVAL` without them).
- The extended common attributes (private size, link ID, real dev ID, clone ID, ext flags, clone refcount) go in `forkattr` and are documented to need `FSOPT_ATTR_CMN_EXTENDED`. On macOS 26 `getattrlistbulk` returned them **with options 0 as well**, with identical values. Pass `FSOPT_ATTR_CMN_EXTENDED` anyway (documented contract).
- Do **not** pass `FSOPT_PACK_INVAL_ATTRS`: on exFAT it makes unsupported attributes come back as zeros (private size 0, clone ID 0), which look like real values. Without it, the returned-attributes mask says exactly what is present; parse by that mask.
- `ATTR_CMN_ERROR` only appears in the returned mask when an entry has an error (or with PACK_INVAL); always request it.
- `FSOPT_RETURN_REALDEV` changes `ATTR_CMN_DEVID` from the volume group's logical device to the physical volume (system 16777235 vs data 16777234 on `/`). Not needed; see section 7.
- Directories return `DIR_MOUNTSTATUS`; symlinks return the file attributes (sizes of the link itself, 0 allocated on APFS).
- B's prefetched keys were all populated on APFS. B has no clone ID, private size, mount status, firmlink or dataless flag; mount points come from `isVolumeKey`.

## 4. Speed

All runs warm cache, release build, best of N (N = 3 for `/Applications`, 1 for home, whose cache was warmed by several earlier full scans). `du -sk` was run through `mds scan nomat` so it could not download cloud files. Other work (the Milestone 3 worker) was running on the same Mac, so absolute numbers vary by about 1.5x between sessions; `du` on `/Applications` measured 4.4 s, 5.1 s and 7.9 s in three sessions. Compare rows within one table.

Attribute sets for A: **flags** = name, error, devid, objtype, modtime, flags, fileid, mount status, link count, logical and allocated size, plus `ATTR_CMNEXT_EXT_FLAGS`; **clone** = flags plus private size, link ID, clone ID and clone refcount.

**`/Applications`** (686,190 entries, 35.2 GiB allocated)

| engine | pool | 1 | 2 | 4 | 6 | 8 | 12 | 16 | 32 (all cores) |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| A, flags | threads | 7.61 s | 4.14 | 2.27 | 1.67 | **1.54** | 1.89 | 2.82 | 4.69 |
| A, flags | tasks | 7.39 | 4.09 | 2.30 | 1.68 | 1.57 | 1.89 | 2.94 | 4.64 |
| A, clone | threads | 7.94 | 5.88 | 3.20 | 3.09 | 3.69 | 6.87 | 11.06 | 15.72 |
| A, clone | tasks | 10.66 | 5.83 | 3.55 | 3.06 | 3.74 | 6.91 | 11.40 | 15.47 |
| B (FileManager per dir) | threads | 15.32 | 8.50 | 4.46 | | 3.60 | | | 9.20 |
| B | tasks | 15.31 | 8.15 | 4.47 | | 3.47 | | | 9.19 |
| B (deep enumerator) | single | 10.70 | | | | | | | |
| `du -sk` | single | 4.4 to 7.9 | | | | | | | |

Peak: A flags at 8 threads, 1.54 s = 445,000 entries/s.

**Home folder** (about 5.97 M entries, 2.13 TiB allocated; one run each)

| engine, attrs | pool | workers | wall | entries/s |
|---|---|---:|---:|---:|
| A, clone | threads | 1 | 123.3 s | 48,400 |
| A, clone | threads | 4 | 39.6 s | 150,700 |
| A, clone | threads | 6 | 32.8 s | 182,100 |
| A, clone | threads | 8 | 36.3 s | 164,800 |
| A, clone | threads | 16 | 113.1 s | 52,800 |
| A, clone | threads | 32 | 158.6 s | 37,700 |
| A, clone | tasks | 8 | 36.9 s | 161,700 |
| A, flags | threads | 4 | 30.0 s | 199,400 |
| A, flags | threads | 8 | **23.1 s** | **259,000** |
| A, flags | threads | 12 | 32.4 s | 184,400 |
| A, flags | threads | 32 | 86.5 s | 69,000 |
| A, minimal (no cmnext) | threads | 6 | 23.5 s | 253,800 |
| B per dir | threads | 1 | 171.9 s | 34,700 |
| B per dir | threads | 8 | 37.0 s | 161,400 |
| B deep enumerator | single | 1 | 164.4 s | 36,300 |
| `du -sk` | single | 1 | 110.5 s | |

**Fixture** (84 entries): every engine finishes in 1 to 3 ms; `du -sk` takes 70 ms, mostly process start. Too small to rank anything.

Observations:

- **Cost of the clone attributes:** on home at 6 threads, minimal 23.5 s, flags 23.2 s, clone 32.7 s. Private size and clone ID are computed per file by APFS and also make the kernel contention much worse (at 32 workers on `/Applications`: 4.7 s with flags, 15.7 s with clone).
- **A vs B:** at 1 worker A is 2x faster than B per directory and 1.4x faster than the deep enumerator. At the 8-worker peak B catches up with A clone (both are limited by the kernel) but not with A flags (3.5 s vs 1.5 s on `/Applications`, 37 s vs 23 s on home).
- **Totals agree with du:** home A 2,289,767,308 KiB vs du 2,289,771,264 KiB (0.0002%, the home folder was live). B was 12 entries off on `/Applications`: small HFS-compressed files whose data lives in the decmpfs xattr report 0 for `totalFileAllocatedSizeKey` while A, `stat` and `du` say 4 KiB. On home B saw 1,600 fewer entries and about 300 MiB less than A with no reported error (not chased further; likely paths beyond `PATH_MAX` and the same compressed-file case).

## 5. Decision: clone policy

**Recommendation: (a) plain allocated size per file, matching du.** Option (b) needs per-file private size, and private size is not a usable quantity on a real Mac: on the home folder (6.0 M entries, 2.2 TB allocated) private size summed to 13 GB, because the two Time Machine local snapshots trap the blocks of every older file; 4.17 M ordinary files (no clone flag, one link) reported private < allocated, 2070 GiB in total. Private size is also 0 for HFS-compressed files and excludes the resource fork. Clone ID only groups pure clones; a partially modified clone gets its own ID with no pointer to its family, so its shared blocks cannot be attributed to anyone, let alone moved to a survivor when a member is trashed. The clone attributes are also **not** cheap in bulk: private size and clone ID make the home scan about 40% slower (23 s vs 33 s at 6 threads) and worsen kernel contention. The extended flags alone are free, so v1 should request only `ATTR_CMNEXT_EXT_FLAGS` and use `EF_MAY_SHARE_BLOCKS` / `EF_SHARES_ALL_BLOCKS` to set a "clone" node flag and to soften the trash message ("may free less space than shown: this file shares blocks with copies"). On the home folder 661 k files may share blocks, in 351 k distinct clone IDs, and charging each pure family once would shrink the total by 2.5% (2183.6 to 2130.7 GiB). That is a Post-MVP option ("count pure clone families once", b1), never b2.

## 6. Decision: hard link policy

**Recommendation:** dedupe key is (`ATTR_CMN_DEVID`, `ATTR_CMN_FILEID`), the inode, which is identical across links on APFS (verified). Owner rule: **among the links that are visible (seen in this scan and not tombstoned), the owner is the one whose full path is smallest by plain UTF-8 byte comparison.** It needs no saved state, is evaluable over any subset, is independent of scan order and worker count (so rescans of an unchanged tree are stable), and Undo just re-runs it (unit-tested in `SpikeScanTests`). Every other link shows the same size greyed as "hard link, counted at <owner>". The store keeps `linkCount` per group and flags groups where the links seen are fewer than `linkCount` (424 of 17,687 groups in the home folder) for the P2-10 message. `ATTR_CMNEXT_LINKID` (persistent per link) would be an alternative key that survives renames, but the path rule is easier to explain in the UI and works for both engines. Directories never count as hard links (APFS has no directory hard links; ignore `ATTR_DIR_LINKCOUNT`).

## 7. Decision: volume boundary policy

Findings from `mds scan mounts / /System/Volumes /Volumes`:

- `DIR_MOUNTSTATUS_MNTPOINT` is set on every real mount seen: `/dev`, `/System/Volumes/{Data,VM,Preboot,Update,xarts,iSCPreboot,Hardware}`, `/Volumes/*` (images and the SMB share), and the fixture's nested mount.
- **The device ID fallback alone would double-count the startup disk:** `/System/Volumes/Data` has the same `st_dev` (16777234) as `/`, because a volume group reports one logical device. Only the mount-status bit catches it.
- Firmlinks (`/Applications`, `/Library`, `/Users`, `/Volumes`, `/private`, `/opt`, `/cores`) carry `SF_FIRMLINK` in `ATTR_CMN_FLAGS`, are not mount points, and have the same logical `st_dev`, so a scan of `/` enters them with no special case. With `FSOPT_RETURN_REALDEV` they would differ and need the firmlink exception, so do not use it.

**Recommendation:** a directory is "another volume" when `DIR_MNTSTATUS_MNTPOINT` is set (primary), or when `fstat` on the opened directory gives an `st_dev` different from the root's (fallback, for file systems that do not report mount status). Never enter either; show the node as "Other volume, not scanned". For root `/`: scan `/` normally. That counts the sealed system volume once (via `/System`, `/usr`, `/bin`, `/sbin`) and the Data volume once through the firmlinks, and skips `/System/Volumes/Data` as a mount point, so nothing is double-counted. To also count the few Data-only folders that no firmlink reaches (`MobileSoftwareUpdate`, `.PreviousSystemInformation`, `sw`, `mnt`, and the root-only `.Spotlight-V100`, `.fseventsd`, `.DocumentRevisions-V100`), M5 can additionally list the top level of `/System/Volumes/Data` and scan only the entries that are not firmlink targets (`/usr/share/firmlinks` lists them). `/System/Volumes/VM` (swap) and the other system volumes stay skipped, per P1-40.

## 8. iCloud and file provider items (dataless)

Tested with `mds scan dataless` on `~/Library/Mobile Documents` (iCloud Drive with Optimize Storage) and `~/Library/CloudStorage/Dropbox`:

- The inherited **process** policy in this shell was already `IOPOL_MATERIALIZE_DATALESS_FILES_ON` (2), so a plain `du` or FileManager walk from here would download. `setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, OFF)` returned 0 and **overrides the process ON** for that thread.
- Found 27 dataless files in the home scan (11 in iCloud Drive, 16 in Dropbox, 5 GB logical in total); all report `SF_DATALESS` (0x40000000) in `ATTR_CMN_FLAGS`, allocated size 0, and their real logical size. They stayed dataless after every scan (checked with `lstat` afterwards).
- With the policy OFF, `open` succeeds and `read` of a dataless file fails in 0.1 ms with **`EDEADLK`**, without fetching (still dataless, 0 blocks). Tested on 4 files across both providers.
- **No dataless folders exist on this Mac** (none in iCloud Drive, Dropbox, or anywhere in the 6 M entry home scan), so "listing a cloud-only folder fails fast" could not be observed. The scanner never lists a directory flagged `SF_DATALESS` (it becomes a flagged, zero-size, non-expandable node), so it does not depend on that failure; M5 should still treat `EDEADLK` from `open`/`getattrlistbulk` as "cloud-only, not downloaded".
- The process policy also **survives `exec`**: `mds scan nomat -- <cmd>` sets the process scope to OFF and execs; the child saw OFF. The `du` baselines in section 4 were run that way.
- Detection and labels: file with `SF_DATALESS` = "In iCloud (or provider), not downloaded", size = allocated (0), tooltip shows the logical size. Directory with `SF_DATALESS` = cloud-only folder, never listed. B (FileManager) has no dataless flag; another reason for A.
- Scanner threads on the cooperative pool would have to set the thread policy before every directory and leave it set on a shared pool thread (it would then also apply to unrelated tasks); dedicated threads set it once.

**Manual checks for the user** (could not be done unattended): turn Wi-Fi off, run `swift run -c release mds scan ~ --workers 8` and confirm it completes with no "downloading" in Finder and no `bird`/`fileproviderd` network activity in Activity Monitor; in iCloud Drive, right-click a folder that has never been opened on this Mac (or use "Remove Download" on a folder) to get a dataless folder, then run `mds scan dataless "~/Library/Mobile Documents" --tries 3` and confirm the folder is reported and its listing fails fast (`EDEADLK`) and it is still dataless afterwards.

## 9. Errno split for unreadable folders

From `mds scan errno` with and without Full Disk Access (no-FDA run through `launchctl submit`):

| path | with FDA | without FDA |
|---|---|---|
| `~/Library/Mail`, `Messages`, `Safari`, `Cookies` | ok | open: **EPERM** |
| `/private/var/root`, `/private/var/db/sudo`, `/System/Volumes/Data/.Spotlight-V100`, fixture `chmod 000`, fixture `.fseventsd` | open: **EACCES** | open: **EACCES** |
| `/private/var/db/ConfigurationProfiles/Store` (SIP) | lstat and open: **EPERM** | lstat and open: **EPERM** |
| `/Volumes/vault` (SMB share mounted by another user) | **EACCES** | not tested |

The split holds: privacy protection gives `EPERM` on `open`, POSIX permissions give `EACCES`. The error surfaces at `open` of the folder, not inside `getattrlistbulk` (the parent listing shows the entry normally). SIP-protected folders give `EPERM` even with FDA, which confirms P2-07 ("protected by macOS" when the probe says access is granted). FileManager wraps both as Cocoa 257; the POSIX errno is in `NSUnderlyingError`. For the SIP case FileManager reports Cocoa 260 "no such file", which is wrong; another point for A.

One more cause appeared under load: **`EINTR`** on 8 folders in `~/Library/Containers/*` (other apps' sandbox containers) during the 32-thread home scan only. Single-threaded they list fine. M5 must retry `open` and `getattrlistbulk` on `EINTR` (bounded, say 3 times) before calling a folder inaccessible.

## 10. Non-APFS and network roots

exFAT image (`mds scan probe /Volumes/MDSFAT`, `mds scan fallback /Volumes/MDSFAT`):

- `statfs`: `f_bsize` 4096 (the cluster size), `f_iosize` 1 MiB. All 6 files returned `ATTR_FILE_ALLOCSIZE`, and logical size rounded up to `f_bsize` equalled the returned allocated size for all 6 (3044 KiB either way; du says 3056 with the folders). So on exFAT the fallback is not needed, and where it is used it is exact for plain files. On APFS the same rounding is useless (155 MiB "rounded logical" against 49 MiB allocated on the fixture, because of the sparse, compressed and cloned files), which is why it must only ever be a fallback.

- Returned: name, dev ID, object type, mod time, flags, file ID, link count, logical size, **allocated size**, data length and data allocated size, mount status, link ID, real dev ID. Not returned: private size, clone ID, ext flags, clone refcount, resource fork sizes. So hard link and clone logic simply never trigger.
- exFAT synthesizes file IDs for empty files that **change on every listing** (counting down from 2^64). Never use the file ID as a persistent identity on non-APFS volumes (only as the hard link key, and only where link count > 1).
- Network share: the only one mounted (`/Volumes/vault`, SMB) belongs to another user session and returns `EACCES` at its root, so no network attributes could be measured. Manual check for the user: mount an SMB share as yourself and run `mds scan fallback /Volumes/<share>`; it prints which entries returned allocated size and how far the rounded-up logical size is from it.

**Recommendation:** use allocated size whenever the returned mask has `ATTR_FILE_ALLOCSIZE`; otherwise logical size rounded up to `statfs.f_bsize` (not `st_blksize`, which is the 1 MiB I/O size on exFAT) and set "sizes approximate". Never request `FSOPT_PACK_INVAL_ATTRS`.

## 11. Decision: concurrency model

Hypothesis going in (P2-08): dedicated scanner threads are required. Attempt to disprove it: run the same work on the cooperative pool (`--pool tasks`: N tasks in a `TaskGroup` pulling from the same queue, idle tasks polling with `Task.sleep` because they must not block on a condition).

Results (tables in section 4):

- **The pool gives no speed advantage.** At every worker count, tasks and threads are within noise of each other (`/Applications`, flags: 1.54 s vs 1.57 s at 8). The work is almost entirely blocking system calls (user time 0.16 s against 16.8 s of system time at 6 workers), so the scheduler choice does not matter for throughput.
- **More workers than about 8 is actively harmful.** At 32 workers `/Applications` takes 17.3 s wall with **396 s of system CPU** (6 workers: 3.9 s wall, 16.8 s system). That is kernel lock contention in APFS, not our queue: replacing the condition broadcast with targeted signals changed nothing. The cooperative pool's natural width (all 32 cores) is therefore the wrong default; the pool would have to be capped anyway.
- **Thread-scoped I/O policy:** on the pool it must be set before every directory, and then stays set on a shared pool thread, silently changing behaviour for unrelated tasks that later run there (a Quick Look or file read on that thread would fail with `EDEADLK` instead of downloading). With dedicated threads it is set once at thread start and never leaks.
- **Abandoning a stuck worker** (consent prompt, dead network mount, P1-34): a blocked pool thread is lost to the whole process until the call returns, and with a width of 32 a few dead mounts starve the app's other async work. A dedicated thread can simply be orphaned and replaced.
- **Scheduling:** none of the runs showed starvation, but they were all CPU-light by design.

**Decision: the hypothesis holds.** Use a pool of dedicated `Thread`s (blocking queue, one directory per unit of work), with Swift concurrency only for orchestration. Default size: **8 workers**, capped at the number of performance cores, on the evidence above (peak at 6 to 8 on a 24 P-core M3 Ultra; M6 should repeat the curve on a base M-series Mac with 4 to 6 P-cores, where the peak may be lower). Never default to all cores. `EINTR` (seen only at 32 workers) must be retried.

## 12. Recommendations for Milestone 4

1. Scanner A (`getattrlistbulk`) with descriptor-relative opens (`O_DIRECTORY | O_NOFOLLOW`), options `FSOPT_ATTR_CMN_EXTENDED` only, attributes: name, error, devid, objtype, modtime, flags, fileid, dir mount status, file link count, total size, alloc size, and `ATTR_CMNEXT_EXT_FLAGS` (clone flags). Do not request private size or clone ID (40% slower, no v1 use).
2. Size = allocated size; hard links deduped by (dev, file ID) with the smallest-path owner rule; clone policy (a).
3. Mount status first, `fstat` device as fallback; firmlinks need no exception; `/` handled as in section 7.
4. Dedicated threads, default pool size 8 (capped at the performance core count), thread-scoped dataless policy set once per thread, `EINTR` retried, `EDEADLK` = cloud-only.
5. Classify inaccessible folders by errno at `open`: `EPERM` = privacy (or SIP when FDA is granted), `EACCES` = permissions.
6. Fallback to rounded logical size on file systems that do not return allocated size.

## How to reproduce

```bash
./scripts/make-fixtures.sh                     # build + mount fixtures, record ground truth
./scripts/make-fixtures.sh --expected          # print ground truth
swift build -c release
.build/release/mds scan compare /Volumes/MDSFixture --expected build/fixtures/expected.txt
.build/release/mds scan probe /Volumes/MDSFixture --sample-count 4
.build/release/mds scan /Volumes/MDSFixture --dump --attrs full --details
.build/release/mds scan bench /Applications --engines bulk,fm,fmenum --pools threads,tasks --workers 1,2,4,8,0 --runs 3
.build/release/mds scan mounts / /System/Volumes /Volumes
.build/release/mds scan errno ~/Library/Mail /private/var/root
.build/release/mds scan dataless "$HOME/Library/Mobile Documents" --read-tries 2
.build/release/mds scan fallback /Volumes/MDSFAT
./scripts/make-fixtures.sh --clean
```
