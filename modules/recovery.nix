{
  pkgs,
  lib,
  modulesPath,
  ...
}:

{
  imports = [
    (modulesPath + "/installer/netboot/netboot-minimal.nix")
  ];

  networking.useDHCP = lib.mkForce true;

  services.openssh = {
    enable = true;
    settings = {
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
      PermitRootLogin = "prohibit-password";
    };
  };

  users.users.root.openssh.authorizedKeys.keys = [
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAII3Qw1q2KG7W0/AKvHwRmlqS3YJsVd2Gc3RMSprOqbO0"
  ];

  environment.systemPackages = with pkgs; [
    vim
    helix
    tmux
    git
    lsof
    pciutils
    usbutils
    smartmontools
    cryptsetup
    btrfs-progs
    e2fsprogs
    xfsprogs
    mdadm
    lvm2
    nixos-install-tools
  ];

  system.stateVersion = lib.mkDefault "25.11";
}
