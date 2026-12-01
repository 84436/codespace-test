#!/usr/bin/env bash
# Rebuild the stock LineageOS kernel for xiaomi munch (POCO F4 / Redmi K40S)
# with BakaSU integrated through manual hooks, then repack it into the
# matching stock boot.img.
#
# Usage:  ./build.sh [YYYYMMDD]      LineageOS build date (default: newest build)
# Env:    BAKASU_REF=main            BakaSU branch, tag or commit
#         WORK=./work                scratch dir (sources, toolchain, build tree)
#         TOOLCHAIN_DIR=...          reuse an already extracted AOSP clang
#         JOBS=$(nproc)
#         ALLOW_CONFIG_DIFF=1        build even if .config differs from stock beyond KSU
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
DEVICE=munch
KERNEL_REPO=https://github.com/LineageOS/android_kernel_xiaomi_sm8250
BAKASU_SETUP=https://raw.githubusercontent.com/Baka-SU/BakaSU/main/kernel/setup.sh
FRAGMENTS="vendor/kona-perf_defconfig vendor/debugfs.config vendor/xiaomi/sm8250-common.config vendor/xiaomi/munch.config vendor/ksu.config"
PATCH=$HERE/patches/bakasu-manual-hooks-4.19.patch
BUILD_DATE=${1:-}
BAKASU_REF=${BAKASU_REF:-main}
WORK=${WORK:-$HERE/work}
JOBS=${JOBS:-$(nproc)}

log() { printf '\n==> %s\n' "$*"; }
die() { printf '\nERROR: %s\n' "$*" >&2; exit 1; }

for t in git make curl python3 flex bison bc cpio tar sha256sum; do
	command -v "$t" >/dev/null || die "missing host tool: $t"
done

mkdir -p "$WORK"
WORK=$(cd "$WORK" && pwd)
cd "$WORK"

# 1. Pick the LineageOS build; download its boot.img and build-manifest.xml
log "Looking up LineageOS $DEVICE build ${BUILD_DATE:-(newest)}"
curl -fsSL "https://download.lineageos.org/api/v2/devices/$DEVICE/builds" -o builds.json
python3 - "$BUILD_DATE" > build.env <<'EOF' || die "no LineageOS $DEVICE build for date '$BUILD_DATE'"
import json, shlex, sys
want = sys.argv[1]
builds = json.load(open("builds.json"))
b = next((b for b in builds if not want or b["date"].replace("-", "") == want), None)
if b is None:
    sys.exit(1)
files = {f["filename"]: f for f in b["files"]}
print("LOS_VERSION=" + shlex.quote(b["version"]))
print("LOS_DATE=" + shlex.quote(b["date"].replace("-", "")))
print("LOS_TYPE=" + shlex.quote(b["type"]))
for key, name in (("BOOT", "boot.img"), ("MANIFEST", "build-manifest.xml")):
    print(key + "_URL=" + shlex.quote(files[name]["url"]))
    print(key + "_SHA256=" + shlex.quote(files[name]["sha256"]))
EOF
. ./build.env
echo "lineage-$LOS_VERSION-$LOS_DATE-$LOS_TYPE-$DEVICE"

fetch() { # url sha256 dest
	if [ -f "$3" ] && echo "$2  $3" | sha256sum -c --status; then return; fi
	curl -fL --retry 3 -o "$3.part" "$1"
	echo "$2  $3.part" | sha256sum -c --status || die "sha256 mismatch for $1"
	mv "$3.part" "$3"
}
STOCK=$WORK/stock-$LOS_VERSION-$LOS_DATE
mkdir -p "$STOCK"
fetch "$BOOT_URL" "$BOOT_SHA256" "$STOCK/boot.img"
fetch "$MANIFEST_URL" "$MANIFEST_SHA256" "$STOCK/build-manifest.xml"

rev_of() {
	grep -o "name=\"$1\"[^>]*" "$STOCK/build-manifest.xml" | grep -o 'revision="[0-9a-f]*"' | head -1 | cut -d'"' -f2
}
KERNEL_REV=$(rev_of LineageOS/android_kernel_xiaomi_sm8250)
CLANG_REV=$(rev_of platform/prebuilts/clang/host/linux-x86)
MKBOOTIMG_REV=$(rev_of platform/system/tools/mkbootimg)
[ -n "$KERNEL_REV" ] && [ -n "$CLANG_REV" ] && [ -n "$MKBOOTIMG_REV" ] ||
	die "could not read revisions from build-manifest.xml"
echo "kernel commit: $KERNEL_REV"

# 2. AOSP mkbootimg tools (same revision as the ROM build)
MKB=$WORK/mkbootimg-$MKBOOTIMG_REV
if [ ! -f "$MKB/mkbootimg.py" ]; then
	rm -rf "$MKB.tmp" && mkdir -p "$MKB.tmp"
	curl -fsSL "https://android.googlesource.com/platform/system/tools/mkbootimg/+archive/$MKBOOTIMG_REV.tar.gz" | tar xz -C "$MKB.tmp"
	mv "$MKB.tmp" "$MKB"
fi

# 3. Read the stock kernel: version string and the clang it was built with
rm -rf "$STOCK/unpacked"
python3 "$MKB/unpack_bootimg.py" --boot_img "$STOCK/boot.img" --out "$STOCK/unpacked" >/dev/null
STOCK_UNAME=$(grep -a -o -m1 'Linux version [0-9][^ ]*' "$STOCK/unpacked/kernel" | head -1 | cut -d' ' -f3)
CLANG_ID=$(grep -a -o 'based on r[0-9][0-9a-z]*' "$STOCK/unpacked/kernel" | head -1 | cut -d' ' -f3)
[ -n "$STOCK_UNAME" ] && [ -n "$CLANG_ID" ] || die "could not read the stock kernel version string"
echo "stock kernel: $STOCK_UNAME (clang-$CLANG_ID)"

# 4. Toolchain: the exact AOSP clang used for the stock kernel
TOOLCHAIN_DIR=${TOOLCHAIN_DIR:-$WORK/clang-$CLANG_ID}
if [ ! -x "$TOOLCHAIN_DIR/bin/clang" ]; then
	log "Downloading AOSP clang-$CLANG_ID (about 1.2 GB, 3.8 GB extracted)"
	rm -rf "$TOOLCHAIN_DIR.tmp" && mkdir -p "$TOOLCHAIN_DIR.tmp"
	curl -fL --retry 3 "https://android.googlesource.com/platform/prebuilts/clang/host/linux-x86/+archive/$CLANG_REV/clang-$CLANG_ID.tar.gz" |
		tar xz -C "$TOOLCHAIN_DIR.tmp"
	mv "$TOOLCHAIN_DIR.tmp" "$TOOLCHAIN_DIR"
fi
"$TOOLCHAIN_DIR/bin/clang" --version | grep -q "based on $CLANG_ID" ||
	die "$TOOLCHAIN_DIR is not clang-$CLANG_ID"

# 5. Kernel source at the exact commit the ROM was built from
KDIR=$WORK/kernel
log "Preparing kernel source"
if [ "$(git -C "$KDIR" rev-parse HEAD 2>/dev/null || true)" = "$KERNEL_REV" ]; then
	git -C "$KDIR" reset -q --hard
	git -C "$KDIR" clean -q -fdx -e /out # keep the build dir for faster rebuilds
else
	rm -rf "$KDIR"
	git init -q "$KDIR"
	git -C "$KDIR" fetch --depth 1 "$KERNEL_REPO" "$KERNEL_REV"
	git -C "$KDIR" checkout -q FETCH_HEAD
fi
cd "$KDIR"

# 6. BakaSU: setup.sh clones it into KernelSU/ and wires drivers/Makefile + Kconfig
log "Adding BakaSU ($BAKASU_REF)"
curl -fsSL "$BAKASU_SETUP" -o "$WORK/bakasu-setup.sh"
sh "$WORK/bakasu-setup.sh" "$BAKASU_REF"
[ "$(git -C KernelSU rev-parse HEAD)" = "$(git -C KernelSU rev-parse "$BAKASU_REF^{commit}")" ] ||
	die "BakaSU checkout of '$BAKASU_REF' failed"
BAKASU_COMMIT=$(git -C KernelSU rev-parse HEAD)

# 7. Manual hooks
log "Applying manual hooks"
git apply --check "$PATCH" ||
	die "the hook patch no longer applies (LineageOS changed fs/exec.c, fs/open.c, fs/stat.c or kernel/reboot.c).
Redo the hooks by hand in $KDIR (see PROMPT.md), then save them with:
  git -C $KDIR diff -- fs kernel > $PATCH"
git apply "$PATCH"

# 8. Config, pinned version suffix, and checks against the stock kernel
cp "$HERE/configs/ksu.config" arch/arm64/configs/vendor/ksu.config
echo "-g${KERNEL_REV:0:12}" > .scmversion
export PATH="$TOOLCHAIN_DIR/bin:$PATH" ARCH=arm64 LLVM=1 LLVM_IAS=1
make -s O=out $FRAGMENTS </dev/null >"$WORK/config.log" 2>&1 || die "config failed, see $WORK/config.log"
grep -q '^CONFIG_KSU=y' out/.config && grep -q '^CONFIG_KSU_MANUAL_HOOK=y' out/.config ||
	die "CONFIG_KSU or CONFIG_KSU_MANUAL_HOOK is not =y"
REL=$(make -s O=out kernelrelease)
[ "$REL" = "$STOCK_UNAME" ] || die "kernel release '$REL' differs from stock '$STOCK_UNAME'"

./scripts/extract-ikconfig "$STOCK/unpacked/kernel" > "$STOCK/stock.config"
norm() {
	grep -E '^(CONFIG_|# CONFIG_.* is not set)' "$1" |
		grep -vE '^(# )?CONFIG_(KSU|CC_VERSION_TEXT|CLANG_VERSION|AS_VERSION|LLD_VERSION|GCC_VERSION|LD_VERSION)' | sort
}
if ! diff <(norm "$STOCK/stock.config") <(norm out/.config) > "$WORK/config.diff"; then
	cat "$WORK/config.diff"
	[ "${ALLOW_CONFIG_DIFF:-0}" = 1 ] ||
		die "the config differs from the stock kernel's (above). Set ALLOW_CONFIG_DIFF=1 to build anyway."
fi
echo "config: identical to stock apart from KSU options"

# 9. Build
log "Building Image with $JOBS jobs (about 10 min on 4 cores)"
make -j"$JOBS" O=out Image 2>&1 | tee "$WORK/build.log"
BAKASU_VERSION=$(sed -n 's/^-- BakaSU version name: //p' "$WORK/build.log" | head -1)
[ -n "$BAKASU_VERSION" ] || die "could not read the BakaSU version from the build log"

# 10. Verify the result
log "Verifying"
IMG=$KDIR/out/arch/arm64/boot/Image
NEW_UNAME=$(grep -a -o -m1 'Linux version [0-9][^ ]*' "$IMG" | head -1 | cut -d' ' -f3)
[ "$NEW_UNAME" = "$STOCK_UNAME" ] || die "Image reports '$NEW_UNAME', stock is '$STOCK_UNAME'"
DIS=$(llvm-objdump -d --no-show-raw-insn \
	--disassemble-symbols=__arm64_sys_reboot,__arm64_sys_faccessat,__arm64_sys_newfstatat,__arm64_sys_newfstat,__arm64_sys_fstat64,__arm64_sys_fstatat64,__do_execve_file,do_execveat_common \
	out/vmlinux 2>/dev/null) # a checked function may be inlined away; only the hook calls matter
for hook in ksu_handle_sys_reboot ksu_handle_faccessat ksu_handle_stat ksu_handle_newfstat_ret \
	ksu_handle_fstat64_ret ksu_handle_execveat ksu_handle_post_execveat; do
	grep -q "<$hook>" <<<"$DIS" || die "no call to $hook found in the hooked syscalls"
done
echo "version string matches stock; all hook calls present"

# 11. Repack into the stock boot.img
OUT=$HERE/out/lineage-$LOS_VERSION-$LOS_DATE-bakasu-$BAKASU_VERSION
BOOT_NAME=boot-lineage-$LOS_VERSION-$LOS_DATE-$DEVICE-bakasu-$BAKASU_VERSION.img
rm -rf "$OUT" && mkdir -p "$OUT"
cp "$IMG" "$OUT/Image"
mapfile -d '' ARGS < <(python3 "$MKB/unpack_bootimg.py" --boot_img "$STOCK/boot.img" --out "$STOCK/unpacked" --format=mkbootimg -0)
[ "${#ARGS[@]}" -gt 0 ] || die "could not read the stock boot.img header"
for i in "${!ARGS[@]}"; do
	[ "${ARGS[$i]}" = --kernel ] && ARGS[$((i + 1))]=$OUT/Image
done
python3 "$MKB/mkbootimg.py" "${ARGS[@]}" --output "$OUT/$BOOT_NAME"
rm -rf "$WORK/verify"
python3 "$MKB/unpack_bootimg.py" --boot_img "$OUT/$BOOT_NAME" --out "$WORK/verify" >/dev/null
cmp -s "$WORK/verify/kernel" "$OUT/Image" && cmp -s "$WORK/verify/ramdisk" "$STOCK/unpacked/ramdisk" ||
	die "repacked boot image does not contain the new kernel and the stock ramdisk"

cat > "$OUT/BUILD-INFO.txt" <<EOF
LineageOS build : lineage-$LOS_VERSION-$LOS_DATE-$LOS_TYPE-$DEVICE
Stock boot.img  : $BOOT_URL
                  sha256 $BOOT_SHA256
Kernel source   : $KERNEL_REPO @ $KERNEL_REV
Kernel release  : $NEW_UNAME
BakaSU          : $BAKASU_VERSION (commit $BAKASU_COMMIT)
Toolchain       : $(clang --version | head -1)
Built           : $(date -u +%Y-%m-%dT%H:%M:%SZ)

$(cd "$OUT" && sha256sum Image "$BOOT_NAME")
EOF

log "Done"
cat "$OUT/BUILD-INFO.txt"
cat <<EOF

Output: $OUT
Flash:  fastboot flash boot $OUT/$BOOT_NAME
Undo:   fastboot flash boot $STOCK/boot.img
Branch for this build: xiaomi-munch-kernel-lineageos-$LOS_VERSION-bakasu-$BAKASU_VERSION
EOF
