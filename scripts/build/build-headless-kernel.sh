#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SOURCE_DIR="${SOURCE_DIR:?SOURCE_DIR must point to the pinned kernel Git checkout}"
WORK_DIR="${WORK_DIR:-${RUNNER_TEMP:-/tmp}/whyred-kernel-build}"
ARTIFACT_DIR="${ARTIFACT_DIR:-$ROOT/out/headless-kernel}"
EXPECTED_COMMIT="52437615171ebb82a6a01a99544bd095dcc18f12"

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
rm -rf "$SRC/.git"

LLVM_BIN="${LLVM_BIN:-/opt/llvm-23.1.6/bin}"
export PATH="$LLVM_BIN:$PATH"
clang --version | grep -F '23.1.6' >/dev/null
ld.lld --version | grep -F '23.1.6' >/dev/null
pahole --version | grep -F '1.25' >/dev/null

rm -rf "$WORK_DIR" "$ARTIFACT_DIR"
mkdir -p "$WORK_DIR" "$ARTIFACT_DIR"

patch --batch --forward -p1 -d "$SRC" < "$ROOT/config/kernel/patches/0001-dts-whyred-charge-voltage.patch"
patch --batch --forward -p1 -d "$SRC" < "$ROOT/config/kernel/patches/0002-qcom_smbx-charge-limiter.patch"

cp "$ROOT/config/kernel/config-7.0.14-sdm660-headless" "$SRC/.config"
make -C "$SRC" ARCH=arm64 LLVM=1 olddefconfig
python3 "$ROOT/scripts/verify/verify-headless-config.py" "$SRC/.config"

kernel_version="$(make -s -C "$SRC" ARCH=arm64 LLVM=1 kernelversion)"
kernel_release="$(make -s -C "$SRC" ARCH=arm64 LLVM=1 kernelrelease)"
[ "$kernel_version" = "7.0.14" ] && [ "$kernel_release" = "7.0.14-sdm660" ] || {
  echo "Unexpected kernel version/release: $kernel_version / $kernel_release" >&2
  exit 1
}
printf 'Building Whyred headless kernel %s (%s)\\n' "$kernel_version" "$kernel_release"

make -j"$(nproc)" -C "$SRC" ARCH=arm64 LLVM=1 Image qcom/sdm636-xiaomi-whyred.dtb
make -C "$SRC" ARCH=arm64 LLVM=1 modules_prepare
make -j"$(nproc)" -C "$SRC" ARCH=arm64 LLVM=1 drivers/power/supply/qcom_smbx.ko

IMAGE="$SRC/arch/arm64/boot/Image"
DTB="$SRC/arch/arm64/boot/dts/qcom/sdm636-xiaomi-whyred.dtb"
MODULE="$SRC/drivers/power/supply/qcom_smbx.ko"
[ -s "$IMAGE" ] && [ -s "$DTB" ] && [ -s "$MODULE" ]

landlock_symbols=0
for symbol in landlock_create_ruleset landlock_add_rule landlock_restrict_self; do
  count="$(grep -cE "[[:space:]]${symbol}([[:space:]]|$)" "$SRC/System.map" || true)"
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
expected_vermagic="7.0.14-sdm660 SMP preempt mod_unload aarch64"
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

llvm-objcopy --remove-section=.BTF "$MODULE"
[ -x "$SRC/scripts/sign-file" ] && [ -s "$SRC/certs/signing_key.pem" ] && [ -s "$SRC/certs/signing_key.x509" ] || {
  echo "Kernel module signing key/tool is missing" >&2
  exit 1
}
"$SRC/scripts/sign-file" sha512 "$SRC/certs/signing_key.pem" "$SRC/certs/signing_key.x509" "$MODULE"
signer="$(modinfo -F signer "$MODULE")"
[ -n "$signer" ] || {
  echo "qcom_smbx module is not signed after BTF removal" >&2
  exit 1
}
if llvm-readelf -S "$MODULE" | grep -Eq '[[:space:]]\.BTF([[:space:]]|$)'; then
  echo "BTF section remains in qcom_smbx.ko" >&2
  exit 1
fi

zstd -19 -q -f -o "$ARTIFACT_DIR/qcom_smbx.ko.zst" "$MODULE"
zstd -tq "$ARTIFACT_DIR/qcom_smbx.ko.zst"

cp "$IMAGE" "$ARTIFACT_DIR/Image"
cp "$DTB" "$ARTIFACT_DIR/sdm636-xiaomi-whyred.dtb"
cp "$SRC/.config" "$ARTIFACT_DIR/config"
cp "$SRC/System.map" "$ARTIFACT_DIR/System.map"

{
  printf 'kernel_version=%s\n' "$kernel_version"
  printf 'kernel_release=%s\n' "$kernel_release"
  printf 'clang=%s\n' "$(clang --version | sed -n '1p')"
  printf 'lld=%s\n' "$(ld.lld --version | sed -n '1p')"
  printf 'pahole=%s\n' "$(pahole --version)"
  printf 'qcom_smbx_vermagic=%s\n' "$vermagic"
  printf 'qcom_smbx_signer=%s\n' "$signer"
  printf 'landlock_symbols=%s\n' "$landlock_symbols"
  printf 'source_commit=%s\n' "$EXPECTED_COMMIT"
  sha256sum "$ARTIFACT_DIR/Image" "$ARTIFACT_DIR/sdm636-xiaomi-whyred.dtb" "$ARTIFACT_DIR/qcom_smbx.ko.zst"
} > "$ARTIFACT_DIR/BUILD-MANIFEST.txt"

printf 'Headless kernel build and static verification passed. Artifacts: %s\n' "$ARTIFACT_DIR"
