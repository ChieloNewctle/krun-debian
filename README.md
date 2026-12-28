# krun-debian

[![License](https://img.shields.io/badge/license-MIT-informational.svg)](#license)
[![Build status](https://github.com/ChieloNewctle/krun-debian/actions/workflows/build-deb.yml/badge.svg)](https://github.com/ChieloNewctle/krun-debian/actions)

The `krun-chielo` Debian package registers two Podman runtimes sharing one
[crun](https://github.com/containers/crun) binary under `/opt/krun-chielo`.

## Install

```bash
curl https://apt.fury.io/chielo/gpg.key | sudo gpg --dearmor -o /etc/apt/keyrings/fury-chielo.gpg
sudo tee /etc/apt/sources.list.d/fury-chielo.sources > /dev/null <<EOF
Types: deb
URIs: https://apt.fury.io/chielo/
Suites: /
Signed-By: /etc/apt/keyrings/fury-chielo.gpg
EOF
sudo apt update
sudo apt install krun-chielo
```

## Usage

```bash
# Native container
podman run --rm --runtime crun-chielo docker.io/library/debian:trixie-slim uname -r

# KVM microVM
podman run --rm --runtime krun-chielo docker.io/library/debian:trixie-slim uname -r
```

`krun-chielo` needs read/write access to `/dev/kvm` and a private mount
namespace. Use `--userns=keep-id` for your host UID with rootless Podman.
It supports `podman exec` (including `-it`) and forwards common signals to
the guest. Use `crun-chielo` if you need OCI capabilities or
`noNewPrivileges` enforced on the executed process inside the container.

## Build

Run `apt-get update && ./deb.sh` in the Rust container pinned in [CI](.github/workflows/build-deb.yml).

## License

Packaging scripts are [MIT](LICENSE). The [crun patch](patches/crun-libkrun-2.patch)
is LGPL-2.1-or-later. See [deb.sh](deb.sh) for bundled component licenses.
