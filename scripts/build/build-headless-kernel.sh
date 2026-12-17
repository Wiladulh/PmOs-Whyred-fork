#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SOURCE_DIR="${SOURCE_DIR:?SOURCE_DIR must point to the pinned kernel Git checkout}"
WORK_DIR="${WORK_DIR:-${RUNNER_TEMP:-/tmp}/whyred-kernel-build}"
ARTIFACT_DIR="${ARTIFACT_DIR:-$ROOT/out/headless-kernel}"
EXPECTED_COMMIT="52437615171ebb82a6a01a99544bd095dcc18f12"
EXPECTED_RELEASE="7.0.14-sdm660"

SRC="$(cd "$SOURCE_DIR" && pwd)"
actual_commit="$(git -C "$SRC" rev-parse HEAD)"
[ "$actual_commit" = "$EXPECTED_COMMIT" ] || {
  echo "Kernel source commit mismatch: expected $EXPECTED_COMMIT, got $actual_commit" >&2
  exit 1
}
git -C "$SRC" reset --hard "$EXPECTED_COMMIT"
git -C "$SRC" clean -fdx
cleanup_source() {
  if [ -d "$SRC/.git" ]; then
    git -C "$SRC" reset --hard "$EXPECTED_COMMIT" >/dev/null 2>&1 || true
    git -C "$SRC" clean -fdx >/dev/null 2>&1 || true
  fi
}
trap cleanup_source EXIT

LLVM_BIN="${LLVM_BIN:-/opt/llvm-23.1.6/bin}"
export PATH="$LLVM_BIN:$PATH"
export LOCALVERSION=""
clang --version | grep -F '23.1.6' >/dev/null
ld.lld --version | grep -F '23.1.6' >/dev/null
pahole --version | grep -F '1.25' >/dev/null

for tool in make python3 dtc modinfo depmod zstd llvm-readelf; do
  command -v "$tool" >/dev/null 2>&1 || {
    echo "Required build/verification tool missing: $tool" >&2
    exit 1
  }
done

rm -rf "$WORK_DIR" "$ARTIFACT_DIR"
mkdir -p "$WORK_DIR" "$ARTIFACT_DIR"

patch --batch --forward -p1 -d "$SRC" < "$ROOT/config/kernel/patches/0001-dts-whyred-charge-voltage.patch"
patch --batch --forward -p1 -d "$SRC" < "$ROOT/config/kernel/patches/0002-qcom_smbx-charge-limiter.patch"

cp "$ROOT/config/kernel/config-7.0.14-sdm660-headless" "$SRC/.config"
make -C "$SRC" ARCH=arm64 LLVM=1 olddefconfig
python3 "$ROOT/scripts/verify/verify-headless-config.py" "$SRC/.config"

kernel_version="$(make -s -C "$SRC" ARCH=arm64 LLVM=1 kernelversion)"
kernel_release="$(make -s -C "$SRC" ARCH=arm64 LLVM=1 kernelrelease)"
[ "$kernel_version" = "7.0.14" ] && [ "$kernel_release" = "$EXPECTED_RELEASE" ] || {
  echo "Unexpected kernel version/release: $kernel_version / $kernel_release" >&2
  exit 1
}

for option in CONFIG_MODULES CONFIG_MODULE_SIG CONFIG_MODULE_SIG_ALL CONFIG_MODULE_COMPRESS CONFIG_MODULE_COMPRESS_ZSTD CONFIG_MODULE_COMPRESS_ALL; do
  grep -Fx "$option=y" "$SRC/.config" >/dev/null || {
    echo "Required module build/install option is disabled: $option" >&2
    exit 1
  }
done

printf 'Building complete Whyred headless kernel %s (%s), including all configured modules\n' "$kernel_version" "$kernel_release"

make -j"$(nproc)" -C "$SRC" ARCH=arm64 LLVM=1 \
  Image qcom/sdm636-xiaomi-whyred.dtb modules

IMAGE="$SRC/arch/arm64/boot/Image"
DTB="$SRC/arch/arm64/boot/dts/qcom/sdm636-xiaomi-whyred.dtb"
MODULE="$SRC/drivers/power/supply/qcom_smbx.ko"
[ -s "$IMAGE" ] && [ -s "$DTB" ] && [ -s "$MODULE" ] || {
  echo "Kernel Image, Whyred DTB, or qcom_smbx module is missing" >&2
  exit 1
}

landlock_symbols=0
for symbol in landlock_create_ruleset landlock_add_rule landlock_restrict_self; do
  count="$(grep -cF "$symbol" "$SRC/System.map" || true)"
  if [ "$count" -lt 1 ]; then
    echo "Required Landlock API symbol missing from System.map: $symbol" >&2
    exit 1
  fi
  printf 'Landlock API %s: %s symbol record(s)\n' "$symbol" "$count"
  landlock_symbols=$((landlock_symbols + count))
done

python3 - "$DTB" <<'PY'
import re
import subprocess
import sys

result = subprocess.run(
    ["dtc", "-I", "dtb", "-O", "dts", sys.argv[1]],
    check=True,
    capture_output=True,
    text=True,
)
match = re.search(
    r"voltage-max-design-microvolt\s*=\s*<([^>]+)>",
    result.stdout,
)
if not match:
    raise SystemExit("DTB does not contain voltage-max-design-microvolt")
value = int(match.group(1).strip(), 0)
if value != 4082304:
    raise SystemExit(f"Wrong battery voltage limit: {value}, expected 4082304")
print(f"DTB voltage limit: {value} uV")
PY

vermagic="$(modinfo -F vermagic "$MODULE")"
expected_vermagic="$EXPECTED_RELEASE SMP preempt mod_unload aarch64"
[ "$vermagic" = "$expected_vermagic" ] || {
  echo "Unexpected qcom_smbx vermagic: $vermagic" >&2
  exit 1
}

python3 - "$MODULE" <<'PY'
import re
import subprocess
import sys

result = subprocess.run(
    ["llvm-readelf", "-SW", sys.argv[1]],
    check=True,
    capture_output=True,
    text=True,
)
match = re.search(
    r"\.gnu\.linkonce\.this_module\s+\S+\s+\S+\s+\S+\s+([0-9a-fA-F]+)",
    result.stdout,
)
if not match:
    raise SystemExit("qcom_smbx module is missing .gnu.linkonce.this_module")
size = int(match.group(1), 16)
if size != 0x500:
    raise SystemExit(f"Wrong this_module size: 0x{size:x}, expected 0x500")
print(f"qcom_smbx this_module size: 0x{size:x}")
PY

MODULE_STAGE="$WORK_DIR/modules-root"
MODULE_TREE="$MODULE_STAGE/lib/modules/$kernel_release"
mkdir -p "$MODULE_STAGE"

make -j"$(nproc)" -C "$SRC" ARCH=arm64 LLVM=1 \
  INSTALL_MOD_PATH="$MODULE_STAGE" DEPMOD=/bin/true modules_install

[ -d "$MODULE_TREE/kernel" ] || {
  echo "modules_install did not create $MODULE_TREE/kernel" >&2
  exit 1
}
[ -s "$MODULE_TREE/modules.order" ] || {
  echo "modules.order is missing from installed module tree" >&2
  exit 1
}
[ -f "$MODULE_TREE/modules.builtin" ] || {
  echo "modules.builtin is missing from installed module tree" >&2
  exit 1
}

module_count=0
while IFS= read -r module; do
  [ -n "$module" ] || continue
  case "$module" in
    *.ko) ;;
    *) echo "Unexpected modules.order entry: $module" >&2; exit 1 ;;
  esac
  module_path="${module#kernel/}"
  case "$module_path" in
    /*|../*|*/../*|*/..) echo "Unsafe modules.order path: $module" >&2; exit 1 ;;
  esac
  installed="$MODULE_TREE/kernel/$module_path.zst"
  [ -s "$installed" ] || {
    echo "Built module was not installed/compressed: $installed" >&2
    exit 1
  }
  zstd -tq "$installed"
  module_count=$((module_count + 1))
done < "$MODULE_TREE/modules.order"

installed_count="$(find "$MODULE_TREE/kernel" -type f -name '*.ko.zst' | wc -l | tr -d ' ')"
[ "$module_count" -gt 0 ] && [ "$installed_count" -eq "$module_count" ] || {
  echo "Module count mismatch: modules.order=$module_count installed=$installed_count" >&2
  exit 1
}

tmp_module="$WORK_DIR/verify-module.ko"
first_signer=""
while IFS= read -r -d '' installed; do
  zstd -q -d -c "$installed" > "$tmp_module"
  module_vermagic="$(modinfo -F vermagic "$tmp_module")"
  [ "$module_vermagic" = "$expected_vermagic" ] || {
    echo "Wrong vermagic in $installed: $module_vermagic" >&2
    exit 1
  }
  signer="$(modinfo -F signer "$tmp_module")"
  sig_id="$(modinfo -F sig_id "$tmp_module")"
  sig_hashalgo="$(modinfo -F sig_hashalgo "$tmp_module")"
  [ -n "$signer" ] && [ -n "$sig_id" ] && [ "$sig_hashalgo" = "sha512" ] || {
    echo "Missing/incorrect module signature metadata: $installed" >&2
    exit 1
  }
  if [ -z "$first_signer" ]; then
    first_signer="$signer"
  elif [ "$signer" != "$first_signer" ]; then
    echo "Inconsistent module signer in $installed: $signer" >&2
    exit 1
  fi
done < <(find "$MODULE_TREE/kernel" -type f -name '*.ko.zst' -print0)

rm -f "$MODULE_TREE/build"
depmod -b "$MODULE_STAGE" -F "$SRC/System.map" "$kernel_release"
for metadata in modules.dep modules.alias; do
  [ -s "$MODULE_TREE/$metadata" ] || {
    echo "depmod did not generate $metadata" >&2
    exit 1
  }
done

for expected in ath10k_core ath10k_snoc btqca btqcomsmd usb_f_ncm qrtr qrtr-smd qrtr-tun rmnet ipa qmi_helpers qcom_battmgr qcom_smbb qcom_smbx qcom_common qcom_q6v5 qcom_q6v5_mss qcom_q6v5_wcss qcom_sysmon qcom_wcnss_pil qcom_pil_info mdt_loader rmtfs_mem; do
  if ! grep -Fq "/$expected.ko" "$MODULE_TREE/modules.order"; then
    echo "Required configured module was not built: $expected" >&2
    exit 1
  fi
done

qcom_installed="$MODULE_TREE/kernel/drivers/power/supply/qcom_smbx.ko.zst"
[ -s "$qcom_installed" ] || {
  echo "Installed qcom_smbx module is missing" >&2
  exit 1
}
cp "$qcom_installed" "$ARTIFACT_DIR/qcom_smbx.ko.zst"
zstd -tq "$ARTIFACT_DIR/qcom_smbx.ko.zst"

cp "$IMAGE" "$ARTIFACT_DIR/Image"
cp "$DTB" "$ARTIFACT_DIR/sdm636-xiaomi-whyred.dtb"
cp "$SRC/.config" "$ARTIFACT_DIR/config"
cp "$SRC/System.map" "$ARTIFACT_DIR/System.map"
mkdir -p "$ARTIFACT_DIR/modules"
cp -a "$MODULE_STAGE/lib" "$ARTIFACT_DIR/modules/"

{
  printf 'kernel_version=%s\n' "$kernel_version"
  printf 'kernel_release=%s\n' "$kernel_release"
  printf 'clang=%s\n' "$(clang --version | sed -n '1p')"
  printf 'lld=%s\n' "$(ld.lld --version | sed -n '1p')"
  printf 'pahole=%s\n' "$(pahole --version)"
  printf 'module_count=%s\n' "$module_count"
  printf 'module_signer=%s\n' "$first_signer"
  printf 'module_signature_hash=sha512\n'
  printf 'qcom_smbx_vermagic=%s\n' "$expected_vermagic"
  printf 'qcom_smbx_this_module_size=0x500\n'
  printf 'landlock_symbols=%s\n' "$landlock_symbols"
  printf 'source_commit=%s\n' "$EXPECTED_COMMIT"
  (
    cd "$ARTIFACT_DIR"
    sha256sum Image sdm636-xiaomi-whyred.dtb qcom_smbx.ko.zst \
      "modules/lib/modules/$kernel_release/modules.dep"
  )
} > "$ARTIFACT_DIR/BUILD-MANIFEST.txt"

printf 'PASS: kernel, DTB, %s signed/compressed modules, module dependencies and static checks. Artifacts: %s\n' \
  "$module_count" "$ARTIFACT_DIR"
