# Xiaomi Redmi Note 5 Pro (whyred) — Nura headless
Build a headless Nura/postmarketOS image for the Xiaomi Redmi Note 5 Pro (\x60whyred\x60), tracking Nura edge instead of carrying a private kernel fork.
## Build policy
- **Upstream:** Nura edge (rolling). Its pmaports branch is \x60main\x60; this is a repository branch name, not the device support category.
- **Device source of truth:** Nura's \x60device-xiaomi-whyred\x60 package and its declared dependencies.
- **Kernel stack:** Nura supplies the kernel package, DTB, modules, initramfs, firmware and boot-image generation. No separate kernel artifact, manual module injection, custom boot-image packer, local kernel patch or fixed kernel version is used.
- **System:** \x60ui=none\x60, \x60systemd\x60, SSH, NetworkManager, Wi-Fi tools and BlueZ. No graphical desktop is installed.
- **Headless hardware overlay:** before building, the workflow applies a guarded temporary overlay to the live Nura pmaports checkout. It selects an existing Whyred panel DTB (\x60tianma\x60 by default; \x60shenchao\x60 set panel_variant=shenchao in .github/build-trigger to choose Shenchao), removes the panel and RMI4 touchscreen modules from initramfs, and blacklists those modular drivers in the rootfs. The physical panel is not detected; the choice selects the panel-specific DTB node while retaining the shared Whyred board description. The kernel remains the upstream Nura kernel package.
- **USB:** Whyred's Nura device port documents SSH over USB as working. The image includes the Nura initramfs NCM gadget/DHCP path, the aarch64 developer-mode usb-signaller profile, and systemd handover for usb-signaller plus unudhcpd. The workflow checks the gadget function, required kernel/initramfs modules, developer profile, service units and enabled services.
- **LTE:** intentionally excluded from the baseline until the modem stack is verified end-to-end.
- **Reproducibility:** every artifact records the exact pmbootstrap commit, pmaports commit and installed device/kernel package versions.
Nura edge is rolling and receives newer packages faster, but has less release testing than stable. A successful build is not proof that a new upstream kernel boots on physical hardware. Keep this risk in mind before upgrading an installed phone.
## Official references
- [Nura Whyred device wiki](https://wiki.nura.eco/wiki/Xiaomi_Redmi_Note_5_Pro_(xiaomi-whyred))
- [Nura device package](https://pkgs.nura.eco/package/main/postmarketos/aarch64/device-xiaomi-whyred)
- [Nura package contents](https://pkgs.nura.eco/contents?arch=aarch64&branch=main&name=device-xiaomi-whyred&repo=postmarketos)
- [Nura device categorization](https://docs.nura.eco/pmaports/main/packaging/device-categorization.html)
- [Nura release channels](https://docs.nura.eco/pmaports/main/releases.html)
- [Nura pmbootstrap documentation](https://docs.nura.eco/pmbootstrap/main/)
The package page's **Branch: main** means it is built from the edge pmaports branch. It does not by itself mean the device belongs to Nura's \x60main\x60 support category. The workflow records the actual category directory found in the checked-out Nura source.
## Build
1. Add a strong, unique repository Actions secret named \x60WHYRED_INITIAL_PASSWORD\x60.
2. To deliberately start a build without touching `main`, create or edit `.github/build-trigger` on `feature/headless-firmware` and commit it. Only changes to that path trigger the expensive build.
3. To choose a DTB variant, add exactly one line `panel_variant=tianma` or `panel_variant=shenchao` to `.github/build-trigger`. If absent, the build defaults to Tianma. This is a build-time DTB choice, not physical-panel detection.
4. The workflow's `workflow_dispatch` event cannot be relied on while this workflow exists only on the feature branch; GitHub requires the workflow file on the default branch for that event.
5. Download the artifact named \x60whyred-nura-edge-headless-<commit>\x60.
The build uses the current Nura pmbootstrap and current Nura edge pmaports at run time. It does not embed a personal SSH public key. The repository secret WHYRED_INITIAL_PASSWORD sets the giebux account password. If it is absent, the workflow deliberately uses the requested bootstrap fallback password 1234; change it immediately after you establish a trusted access path. Protect the artifact because it contains the corresponding password hash.
The workflow builds a local \x60device-xiaomi-whyred\x60 overlay package with an incremented local package release, verifies its source checksums, and asserts that this exact package version is installed in the rootfs. It does not rebuild the kernel. Both \x60pmbootstrap init\x60 and \x60pmbootstrap install\x60 avoid global \x60-y\x60 because that flag automatically answers yes to every prompt, including prompts to rebuild outdated packages. Blank answers preserve the default no; the workflow also asserts \x60build_pkgs_on_install=False\x60. The device package is built explicitly with \x60pmbootstrap build -i\x60 (ignore dependencies), then used as a local package.

The workflow uses [Wiladulh/github-actions-library](https://github.com/Wiladulh/github-actions-library)'s universal cache only for source downloads. A cache miss must not affect correctness.
## First-boot expectations
- SSH user: \x60giebux\x60
- USB network server address: `172.16.42.1` (Nura initramfs default).
- From a Linux host, connect with `ssh giebux@172.16.42.1`. The developer profile keeps USB networking enabled after the initramfs-to-userspace handover.
- NetworkManager and Bluetooth services are enabled.
- No GUI is installed. The panel and RMI4 touchscreen modules are excluded from initramfs and blacklisted for automatic loading in the rootfs. Their code remains in the official Nura kernel package; it is not removed from the kernel build.
Build-time checks verify the Nura USB gadget and userspace handover configuration. They cannot prove physical USB enumeration or a successful SSH session on this exact handset; those require a hardware test before treating the image as production-ready.
## Flashing safety
**Do not flash an artifact merely because the GitHub workflow is green.** Before flashing, independently verify:
- boot image format and compatibility with the device's current bootloader;
- actual partition names, sizes, slot layout and current anti-rollback state;
- rootfs installation target and whether userdata will be erased;
- recovery route and a known-good backup;
- first boot, USB networking, SSH, Wi-Fi, Bluetooth, thermal and power behavior on hardware.
No flash command or hardware-success claim is provided until those checks are completed. A rootfs image written to userdata can erase all existing user data.
## Project status
This repository is a build definition, not an official Nura device port. The build artifact is not hardware-validated unless a test report explicitly says so. Unsupported or unverified functionality—especially LTE, audio and camera—must not be described as working.