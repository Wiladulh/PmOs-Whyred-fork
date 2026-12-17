#!/usr/bin/env python3
"""Inspect / verify an Android boot image (header v0) used by whyred.

Checks, in order:
  1. header magic + page size + kernel/ramdisk/second sizes
  2. kernel gzip stream: decompresses, contains the expected version string
  3. appended DTB (after kernel): magic, model, battery charge voltage
  4. ramdisk gzip+cpio: required headless modules, vermagic and signatures

Requires: python3, gzip, cpio, zstd, kmod/modinfo and dtc.

Usage:
  ./verify-boot-img.py boot.img
  ./verify-boot-img.py boot.img --expect-version 7.0.14-sdm660
  ./verify-boot-img.py boot.img --dump-dtb dtb.dts
Exit code 0 = all checks passed.
"""
import argparse
import gzip
import os
import re
import struct
import shutil
import subprocess
import sys
import tempfile
import zlib

MAGIC = b"ANDROID!"
DTB_MAGIC = b"\xd0\x0d\xfe\xed"


def gunzip_first_member(blob):
    """Decompress the first gzip member only; return (data, member_len).

    The whyred boot image stores `gzip(Image) + appended DTB` inside the
    kernel field, so plain gzip.decompress() chokes on the trailing DTB.
    """
    d = zlib.decompressobj(31)
    out = d.decompress(blob) + d.flush()
    return out, len(blob) - len(d.unused_data)


def decompress_any(blob):
    """Decompress a gzip / zstd / xz / lz4 blob. Returns (name, data)."""
    if blob[:2] == b"\x1f\x8b":
        return "gzip", gunzip_first_member(blob)[0]
    if blob[:4] == b"\x28\xb5\x2f\xfd":
        return "zstd", subprocess.run(["zstd", "-dc", "-q"], input=blob,
                                      capture_output=True, check=True).stdout
    if blob[:6] == b"\xfd7zXZ\x00":
        import lzma
        return "xz", lzma.decompress(blob)
    if blob[:4] == b"\x04\x22\x4d\x18":
        return "lz4", subprocess.run(["lz4", "-dc", "-q"], input=blob,
                                     capture_output=True, check=True).stdout
    raise ValueError("unknown compression magic %s" % blob[:4].hex())


def parse_header(data):
    if data[:8] != MAGIC:
        raise SystemExit("not an Android boot image (magic mismatch)")
    (kernel_size, kernel_addr, ramdisk_size, ramdisk_addr,
     second_size, second_addr, tags_addr, page_size,
     header_version, os_version) = struct.unpack("<10I", data[8:48])
    name = data[48:64].split(b"\x00")[0].decode(errors="replace")
    cmdline = data[64:576].split(b"\x00")[0].decode(errors="replace")
    return {
        "kernel_size": kernel_size, "kernel_addr": kernel_addr,
        "ramdisk_size": ramdisk_size, "ramdisk_addr": ramdisk_addr,
        "second_size": second_size, "second_addr": second_addr,
        "tags_addr": tags_addr, "page_size": page_size,
        "header_version": header_version, "name": name, "cmdline": cmdline,
    }


def page_align(n, page):
    return (n + page - 1) // page * page


def find_dtb(blob):
    """Return offset of the appended FDT inside the kernel blob, or None."""
    idx = blob.rfind(b"\xd0\x0d\xfe\xed")
    while idx > 0:
        # a real FDT header reports a total size that fits in the blob
        if idx + 8 <= len(blob):
            size = struct.unpack(">I", blob[idx + 4:idx + 8])[0]
            if 0x100 < size <= len(blob) - idx:
                return idx
        idx = blob.rfind(b"\xd0\x0d\xfe\xed", 0, idx)
    return None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("image")
    ap.add_argument("--expect-version", default=None,
                    help="substring that must appear in the kernel version banner")
    ap.add_argument("--expect-vermagic", default=None,
                    help="exact module vermagic string")
    ap.add_argument("--expect-signer", default=None,
                    help="required module signing certificate name")
    ap.add_argument("--expect-voltage", type=int, default=None,
                    help="expected battery voltage-max-design-microvolt")
    ap.add_argument("--dump-dtb", default=None)
    ap.add_argument("--no-initramfs", action="store_true",
                    help="skip the ramdisk / module scan")
    ap.add_argument("--headless", action="store_true",
                    help="require NCM and charging modules, reject display/touch modules")
    args = ap.parse_args()

    data = open(args.image, "rb").read()
    h = parse_header(data)
    page = h["page_size"]
    print("image      : %s (%d bytes)" % (args.image, len(data)))
    print("header     : v%d page=%d name=%r" % (h["header_version"], page, h["name"]))
    print("kernel     : %d bytes @ %d" % (h["kernel_size"], page))
    print("ramdisk    : %d bytes @ %d" % (h["ramdisk_size"], page + page_align(h["kernel_size"], page)))
    print("second     : %d bytes" % h["second_size"])
    print("cmdline    : %s" % h["cmdline"])
    ok = True

    k_off = page
    kernel = data[k_off:k_off + h["kernel_size"]]
    r_off = page + page_align(h["kernel_size"], page)
    ramdisk = data[r_off:r_off + h["ramdisk_size"]]

    # ---- kernel -----------------------------------------------------------
    try:
        kimg, kmember = gunzip_first_member(kernel)
        print("kernel     : gzip OK, stream %d B -> %d B Image" % (kmember, len(kimg)))
    except Exception as exc:                      # noqa: BLE001
        print("kernel     : gzip failed (%s)" % exc)
        kimg = kernel
        ok = False

    for needle in ("Linux version", "mod_unload"):
        pos = kimg.find(needle.encode())
        if pos >= 0:
            line = kimg[pos:pos + 200].split(b"\x00")[0].decode(errors="replace")
            print("  banner   : %s" % line[:160])
            break
    if args.expect_version:
        hit = args.expect_version.encode() in kimg
        print("  version  : %s (expect %r)" % ("FOUND" if hit else "MISSING", args.expect_version))
        ok = ok and hit

    # ---- appended DTB -----------------------------------------------------
    host = kernel
    dpos = find_dtb(host)
    if dpos is None:
        host = kimg
        dpos = find_dtb(host)
    if dpos is None:
        print("dtb        : not found")
        ok = False
    else:
        dtb = host[dpos:]
        size = struct.unpack(">I", dtb[4:8])[0]
        dtb = dtb[:size]
        print("dtb        : %d bytes, magic OK" % len(dtb))
        if args.dump_dtb:
            open(args.dump_dtb, "wb").write(dtb)
            print("  dumped   : %s" % args.dump_dtb)
        if args.expect_voltage is not None:
            with tempfile.NamedTemporaryFile(suffix=".dtb", delete=False) as tf:
                tf.write(dtb)
                tmp = tf.name
            try:
                dts = subprocess.run(["dtc", "-I", "dtb", "-O", "dts", tmp],
                                     capture_output=True, text=True).stdout
            finally:
                os.unlink(tmp)
            m = re.search(r"voltage-max-design-microvolt\s*=\s*<([^>]+)>", dts)
            if m:
                val = int(m.group(1).strip(), 0)
                print("  voltage  : %d uV (expect %d) %s"
                      % (val, args.expect_voltage,
                         "OK" if val == args.expect_voltage else "MISMATCH"))
                ok = ok and val == args.expect_voltage
            else:
                print("  voltage  : property not found")
                ok = False
            m = re.search(r'model\s*=\s*"([^"]+)"', dts)
            if m:
                print("  model    : %s" % m.group(1))

    # ---- ramdisk ----------------------------------------------------------
    if args.no_initramfs:
        print("\nRESULT     : %s (initramfs scan skipped)" % ("PASS" if ok else "FAIL"))
        return 0 if ok else 1

    try:
        cname, cpio_data = decompress_any(ramdisk)
        print("ramdisk    : %s OK, %d bytes of cpio" % (cname, len(cpio_data)))
    except Exception as exc:                      # noqa: BLE001
        print("ramdisk    : decompress failed (%s)" % exc)
        return 1

    tmpdir = tempfile.mkdtemp(prefix="initramfs-")
    subprocess.run(["cpio", "-idm", "--quiet"], input=cpio_data,
                   cwd=tmpdir, check=True)
    mods = []
    for root, _dirs, files in os.walk(tmpdir):
        for f in files:
            if f.endswith(".ko") or f.endswith(".ko.zst"):
                mods.append(os.path.join(root, f))
    print("modules    : %d found in initramfs" % len(mods))
    if args.headless:
        def module_name(path):
            name = os.path.basename(path).lower()
            for suffix in (".ko.zst", ".ko.xz", ".ko.gz", ".ko"):
                if name.endswith(suffix):
                    return name[:-len(suffix)]
            return name

        names = {module_name(path) for path in mods}
        required = {"qcom_smbx", "usb_f_ncm"}
        missing = sorted(required - names)
        forbidden_tokens = (
            "panel", "touchscreen", "synaptics", "goodix", "novatek", "nvt",
            "ft5", "rmi4", "edt", "backlight", "lcd", "mdss", "dsi",
            "simpledrm", "fbcon", "fbtft", "fb_sys_fops", "hid_multitouch",
        )
        forbidden = sorted(
            name for name in names
            if any(token in name for token in forbidden_tokens)
            or name == "drm_kms_helper"
            or name.startswith("drm_panel")
        )
        print("  required : %s" % (", ".join(sorted(required & names)) or "none"))
        if missing:
            print("  missing  : %s" % ", ".join(missing))
            ok = False
        if forbidden:
            print("  forbidden: %s" % ", ".join(forbidden))
            ok = False

    if mods:
        expected_vermagic = args.expect_vermagic
        if expected_vermagic is None and args.expect_version:
            expected_vermagic = (
                args.expect_version + " SMP preempt mod_unload aarch64"
            )
        first_signer = ""
        with tempfile.TemporaryDirectory(prefix="whyred-module-verify-") as verify_dir:
            module_tmp = os.path.join(verify_dir, "module.ko")
            for path in sorted(mods):
                with open(path, "rb") as module_file:
                    blob = module_file.read()
                if path.endswith(".zst"):
                    raw = subprocess.run(
                        ["zstd", "-dc", "-q"], input=blob,
                        capture_output=True, check=True,
                    ).stdout
                elif path.endswith(".xz"):
                    import lzma
                    raw = lzma.decompress(blob)
                elif path.endswith(".gz"):
                    raw = gzip.decompress(blob)
                else:
                    raw = blob
                with open(module_tmp, "wb") as module_file:
                    module_file.write(raw)

                vermagic = subprocess.run(
                    ["modinfo", "-F", "vermagic", module_tmp],
                    capture_output=True, text=True, check=True,
                ).stdout.strip()
                signer = subprocess.run(
                    ["modinfo", "-F", "signer", module_tmp],
                    capture_output=True, text=True, check=True,
                ).stdout.strip()
                sig_id = subprocess.run(
                    ["modinfo", "-F", "sig_id", module_tmp],
                    capture_output=True, text=True, check=True,
                ).stdout.strip()
                sig_hashalgo = subprocess.run(
                    ["modinfo", "-F", "sig_hashalgo", module_tmp],
                    capture_output=True, text=True, check=True,
                ).stdout.strip()

                if expected_vermagic and vermagic != expected_vermagic:
                    print("  vermagic : MISMATCH %s (%s)" % (
                        os.path.relpath(path, tmpdir), vermagic
                    ))
                    ok = False
                if not signer or not sig_id or sig_hashalgo != "sha512":
                    print("  signature: INVALID METADATA %s" % os.path.relpath(path, tmpdir))
                    ok = False
                if args.expect_signer and signer != args.expect_signer:
                    print("  signer   : MISMATCH %s (%s)" % (
                        os.path.relpath(path, tmpdir), signer
                    ))
                    ok = False
                if not first_signer:
                    first_signer = signer
                elif signer != first_signer:
                    print("  signer   : MISMATCH %s" % os.path.relpath(path, tmpdir))
                    ok = False
        print("  signed   : %d module(s), signer=%s, hash=sha512" % (
            len(mods), first_signer or "missing"
        ))
    else:
        print("  modules  : none found")
        if args.headless:
            ok = False

    shutil.rmtree(tmpdir, ignore_errors=True)
    print("\nRESULT     : %s" % ("PASS" if ok else "FAIL"))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
