#!/bin/bash
# Build and mount the scanner test fixtures.
#
#   ./scripts/make-fixtures.sh              build fresh images, mount at /Volumes/MDSFixture (+ /Volumes/MDSFAT),
#                                           populate, record ground truth
#   ./scripts/make-fixtures.sh --mount      mount the existing images at the fixed names (no rebuild)
#   ./scripts/make-fixtures.sh --attach DIR attach a private copy at DIR with -nobrowse (automated tests);
#                                           the nested mount is attached at DIR/nested/mnt
#   ./scripts/make-fixtures.sh --attach-fat DIR  attach a private copy of the exFAT image at DIR with -nobrowse
#   ./scripts/make-fixtures.sh --detach DIR detach a copy attached with --attach or --attach-fat and delete it
#   ./scripts/make-fixtures.sh --expected   print the recorded ground truth (plus live du if mounted)
#   ./scripts/make-fixtures.sh --clean      detach every fixture image (fixed names and copies)
#
# The fixed name /Volumes/MDSFixture is reserved for hands-on use. A second attach would
# silently become "MDSFixture 1", so the script refuses when the name is taken.
# Images live in build/fixtures (override with MDS_FIXTURE_DIR). Never needs sudo.
# The chmod 000 case is skipped when running as root.
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$PWD"
FIX_DIR="${MDS_FIXTURE_DIR:-$ROOT/build/fixtures}"
MAIN_IMG="$FIX_DIR/fixture.dmg"
NESTED_IMG="$FIX_DIR/nested.dmg"
FAT_IMG="$FIX_DIR/exfat.dmg"
COPIES="$FIX_DIR/copies"
EXPECTED="$FIX_DIR/expected.txt"
MNT="/Volumes/MDSFixture"
FAT_MNT="/Volumes/MDSFAT"

die() { echo "make-fixtures: $*" >&2; exit 1; }

# Used KiB on the volume holding $1, from statfs (df reports (f_blocks - f_bfree) in 1K units).
used_kb() { sync; sleep 1; sync; df -k "$1" | awk 'NR==2 {print $3}'; }

# Sum of st_blocks (512-byte) over every non-directory object under $1, each inode once.
stat_blocks() {
    (cd "$1" && find . \( -type f -o -type l \) -execdir stat -f "%i %b" -- {} + 2>/dev/null || true) \
        | sort -u | awk '{s+=$2} END {print s+0}'
}

# Disk device (/dev/diskN) and image path pairs for every attached image, one per line.
attached_images() {
    hdiutil info | awk '
        /^image-path/ { sub(/^image-path[ \t]*:[ \t]*/, ""); img=$0; dev=""; next }
        /^\/dev\/disk[0-9]+[ \t]/ { if (img != "" && dev == "") { dev=$1; print dev "\t" img } }
    '
}

detach_dev() { hdiutil detach "$1" -quiet 2>/dev/null || hdiutil detach "$1" -force -quiet; }

do_clean() {
    local found=0 dev img
    # Nested images first: they are mounted inside the outer fixture.
    for pass in nested other; do
        while IFS=$'\t' read -r dev img; do
            [[ -z "$dev" ]] && continue
            case "$img" in "$FIX_DIR"/*) ;; *) continue ;; esac
            local is_nested=no
            case "$(basename "$img")" in nested*) is_nested=yes ;; esac
            if [[ $pass == nested && $is_nested == no ]] || [[ $pass == other && $is_nested == yes ]]; then continue; fi
            echo "detaching $dev ($img)"
            detach_dev "$dev"
            found=1
        done < <(attached_images)
    done
    rm -rf "$COPIES"
    [[ $found == 0 ]] && echo "nothing attached"
    return 0
}

attach_main_fixed() {
    [[ -e "$MNT" ]] && die "$MNT is already mounted; run --clean first"
    hdiutil attach "$MAIN_IMG" -owners on -quiet
    [[ -d "$MNT" ]] || die "expected $MNT after attach"
    hdiutil attach "$NESTED_IMG" -owners on -nobrowse -mountpoint "$MNT/nested/mnt" -quiet
    if [[ -e "$FAT_MNT" ]]; then echo "warning: $FAT_MNT already mounted, skipping exFAT" >&2
    else hdiutil attach "$FAT_IMG" -quiet; fi
}

populate_case() { # name, then the commands run inside the case directory via a function
    local name="$1" fn="$2" before after
    mkdir -p "$MNT/$name"
    before=$(used_kb "$MNT")
    (cd "$MNT/$name" && "$fn")
    after=$(used_kb "$MNT")
    echo "$name $((after - before))" >> "$FIX_DIR/deltas.txt"
}

case_plain() {
    head -c 1000000 /dev/urandom > a-1000000.bin
    head -c 4096 /dev/urandom > b-4096.bin
    printf 'x' > c-1.txt
    : > zero-0.bin
}
case_sparse() {
    # 1 MiB of data written at offset 99 MiB: logical 100 MiB, about 1 MiB allocated.
    dd if=/dev/urandom of=sparse.bin bs=1048576 count=1 seek=99 2>/dev/null
}
case_clones() {
    head -c 8388608 /dev/urandom > orig.bin
    cp -c orig.bin clone1.bin
    cp -c orig.bin clone2.bin
    cp -c orig.bin modified-clone.bin
    # Overwrite 1 MiB in the middle of one clone: those blocks become private to it.
    dd if=/dev/urandom of=modified-clone.bin bs=1048576 count=1 seek=3 conv=notrunc 2>/dev/null
}
case_hardlinks() {
    mkdir -p two three x y z
    head -c 2097152 /dev/urandom > two/a.bin
    ln two/a.bin x/a-link.bin
    head -c 3145728 /dev/urandom > three/b.bin
    ln three/b.bin y/b-link1.bin
    ln three/b.bin z/b-link2.bin
}
case_symlinks() {
    head -c 1048576 /dev/urandom > target.bin
    ln -s target.bin link-to-file
    ln -s ../plain link-to-dir
    mkdir loopdir
    ln -s .. loopdir/up            # directory loop: loopdir/up -> symlinks/
    ln -s loop-b loop-a            # symlink loop
    ln -s loop-a loop-b
    ln -s does-not-exist dangling
}
case_compressed() {
    local src="$FIX_DIR/tmp/compress-src.txt"
    mkdir -p "$FIX_DIR/tmp"
    # 4 MiB of highly compressible text.
    { yes "MikeDirStat compressible fixture line 0123456789" || true; } | head -c 4194304 > "$src"
    ditto --hfsCompression "$src" compressed.txt
    rm -f "$src"
}
case_xattr() {
    head -c 1024 /dev/urandom > with-xattr.bin
    # 256 KiB xattr: APFS stores values over about 3.8 KiB as a separate stream with its own blocks.
    xattr -w com.interappdev.mds.big "$(head -c 262144 /dev/zero | tr '\0' 'x')" with-xattr.bin
}
case_rsrc() {
    head -c 1024 /dev/urandom > with-rsrc.bin
    head -c 524288 /dev/urandom > with-rsrc.bin/..namedfork/rsrc
}
case_empty() { mkdir -p empty-dir; }
case_deep() {
    # 25 levels of 50-character names: the absolute path is well beyond PATH_MAX (1024).
    local n=50 i name
    name=$(printf 'd%.0s' $(seq 1 $n))
    for i in $(seq 1 25); do mkdir "$name"; cd "$name"; done
    head -c 102400 /dev/urandom > bottom.bin
}
case_unreadable() {
    mkdir -p locked
    head -c 1048576 /dev/urandom > locked/secret.bin
    if [[ $(id -u) -ne 0 ]]; then chmod 000 locked; else echo "running as root: chmod 000 case skipped" >&2; fi
}
case_unicode() {
    head -c 1000 /dev/urandom > "$(printf 'cafe\xcc\x81-nfd.txt')"          # e + combining acute
    head -c 1000 /dev/urandom > "$(printf 'na\xc3\xafve-nfc.txt')"           # precomposed i-diaeresis
    mkdir -p "📁 emoji folder"
    head -c 1000 /dev/urandom > "📁 emoji folder/👍🏽.txt"
    head -c 1000 /dev/urandom > "שלום-rtl.txt"
    head -c 1000 /dev/urandom > "$(printf 'line\nbreak.txt')"
    head -c 1000 /dev/urandom > " leading-space.txt"
    head -c 1000 /dev/urandom > "-leading-dash.txt"
    head -c 1000 /dev/urandom > "$(printf 'zwj-\xe2\x80\x8d-joiner.txt')"
    head -c 1000 /dev/urandom > "漢字かなカナ.txt"
    # 255-byte name (85 three-byte characters).
    head -c 1000 /dev/urandom > "$(printf '中%.0s' $(seq 1 85))"
}

record_expected() {
    local out="$EXPECTED"
    {
        echo "# MDSFixture ground truth, recorded $(date '+%Y-%m-%d %H:%M')"
        echo "# delta_kb: statfs used-KiB delta around populating the case (sync + 1 s settle)"
        echo "# du_kb: du -sk of the case folder; stat_kb: sum of stat %b (per inode) / 2"
        printf "%-12s %10s %10s %10s\n" case delta_kb du_kb stat_kb
        local name delta du st
        while read -r name delta; do
            du=$(du -sk "$MNT/$name" 2>/dev/null | awk '{print $1}' || true)
            st=$(stat_blocks "$MNT/$name")
            printf "%-12s %10s %10s %10s\n" "$name" "$delta" "${du:-?}" "$((st / 2))"
        done < "$FIX_DIR/deltas.txt"
        echo "TOTAL_DELTA_KB $TOTAL_DELTA"
        echo "VOLUME_DU_KB $(du -sk "$MNT" 2>/dev/null | awk '{print $1}' || true)"
        echo
        echo "# per object: case path blocks512 size links inode flags"
        (cd "$MNT" && find . -mindepth 2 \( -type f -o -type l \) -exec stat -f "%b %z %l %i %Sf %N" {} + 2>/dev/null) | sort -k6 || true
    } > "$out"
}

do_create() {
    command -v hdiutil >/dev/null || die "hdiutil not found"
    [[ -e "$MNT" ]] && die "$MNT is already mounted; run --clean first"
    [[ -e "$FAT_MNT" ]] && die "$FAT_MNT is already mounted; run --clean first"
    mkdir -p "$FIX_DIR"
    rm -f "$MAIN_IMG" "$NESTED_IMG" "$FAT_IMG" "$FIX_DIR/deltas.txt"
    echo "creating images in $FIX_DIR"
    hdiutil create -size 400m -fs APFS -volname MDSFixture -type UDIF "$MAIN_IMG" -quiet
    hdiutil create -size 40m -fs APFS -volname MDSNested -type UDIF "$NESTED_IMG" -quiet
    hdiutil create -size 64m -fs ExFAT -volname MDSFAT -type UDIF "$FAT_IMG" -quiet

    # Populate the nested image on its own first (temporary private mount).
    local tmpm="$FIX_DIR/tmp/nested-mnt"
    mkdir -p "$tmpm"
    hdiutil attach "$NESTED_IMG" -owners on -nobrowse -mountpoint "$tmpm" -quiet
    head -c 5242880 /dev/urandom > "$tmpm/inside-nested-5MiB.bin"
    hdiutil detach "$tmpm" -quiet

    hdiutil attach "$MAIN_IMG" -owners on -quiet
    [[ -d "$MNT" ]] || die "expected $MNT after attach"
    local start; start=$(used_kb "$MNT")
    for c in plain sparse clones hardlinks symlinks compressed xattr rsrc empty deep unreadable unicode; do
        populate_case "$c" "case_$c"
    done
    mkdir -p "$MNT/nested/mnt"
    echo "nested 0" >> "$FIX_DIR/deltas.txt"
    TOTAL_DELTA=$(( $(used_kb "$MNT") - start ))
    hdiutil attach "$NESTED_IMG" -owners on -nobrowse -mountpoint "$MNT/nested/mnt" -quiet

    hdiutil attach "$FAT_IMG" -quiet
    [[ -d "$FAT_MNT" ]] || die "expected $FAT_MNT after attach"
    head -c 1 /dev/urandom > "$FAT_MNT/one-byte.bin"
    head -c 1000 /dev/urandom > "$FAT_MNT/thousand.bin"
    head -c 100000 /dev/urandom > "$FAT_MNT/hundred-k.bin"
    mkdir -p "$FAT_MNT/sub"
    head -c 3000000 /dev/urandom > "$FAT_MNT/sub/three-m.bin"
    : > "$FAT_MNT/sub/empty.bin"

    record_expected
    rm -rf "$FIX_DIR/tmp"
    echo "fixture ready at $MNT (nested mount at $MNT/nested/mnt), exFAT at $FAT_MNT"
    echo "ground truth: $EXPECTED"
}

do_attach() {
    local dir="$1"
    [[ -f "$MAIN_IMG" ]] || die "no fixture image; run without arguments first"
    mkdir -p "$COPIES" "$dir"
    local tag; tag=$(basename "$dir")-$$
    cp -c "$MAIN_IMG" "$COPIES/main-$tag.dmg"
    cp -c "$NESTED_IMG" "$COPIES/nested-$tag.dmg"
    hdiutil attach "$COPIES/main-$tag.dmg" -owners on -nobrowse -mountpoint "$dir" -quiet
    hdiutil attach "$COPIES/nested-$tag.dmg" -owners on -nobrowse -mountpoint "$dir/nested/mnt" -quiet
    echo "$dir"
}

do_attach_fat() {
    local dir="$1"
    [[ -f "$FAT_IMG" ]] || die "no exFAT image; run without arguments first"
    mkdir -p "$COPIES" "$dir"
    local tag; tag=$(basename "$dir")-$$
    cp -c "$FAT_IMG" "$COPIES/fat-$tag.dmg"
    hdiutil attach "$COPIES/fat-$tag.dmg" -nobrowse -mountpoint "$dir" -quiet
    echo "$dir"
}

do_detach() {
    local dir="$1" base
    base=$(basename "$dir")
    hdiutil detach "$dir/nested/mnt" -force -quiet 2>/dev/null || true
    hdiutil detach "$dir" -force -quiet 2>/dev/null || true
    rm -f "$COPIES"/main-"$base"-*.dmg "$COPIES"/nested-"$base"-*.dmg "$COPIES"/fat-"$base"-*.dmg
}

do_expected() {
    [[ -f "$EXPECTED" ]] || die "no ground truth yet; run without arguments first"
    cat "$EXPECTED"
    if [[ -d "$MNT" ]]; then
        echo
        echo "# live du -sk on $MNT now"
        du -sk "$MNT"/* 2>/dev/null || true
    fi
}

case "${1:-}" in
    "")          do_create ;;
    --mount)     attach_main_fixed; echo "mounted $MNT" ;;
    --attach)    [[ -n "${2:-}" ]] || die "--attach needs a directory"; do_attach "$2" ;;
    --attach-fat) [[ -n "${2:-}" ]] || die "--attach-fat needs a directory"; do_attach_fat "$2" ;;
    --detach)    [[ -n "${2:-}" ]] || die "--detach needs a directory"; do_detach "$2" ;;
    --expected)  do_expected ;;
    --clean)     do_clean ;;
    -h|--help)   sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//' ;;
    *)           die "unknown option $1 (try --help)" ;;
esac
