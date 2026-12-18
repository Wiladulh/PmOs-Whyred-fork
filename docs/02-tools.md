# Build tools and upstream sources

The headless image is built with Nura's own package recipes and binary repositories. This project does not build or replace the Whyred kernel independently.

## Build environment

The GitHub Actions workflow uses Ubuntu 24.04 and installs the host utilities required by the current Nura pmbootstrap. The runner installs pmbootstrap directly from the official Git repository:

~~~sh
git clone --depth=1 https://gitlab.nura.eco/nura/pmbootstrap.git
pmbootstrap --version
git rev-parse HEAD
~~~

The exact pmbootstrap version and commit are recorded in the firmware manifest.

## Channel policy

- Use **Nura edge** as the rolling update channel.
- Nura maps edge to pmaports branch \x60main\x60.
- Do not mix stable-release package repositories with edge.
- Record the exact pmaports commit used for each build.
- The workflow deliberately avoids caching the pmaports Git checkout. It caches only source downloads, with package checksums still verified by Nura's build/install process.

Nura documents edge as a rolling channel with newer packages and less testing than stable: <https://docs.nura.eco/pmaports/main/releases.html>.

## Device components

The official \x60device-xiaomi-whyred\x60 package declares the kernel, Qualcomm SoC support, firmware and device-specific dependencies. The build must not pin a private kernel version or copy modules from a separately built artifact.

- Device package: <https://pkgs.nura.eco/package/main/postmarketos/aarch64/device-xiaomi-whyred>
- Device package contents: <https://pkgs.nura.eco/contents?arch=aarch64&branch=main&name=device-xiaomi-whyred&repo=postmarketos>
- Deviceinfo reference: <https://docs.nura.eco/pmaports/main/packaging/device-packages/deviceinfo-reference.html>
- Kernel package policy: <https://docs.nura.eco/pmaports/main/packaging/kernel-packages/kernel-versions.html>

The package page's branch label is not the device support category. The workflow detects the device's category directory from the checked-out Nura pmaports source and records it in the manifest.

## GitHub Actions cache

The workflow uses:

~~~yaml
uses: Wiladulh/github-actions-library/actions/universal@v1
~~~

Only Nura source-download files are cached. Package integrity checks and installation remain active. Secrets, passwords, SSH private keys and finished firmware images are never cached.
