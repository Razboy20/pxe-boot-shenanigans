{
  description = "NixOS PXE netboot recovery system";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-25.11";
  };

  outputs = { self, nixpkgs }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};

      recoverySystem = nixpkgs.lib.nixosSystem {
        inherit system;
        modules = [ ./modules/recovery.nix ];
      };

      config = recoverySystem.config;
    in
    {
      nixosConfigurations.recovery = recoverySystem;

      packages.${system} = let
        netboot = pkgs.runCommand "netboot-artifacts" { } ''
          mkdir -p $out
          cp ${config.system.build.kernel}/${config.system.boot.loader.kernelFile} $out/bzImage
          cp ${config.system.build.netbootRamdisk}/initrd $out/initrd
          echo "init=${config.system.build.toplevel}/init loglevel=4" > $out/cmdline
        '';
      in {
        inherit netboot;
        default = netboot;
      };
    };
}
