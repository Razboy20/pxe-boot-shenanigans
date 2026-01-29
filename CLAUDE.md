# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What This Is

A NixOS PXE netboot recovery system. Builds a minimal NixOS image locally via Nix flakes, deploys it to a remote Linux Docker host, and serves it over UEFI PXE using Pixiecore in ProxyDHCP mode. The target machine PXE boots into a recovery environment accessible via SSH.

## Architecture

**Local (macOS):** Nix flake config lives here but cannot natively build x86_64-linux. `deploy.sh` ships the flake to the remote and builds inside a `nixos/nix` Docker container.

**Remote (Linux Docker host):** Runs two containers — one ephemeral `nixos/nix` for building (with a persistent `nix-store` volume for caching), one `pixiecore/pixiecore` with `--net=host` for PXE serving.

**Flow:** `flake.nix` evaluates `modules/recovery.nix` → produces `packages.x86_64-linux.netboot` (bzImage + initrd + cmdline) → `deploy.sh` rsyncs, builds remotely, launches Pixiecore.

## Key Files

- `flake.nix` — Flake pinned to `nixos-25.11`. The `netboot` package bundles kernel, initrd, and a `cmdline` file with the baked `init=` store path.
- `modules/recovery.nix` — NixOS module importing `netboot-minimal.nix`. Configures DHCP, key-only SSH for root, and recovery tooling.
- `scripts/deploy.sh` — Orchestration script. Takes `user@remote-host` as sole argument.

## Commands

```bash
# Lock/update flake inputs (run locally)
nix flake lock
nix flake update

# Deploy to remote host (builds + serves)
./scripts/deploy.sh user@remote-host

# Verify flake evaluation (local, will fail on non-Linux but checks syntax/inputs)
nix flake check
```

## Nix Notes

- The flake targets `x86_64-linux` only. `nix flake check` on macOS will warn about missing system eval — this is expected.
- The `cmdline` file is auto-generated with the correct `init=` store path, avoiding manual `readlink -f` steps.
- Root's SSH authorized key is hardcoded in `modules/recovery.nix` from the 1Password SSH agent (`ssh-add -L`).
