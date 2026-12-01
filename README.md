# xiaomi-munch kernel: LineageOS 23.2 + BakaSU (manual hooks)

Stock LineageOS kernel for POCO F4 / Redmi K40S (`munch`), unchanged except for BakaSU integrated with manual hooks.

## Latest build

`builds/lineage-23.2-20261130-bakasu-v4.2.0-rc3-44011d7b/BUILD-INFO.txt`: sources, versions and sha256 of the
`Image` and `boot-lineage-23.2-20261130-munch-bakasu-v4.2.0-rc3-44011d7b.img` built on 2026-12-01 (the images are not stored here).

```sh
fastboot flash boot boot-lineage-23.2-20261130-munch-bakasu-v4.2.0-rc3-44011d7b.img
```
Undo: flash the stock `boot.img` from the URL in `BUILD-INFO.txt`. Recovery lives in `vendor_boot` and is not touched.
Manager: BakaSU nightly CI build matching commit 44011d7b, or the v4.2.0-rc3 release or the nightly CI build (https://nightly.link/Baka-SU/BakaSU/workflows/build-manager/main).

## Rebuild after a LineageOS update

Each update replaces `boot`, so rebuild for every new build.

```sh
./build.sh 20261130                # LineageOS build date; omit for the newest
BAKASU_REF=v4.2.0-rc3 ./build.sh   # pin BakaSU (default: main)
```
Needs Linux x86_64, about 15 GB free, 16 GB RAM, and `git make curl python3 flex bison bc cpio tar`
(Ubuntu: `apt install git make curl python3 flex bison bc cpio libssl-dev libelf-dev`).
It took about 10 minutes on 4 cores, plus a 1.2 GB toolchain download the first time.

`build.sh` produced the 20261130 build. It automates the steps that were done by hand for the 20261123 build:
1. Reads the build from download.lineageos.org, downloads its `boot.img` and `build-manifest.xml`, checks sha256.
2. Takes the kernel commit, the AOSP clang revision and the mkbootimg revision from the manifest.
3. Reads the version string and clang version from the stock kernel, downloads that exact AOSP clang.
4. Fetches the kernel at that commit, runs BakaSU `setup.sh`, applies `patches/bakasu-manual-hooks-4.19.patch`.
5. Adds `configs/ksu.config`, pins `.scmversion`, and stops if the kernel release or the config (outside KSU options) differs from stock.
6. Builds `Image`, checks the version string and that every hook is called, repacks the stock `boot.img`.
7. Writes everything to `out/lineage-<ver>-<date>-bakasu-<bakasu version>/` and prints the branch name to use.

Then commit `build.sh` changes and the new `BUILD-INFO.txt` on a branch named
`xiaomi-munch-kernel-lineageos-23.2-bakasu-<BakaSU version>`.

## If build.sh stops

| Message | Fix |
|---|---|
| hook patch no longer applies | LineageOS changed a hooked file. Redo the hooks by hand (see `PROMPT.md`), then save them with the `git diff` command it prints. |
| `You lost <hook> hook` / `<x> is incompatible hook` | BakaSU changed its hook rules. Check https://bakasu.org/guide/manual-integrate.html and update the patch. |
| config differs from the stock kernel | A device config fragment changed. Check the list in the device repos' `BoardConfig*.mk` (`TARGET_KERNEL_CONFIG`) and update `FRAGMENTS` in `build.sh`. |
| kernel release differs from stock | The version string scheme changed. Compare with the stock kernel's `Linux version` string. |

## Files
- `build.sh`: the rebuild script.
- `patches/bakasu-manual-hooks-4.19.patch`: the manual hooks (`fs/exec.c`, `fs/open.c`, `fs/stat.c`, `kernel/reboot.c`).
- `configs/ksu.config`: config fragment that enables BakaSU with manual hooks.
- `PROMPT.md`: the original instructions, plus corrections learned during the first build.
- `builds/`: build records (`BUILD-INFO.txt`).
