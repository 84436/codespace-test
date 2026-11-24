# Stock LineageOS kernel + BakaSU (manual hooks) for xiaomi-munch

> Original instructions, kept as written. See "Corrections from the first build (2026-11-24)" at the end before following them.

## Scope
- Device: Xiaomi POCO F4 / Redmi K40S (`munch`), official LineageOS.
- Goal: the stock LineageOS kernel, unchanged except for BakaSU (ReSukiSU renamed) integrated with manual hooks.
- Output: the raw kernel `Image`. Repack it into `boot.img` with AOSP `mkbootimg`.
- Not needed: the full ROM source tree, `vendor_boot`, `dtbo`, AnyKernel3.

## Facts checked on 2026-11-24 (verify again before relying on them)
- Kernel source: `https://github.com/LineageOS/android_kernel_xiaomi_sm8250`.
  Branches: `lineage-22.2`, `lineage-23.0`, `lineage-23.1`, `lineage-23.2`, `lineage-24.0`.
  `lineage-23.2` is Linux 4.19.325. A shallow clone is about 1.5 GB.
- Config fragments, from the `lineage-23.2` branches of `android_device_xiaomi_sm8250-common` and `android_device_xiaomi_munch`:
  `vendor/kona-perf_defconfig vendor/debugfs.config vendor/xiaomi/sm8250-common.config vendor/xiaomi/munch.config`
- Boot layout: virtual A/B, boot header v3. The kernel is a plain `Image` in `boot`. The dtb lives in `vendor_boot`, and dtbo has its own partition.
  Lineage Recovery also lives in `vendor_boot`, so a broken `boot.img` leaves recovery and fastboot working.
- Resulting `.config`: `CONFIG_LTO_CLANG=y`, `CONFIG_THINLTO=y`, `CONFIG_MODVERSIONS=y`, `CONFIG_KPROBES` unset,
  `CONFIG_LOCALVERSION="-perf"`, `CONFIG_LOCALVERSION_AUTO=y`.
  Only 3 options are built as modules: `USB_GSPCA`, `RMNET_PERF`, `RMNET_SHS`.
- Toolchain: Ubuntu clang 18.1.3 with `LLVM=1 LLVM_IAS=1` compiled about 630 objects with no errors. A full build has not been run.
- BakaSU: `https://github.com/Baka-SU/BakaSU`. Its `kernel/setup.sh` clones that repo.
  Manual hook guide: https://bakasu.org/guide/manual-integrate.html
  The build fails on purpose if a required hook is missing (`kernel/tools/manual_hook_check.mk`).

## 0. Requirements
- Linux x86_64 with roughly 5 GB free (estimate).
- Packages: `git make clang lld llvm flex bison bc cpio libssl-dev libelf-dev python3`
- AOSP `mkbootimg` and `unpack_bootimg`.
- Phone: unlocked bootloader, plus working `adb` and `fastboot`.

## 1. Record what the phone is running
```sh
adb shell uname -r                    # e.g. 4.19.325-perf-gXXXXXXXXXXXX
adb shell getprop ro.lineage.version
adb shell lsmod                       # note which modules are loaded
```
Extract the stock `boot.img` from the matching LineageOS zip with `payload-dumper-go`.
It is both your repack base and your rollback image.

## 2. Get the kernel source
```sh
git clone --depth 1 -b lineage-23.2 https://github.com/LineageOS/android_kernel_xiaomi_sm8250 kernel
cd kernel
```
Use the branch that matches the installed LineageOS version. Check branch names with
`git ls-remote --heads https://github.com/LineageOS/android_kernel_xiaomi_sm8250`.

## 3. Add BakaSU
```sh
curl -LSs "https://raw.githubusercontent.com/Baka-SU/BakaSU/main/kernel/setup.sh" | bash
```
This clones BakaSU into `KernelSU/`, symlinks `drivers/kernelsu`, and edits `drivers/Makefile` and `drivers/Kconfig`.

## 4. Add the manual hooks
Take the exact snippets and their extern declarations from https://bakasu.org/guide/manual-integrate.html.
Use the 4.19 variants. Guard each one with `#ifdef CONFIG_KSU_MANUAL_HOOK`.

The build checks for these strings with grep and stops if one is missing:

| File | Function (4.19) | Required string |
|---|---|---|
| `fs/exec.c` | `do_execveat_common` (also `do_execve`, `compat_do_execve` per guide) | `ksu_handle_execveat` |
| `fs/open.c` | `do_faccessat` | `ksu_handle_faccessat` |
| `fs/stat.c` | `vfs_statx` (also `newfstatat`, `fstatat64` per guide) | `ksu_handle_stat` |
| `fs/stat.c` | `newfstat` | `ksu_handle_newfstat_ret` |
| `fs/stat.c` | `fstat64` | `ksu_handle_fstat64_ret` (the guide calls it optional, but the check requires it) |
| `kernel/reboot.c` | `SYSCALL_DEFINE4(reboot, ...)` | `ksu_handle_sys_reboot` |

These must NOT be present. They are leftovers from older KernelSU patches, and the build fails if it finds them:
- `ksu_handle_execve`, `ksu_handle_post_execve` in `fs/exec.c` (deprecated)
- `ksu_vfs_read_hook` in `fs/read_write.c`
- `is_ksu_transition` in `security/selinux/hooks.c`
- `ksu_handle_rename` in `security/security.c`

Handled automatically below 6.8 by the `AUTO_*` options in step 5, so leave them alone: setresuid, sys_read, input_event.

Optional:
- The safe-mode hook in `drivers/input/input.c` (`input_handle_event`). The guide recommends it for bootloop recovery.
- A `path_umount` backport in `fs/namespace.c`. It makes the "umount modules" feature work.

## 5. Config fragment
Create `arch/arm64/configs/vendor/ksu.config`:
```
CONFIG_KSU=y
# The hook-method choice defaults to the tracepoint hook, which is GKI-only and fails here,
# so manual hooks must be selected explicitly.
CONFIG_KSU_MANUAL_HOOK=y
# Defaults, listed for clarity:
CONFIG_KSU_MANUAL_HOOK_AUTO_SETUID_HOOK=y
CONFIG_KSU_MANUAL_HOOK_AUTO_INITRC_HOOK=y
CONFIG_KSU_MANUAL_HOOK_AUTO_INPUT_HOOK=y
```

## 6. Match the kernel version string
`CONFIG_MODVERSIONS=y` is set and `rmnet_perf`/`rmnet_shs` are modules. If the version string differs, the ROM's
copies of those modules may refuse to load (inferred, not tested). Pin the suffix to the one the phone reports:
```sh
# If `uname -r` on the phone printed 4.19.325-perf-g71b13e62f057:
echo "-g71b13e62f057" > .scmversion   # 4.19's scripts/setlocalversion uses this file if it exists
```

## 7. Build
```sh
export ARCH=arm64 LLVM=1 LLVM_IAS=1
make O=out vendor/kona-perf_defconfig vendor/debugfs.config \
  vendor/xiaomi/sm8250-common.config vendor/xiaomi/munch.config vendor/ksu.config
grep -E "^CONFIG_KSU=|^CONFIG_KSU_MANUAL_HOOK=" out/.config   # both must be =y
make -j"$(nproc)" O=out Image
```
- The log should show `.../manual_hook: <hook> found` lines.
- Output: `out/arch/arm64/boot/Image`.
- Check the version: `strings out/arch/arm64/boot/Image | grep "Linux version"` should match `uname -r` from step 1.

## 8. Repack and flash
```sh
unpack_bootimg --boot_img boot.img --out unpacked --format=mkbootimg > args.txt
cp out/arch/arm64/boot/Image unpacked/kernel
eval mkbootimg $(cat args.txt) --output new-boot.img
fastboot flash boot new-boot.img      # writes to the active slot
```
- Rollback: `fastboot flash boot boot.img`. Use the stock image from step 1.
- Install the BakaSU manager app. The repo README says where builds are published.
- Multi-manager support is on by default, so other KernelSU-family managers may also work.

## 9. After every LineageOS update
The update replaces `boot`, which removes your kernel.
1. Fetch the matching branch (`git fetch --depth 1 origin lineage-23.2 && git reset --hard FETCH_HEAD`).
2. Re-run step 3, and re-apply the hooks if upstream touched those files.
3. Update `.scmversion`, rebuild, then repack from the NEW stock `boot.img`.

## Troubleshooting
| Symptom | Fix |
|---|---|
| `You lost <hook> hook in your kernel` | Add that hook (step 4). |
| `<x> is incompatible hook` | Remove the leftover hook (step 4). |
| `TP hooks are incompatible with Non-GKI/GKI 1.0 kernels` | `CONFIG_KSU_MANUAL_HOOK=y` is missing (step 5). |
| `flex: not found`, `cpio: command not found` | Install the host packages (step 0). |
| Bootloop | Flash the stock `boot.img`. Recovery in `vendor_boot` is unaffected. |
| Mobile data oddities after boot | Compare `uname -r` and `lsmod` against step 1. Fix `.scmversion`. |

## Notes for agents
- Shallow clones and config generation (`make ... defconfig`) are fine.
- Ask the user before running the full kernel build or anything else heavy.
- Branch names, the BakaSU setup URL, and the hook rules change. Re-check them at runtime:
  `git ls-remote`, the hook guide, `KernelSU/kernel/tools/manual_hook_check.mk`.
- Never modify or flash `vendor_boot` or `dtbo`.
- Never flash anything to the phone yourself. Hand the user the image and the command.

---

## Corrections from the first build (2026-11-24)

These were found while building for `lineage-23.2-20261123-nightly-munch`. `build.sh` already applies them.

- **No phone needed for steps 1 and 6.** download.lineageos.org lists `boot.img` and `build-manifest.xml` per build
  (API: `https://download.lineageos.org/api/v2/devices/munch/builds`). No payload-dumper needed.
- **Kernel commit:** take it from `build-manifest.xml` (`LineageOS/android_kernel_xiaomi_sm8250` revision), not the branch head.
- **Version string** is `4.19.325-cip131-st15-perf-g71b13e62f057`. `-cip131-st15` comes from the tree's
  `localversion-cip` and `localversion-st` files. `.scmversion` holds only `-g` plus 12 hex chars of the commit.
- **Toolchain:** the stock kernel was built with AOSP clang r563880c (clang 21), not Ubuntu clang 18.
  The revision of `platform/prebuilts/clang/host/linux-x86` is in the manifest. Download only that directory:
  `https://android.googlesource.com/platform/prebuilts/clang/host/linux-x86/+archive/<rev>/clang-r563880c.tar.gz` (1.2 GB).
- **Config check:** the stock kernel embeds its config (`CONFIG_IKCONFIG=y`). Run `scripts/extract-ikconfig` on the stock kernel
  and diff it against `out/.config`. With the four fragments plus `ksu.config`, only KSU options differ.
- **faccessat:** the guide's 4.19+ variant hooks `SYSCALL_DEFINE3(faccessat)`, not `do_faccessat`.
- **execve:** in 4.19 the body of `do_execveat_common` moved to `__do_execve_file`. The hooks go there:
  `ksu_handle_execveat` at the top and `ksu_handle_post_execveat` just before `putname`, both behind `if (filename)`,
  because `do_execve_file()` passes a NULL filename and the handler would dereference it.
  The guide marks the `do_execve`/`compat_do_execve` variant deprecated (it breaks root on Android 17 QPR2 and later).
- **stat:** `ksu_handle_stat` in `newfstatat` and `fstatat64`; `ksu_handle_newfstat_ret` in `newfstat`; `ksu_handle_fstat64_ret` in `fstat64`.
- **Static symbol exports:** the guide now has this section, but it is only needed without `CONFIG_KALLSYMS_ALL`.
  The stock config has `CONFIG_KALLSYMS_ALL=y`, so no SELinux symbols need changing.
- **Not added:** the optional `path_umount` backport and the safe-mode input hook.
- **mkbootimg:** from AOSP `platform/system/tools/mkbootimg`. Run it with plain `python3`, not `python3 -I`, because it imports its own `gki` module.
  The repacked image has no AVB footer. With an unlocked bootloader it still boots.
- **Resources:** the build took about 10 minutes on 4 cores with 16 GB RAM. Work dir plus toolchain is about 12 GB.
