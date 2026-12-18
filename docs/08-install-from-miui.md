# Build and install status for Whyred

This document replaces the previous custom-kernel installation procedure. Do not follow old instructions that refer to the private \x607.0.14-sdm660\x60 kernel artifact, Landlock patches, custom charge-voltage patches, manual module injection or custom boot-image packing.

## 1. Build the Nura image

The supported build path is GitHub Actions:

1. Set the optional repository Actions secret WHYRED_INITIAL_PASSWORD to a strong unique password. If it is absent, the workflow uses the requested temporary fallback password 1234.
2. Select **Actions → Build Whyred headless image from Nura**.
3. Run the workflow on \x60feature/headless-firmware\x60.
4. Download the \x60whyred-nura-edge-headless-<commit>\x60 artifact.

The workflow uses current Nura pmbootstrap and the current Nura edge pmaports branch. It configures:

| Setting | Value |
|---|---|
| Device | \x60xiaomi-whyred\x60 |
| Channel | Nura edge |
| UI | \x60none\x60 |
| Service manager | \x60systemd\x60 |
| User | \x60giebux\x60 |
| Timezone | \x60Asia/Jakarta\x60 |
| Network | NetworkManager and Nura USB gadget networking |
| SSH | Enabled; password from secret or temporary fallback 1234 |
| LTE | Not enabled in the baseline |

Nura's \x60pmbootstrap install\x60 supports SSH daemon setup by default and has an explicit \x60--no-sshd\x60 option to disable it. Public SSH keys can be copied through pmbootstrap's \x60ssh_keys\x60 setting; this generic image does not embed a personal public key.

References:
- <https://docs.nura.eco/pmbootstrap/main/usage.html>
- <https://docs.nura.eco/pmbootstrap/main/ssh-keys.html>
- <https://docs.nura.eco/pmaports/main/releases.html>

## 2. Expected headless access

Nura's standard postmarketOS USB network address is \x60172.16.42.1\x60. From a Linux host:

~~~sh
ping -c 3 172.16.42.1
ssh giebux@172.16.42.1
~~~

Use the repository secret password. If it was not set, the workflow intentionally uses the requested initial fallback password `1234`. Change the password immediately after the first login. After login, configure Wi-Fi with:

~~~sh
nmtui
~~~

or use \x60nmcli\x60.

Do not assume USB networking or SSH is functional until tested on the phone. The workflow checks the upstream deviceinfo USB network function, optional UDC and host MAC, kernel module list, installed module file and initramfs module list. It checks the kernel configuration for USB Gadget, ConfigFS NCM, DWC3 and the Qualcomm DWC3 glue driver, and checks the selected kernel source DTS for an enabled USB controller with `dr_mode = "peripheral"`. The latter means this configuration uses the USB-C port as a device/gadget; it does not provide USB host/OTG operation. The workflow also runs Nura's `pmbootstrap kconfig check --arch aarch64 --file <kernel-config> --categories nftables` before installation. The rootfs checks that the nftables service is enabled, loads `/etc/nftables.d`, and retains Nura's USB DHCP, USB-interface and SSH allow rules. The SSH checks reject a restrictive `ListenAddress` or disabled password authentication. The build archives the relevant systemd units and firewall files for inspection. These are static checks only: they do not prove USB enumeration, DHCP lease assignment, service handover, sshd startup or a live SSH connection; those still require a physical first-boot test.

## 3. Before any flash

The phone's current Fastboot response reported `anti: 4`. This is the rollback index reported by the device bootloader; it is not proof that a separately built `boot.img` has a compatible rollback index or is accepted by this bootloader. The Android boot header version 0 image format used by the current build does not expose that device rollback value. Do not infer flash safety from `anti: 4`, a successful CI build, or a matching checksum.

No flash sequence is approved by this document yet. First verify the actual Whyred partition table and the current Nura deviceinfo/boot-deploy behavior. Nura explicitly warns that enabling automatic kernel flashing on Android devices can brick a device if the target partition is wrong:

<https://docs.nura.eco/pmaports/main/packaging/device-packages/deviceinfo-reference.html>

Before writing anything, collect read-only information from the phone:

~~~sh
fastboot getvar unlocked
fastboot getvar current-slot
fastboot getvar anti
fastboot getvar max-download-size
fastboot getvar all
~~~

Back up the original boot and relevant device partitions. Do not erase or write userdata, boot, vbmeta, modem, persist, EFS or other partitions until the exact layout and installation procedure have been independently checked.

## 4. What is not included

- No custom kernel or custom DTB.
- No custom charging-voltage or charge-limit patch.
- No manual module injection.
- No private SSH key.
- No LTE/WWAN stack in the baseline.
- No claim of working audio, camera or hardware acceleration without device testing.

The Nura package remains the source of truth for kernel, device tree, modules and firmware. A successful image build is not equivalent to a successful boot on hardware.
