# PXE Boot Shenanigans

A NixOS PXE netboot recovery system for when your machine has forgotten how to be a machine.

Builds a minimal NixOS image via Nix flakes, ships it to a remote Docker host, and serves it over UEFI PXE with [Pixiecore](https://github.com/danderson/netboot/tree/master/pixiecore). The target boots into a recovery environment you can SSH directly and immediately into. (Boots surprisingly quickly too!)

## Requirements

- **Local:** macOS with Docker Desktop (Rosetta x86_64 emulation)
- **Remote:** A Linux host with Docker and local network access to the target machine
- **Target:** A machine that supports UEFI PXE boot

## How It Works

```
macOS (you are here)
  │
  │  deploy.sh rsyncs flake, builds in Docker (Rosetta x86_64)
  ▼
Linux Docker Host (tested on Synology DSM 7)
  ├── nixos/nix container → builds bzImage + initrd
  └── pixiecore container → serves boot artifacts via PXE
          │
          │  UEFI PXE boot over LAN
          ▼
      Dead Machine → now a NixOS recovery environment with SSH
```

## Usage

```bash
./scripts/deploy.sh user@remote-host
```

## Notes

This was written as a one-off solution for my current infrastructure. It's decently opinionated, so don't expect much from it. Maybe I'll (or future Claude) will get around to implementing the TODOS one day.

## Advice

When you install NixOS on a machine, leave more than 100mb for it's boot partition. Ask me how I know...
