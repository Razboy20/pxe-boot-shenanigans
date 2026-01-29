Zero-touch NixOS recovery over UEFI PXE on a RouterOS LAN (Pixiecore-in-Docker)

This document is a consolidated, implementation-ready plan for booting a headless NixOS recovery environment via UEFI PXE and taking control over SSH, with no physical interaction beyond the target machine already being configured to PXE-boot IPv4.

Assumptions:
	•	Router is MikroTik RouterOS (acts as normal DHCP server).
	•	You have a separate LAN host (same L2/subnet) that can run Docker.
	•	You can build the NixOS recovery artifacts elsewhere and upload them to the Docker host.
	•	Target is UEFI PXE client.
	•	You know target machine MAC address.
	•	Goal: boot a recovery image and SSH in immediately.

⸻

High-level approach
	1.	Build a custom NixOS netboot image that:
	•	brings up networking via DHCP,
	•	runs sshd automatically,
	•	includes your SSH public key in root’s authorized_keys,
	•	includes basic storage tooling.
	2.	Copy the netboot artifacts (bzImage + initrd) to the Docker host.
	3.	Run Pixiecore in Docker with --net=host in ProxyDHCP mode (so it coexists with RouterOS DHCP).
	4.	Reboot / power-cycle target so it PXE boots. The target should:
	•	obtain its IP lease from RouterOS DHCP,
	•	receive PXE boot info from Pixiecore (ProxyDHCP),
	•	download boot components and boot into the recovery environment,
	•	allow ssh root@<leased-ip> via your key.
	5.	Use SSH to mount the installed system, nixos-enter, repair, rebuild, reinstall bootloader, etc.

⸻

Phase 0 — RouterOS preparation (avoid conflicts)

IMPORTANT: do not simultaneously force PXE from RouterOS while using Pixiecore ProxyDHCP

Pixiecore’s ProxyDHCP is intended to supply PXE boot info while “real DHCP” supplies the IP lease. If RouterOS is also handing out next-server/bootfile for the target, you can get conflicts.

Action
	•	If you previously configured PXE via RouterOS DHCP options (boot-file-name / next-server / option 66/67) for the target MAC, temporarily remove/disable those PXE-specific options while Pixiecore is running.

Keep RouterOS DHCP otherwise unchanged.

⸻

Phase 1 — Build the NixOS netboot recovery artifacts (remote build)

You will create a NixOS config that imports the netboot-minimal module and enables SSH with your key.

1.1 system.nix (recovery netboot)

Create system.nix like:

{ config, pkgs, lib, modulesPath, ... }:
{
  imports = [
    (modulesPath + "/installer/netboot/netboot-minimal.nix")
  ];

  # Network (DHCP)
  networking.useDHCP = true;

  # SSH access
  services.openssh.enable = true;
  services.openssh.settings = {
    PasswordAuthentication = false;
    KbdInteractiveAuthentication = false;
    PermitRootLogin = "prohibit-password";
  };

  users.users.root.openssh.authorizedKeys.keys = [
    "ssh-ed25519 AAAA...YOUR_PUBLIC_KEY..."
  ];

  # Useful tooling
  environment.systemPackages = with pkgs; [
    vim tmux git
    lsof pciutils usbutils
    smartmontools
    cryptsetup
    btrfs-progs e2fsprogs xfsprogs
    mdadm lvm2
  ];

  # Optional: if you want predictable host key behavior, you can pre-provide host keys
  # but for a one-off recovery it's acceptable to use ephemeral host keys.

  system.stateVersion = lib.mkDefault "25.05";
}

1.2 Build netboot artifacts

From a Nix-enabled build machine:

nix-build '<nixpkgs/nixos>' -A config.system.build.netboot -I nixos-config=./system.nix

This produces a result/ directory containing at least:
	•	bzImage
	•	initrd
	•	sometimes a sample netboot.ipxe (depends on build path/module version)

Copy out bzImage and initrd for Pixiecore.

1.3 Record the correct kernel cmdline init= path (critical)

Pixiecore needs a kernel cmdline including the correct init path from the same build.

Run:

readlink -f result

You’ll get a store path like:
/nix/store/<hash>-nixos-system-nixos-...

The init is usually:
/nix/store/<hash>-nixos-system-.../init

You will pass:

--cmdline "init=/nix/store/<hash>-nixos-system-.../init loglevel=4"

If you get this wrong, the kernel may boot but fail to transition.

⸻

Phase 2 — Upload artifacts to the Docker host

On the Docker host (LAN machine), place artifacts somewhere like:

sudo mkdir -p /srv/nixos-netboot
# Upload/copy:
#   bzImage -> /srv/nixos-netboot/bzImage
#   initrd  -> /srv/nixos-netboot/initrd

Ensure the files are readable:

ls -lh /srv/nixos-netboot


⸻

Phase 3 — Run Pixiecore in Docker (UEFI PXE + ProxyDHCP)

3.1 Network requirements

Pixiecore must see the broadcast domain and respond to PXE-related packets. In Docker, this means:
	•	Run with host networking: --net=host
	•	Ensure host firewall allows relevant ports.

3.2 Ports to allow on Docker host firewall

At minimum allow:
	•	UDP 67 (DHCP-related)
	•	UDP 69 (TFTP)
	•	UDP 4011 (ProxyDHCP / PXE)
	•	TCP status port (optional; pick one)

Example (UFW):

sudo ufw allow 67/udp
sudo ufw allow 69/udp
sudo ufw allow 4011/udp
sudo ufw allow 64172/tcp

If not using UFW, add equivalent nftables/iptables rules.

3.3 Run Pixiecore container

Use a Pixiecore image. Common: pixiecore/pixiecore.

Template command:

sudo docker run --rm --net=host \
  -v /srv/nixos-netboot:/image:ro \
  pixiecore/pixiecore \
  boot /image/bzImage /image/initrd \
  --cmdline "init=/nix/store/<hash>-nixos-system-.../init loglevel=4" \
  --debug \
  --dhcp-no-bind \
  --status-port 64172

Notes:
	•	--dhcp-no-bind is typically used so Pixiecore does not try to become the primary DHCP server.
	•	--debug is helpful while validating behavior.
	•	Keep this running while the target PXE boots.

3.4 Validate Pixiecore is listening

On the Docker host:

sudo ss -lunp | egrep ':(67|69|4011)\b'
sudo ss -ltnp | egrep ':(64172)\b'

You should see listeners on these ports bound to the host.

⸻

Phase 4 — Boot the target + SSH in
	1.	Reboot target machine so it enters UEFI PXE over IPv4.
	2.	Watch RouterOS DHCP leases:
	•	Find the lease for target MAC
	•	Note the IP address (or pin a lease beforehand)
	3.	SSH in:

ssh root@<TARGET_IP>

If you embedded your SSH key in system.nix, it should accept key auth immediately.

⸻

Phase 5 — Recovery workflow once inside

5.1 Inspect storage

lsblk -f
blkid
dmesg | tail -200

5.2 Mount installed system

Example (adjust devices):

mkdir -p /mnt
mount /dev/disk/by-label/nixos /mnt
mkdir -p /mnt/boot
mount /dev/disk/by-label/boot /mnt/boot || true

Encrypted root example:

cryptsetup open /dev/nvme0n1p2 cryptroot
mount /dev/mapper/cryptroot /mnt
mount /dev/nvme0n1p1 /mnt/boot

LVM example:

vgscan
vgchange -ay
mount /dev/vg0/root /mnt

5.3 Enter the installed system and rebuild

nixos-enter --root /mnt
nixos-rebuild boot

If the bootloader/EFI setup is broken, reinstall as needed (varies by config: systemd-boot vs GRUB, etc).

5.4 Optional: roll back to a previous generation

Inside chroot:

nix-env -p /nix/var/nix/profiles/system --list-generations
nix-env -p /nix/var/nix/profiles/system --switch-generation <N>
nixos-rebuild boot

5.5 Reboot

Exit and reboot. Then disable Pixiecore to avoid re-netboot:

reboot


⸻

Phase 6 — Make future remote recovery easy (initrd SSH on the installed system)

Once you regain control, consider enabling SSH in initrd so you can recover even when stage-2 fails.

Add to installed configuration:

boot.initrd.network.enable = true;
boot.initrd.network.ssh = {
  enable = true;
  port = 2222;
  authorizedKeys = [ "ssh-ed25519 AAAA...YOUR_PUBLIC_KEY..." ];
  hostKeys = [ "/etc/secrets/initrd/ssh_host_ed25519_key" ];
};

Store the host key securely and rebuild. This gives you a “pre-root-mount” SSH entry point.

⸻

Troubleshooting checklist

A) Target does not PXE boot / never contacts Pixiecore
	•	Confirm target is actually attempting UEFI PXE IPv4.
	•	Ensure Docker host is in same L2 broadcast domain.
	•	Ensure host firewall isn’t blocking UDP 4011/67/69.
	•	Ensure RouterOS DHCP is working normally.

B) Target gets IP but never downloads boot files
	•	Conflicting PXE options: ensure RouterOS isn’t also specifying bootfile/next-server.
	•	Check Pixiecore logs (--debug should show DHCP/PXE interactions).
	•	Confirm Pixiecore is listening on UDP 4011 and 69.

C) Kernel boots then fails early
	•	Almost always a wrong --cmdline init=... path.
	•	Ensure the init= path matches the same build that produced bzImage/initrd.

D) SSH doesn’t come up
	•	Ensure services.openssh.enable = true; is in the netboot config.
	•	Ensure your root authorized key is present in the image.
	•	Confirm target got an IP and is reachable (ping).
	•	Check journalctl -u sshd once you have console logs (not possible headless, so rely on image config correctness).

⸻

If Pixiecore is unreliable: fallback (dnsmasq proxyDHCP + iPXE.efi + HTTP)

Some UEFI PXE stacks are finicky. A robust alternative is:
	1.	RouterOS still provides normal DHCP lease.
	2.	A LAN host provides proxyDHCP + TFTP to deliver ipxe.efi.
	3.	iPXE then loads kernel/initrd over HTTP and boots.

This is more moving parts but extremely compatible. (Implement only if Pixiecore fails.)

⸻

Implementation notes for Claude Code

What Claude should implement / produce:
	1.	A build script or instructions to generate netboot artifacts from system.nix:
	•	emit bzImage, initrd, and capture the init= store path.
	2.	A packaging step to copy artifacts to /srv/nixos-netboot on the Docker host.
	3.	A Docker run unit (or compose) for pixiecore with:
	•	network_mode: host
	•	read-only volume mount of /srv/nixos-netboot
	•	command including correct --cmdline init=...
	4.	Host firewall rules validation (print required ports and a check via ss).
	5.	RouterOS guidance reminder: remove lease PXE directives if they were set.
	6.	A short operator runbook:
	•	start pixiecore
	•	reboot target
	•	find lease IP in RouterOS
	•	SSH in
	•	mount + nixos-enter + nixos-rebuild boot
	•	stop pixiecore after success

Placeholders to keep:
	•	<hash>-nixos-system-... init store path
	•	YOUR_PUBLIC_KEY
	•	TARGET_MAC
	•	TARGET_IP

That’s everything needed to implement the full remote recovery boot flow end-to-end.