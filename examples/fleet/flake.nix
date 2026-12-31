{
  description = "Computers that start with Mistral: installed with nixos-anywhere, updated with Colmena";

  inputs = {
    mistral.url = "path:../.."; # where you keep Mistral
    nixpkgs.follows = "mistral/nixpkgs";
    disko.url = "github:nix-community/disko";
    disko.inputs.nixpkgs.follows = "nixpkgs";
  };

  outputs = { self, nixpkgs, mistral, disko, ... }:
    let
      pkgs = nixpkgs.legacyPackages.x86_64-linux;
    in
    {
      colmenaHive = pkgs.colmena.makeHive {
        meta.nixpkgs = pkgs;

        # Every computer.
        defaults = { name, lib, ... }: {
          imports = [
            disko.nixosModules.disko
            mistral.nixosModules.default
          ];
          networking.hostName = name;
          boot.loader.mistral = {
            enable = true;
            secureBoot.keyFile = "/var/lib/sbctl/keys/db/db.key";
            secureBoot.certFile = "/var/lib/sbctl/keys/db/db.pem";
            autoStart = 10; # seconds, once unlocked
            ssh.authorizedKeys = [ "ssh-ed25519 YOUR KEY" ]; # ssh -p 2222 unlock@ADDRESS
          };
          boot.loader.efi.canTouchEfiVariables = lib.mkDefault true;
          services.openssh.enable = true;
          users.users.root.openssh.authorizedKeys.keys = [ "ssh-ed25519 YOUR KEY" ];
          system.stateVersion = "26.11";
        };

        # One computer. `trustedKeys` is what `nix run .#keys -- keys/atlas` printed.
        atlas = {
          deployment.targetHost = "atlas.example.org";
          networking.hostId = "8425e349"; # any 8 hex digits, different for each
          boot.loader.mistral = {
            gpu = "amd";
            trustedKeys = [ "FINGERPRINT" ];
            installTo = [ "/boot" "/boot2" ]; # where disks.nix mounts the EFI partitions
          };
          disko.devices = import ./disks.nix; # these disks are erased when installing
        };
      };

      # The same computers, for nixos-anywhere and nixos-rebuild.
      nixosConfigurations = self.colmenaHive.nodes;

      packages.x86_64-linux.keys = mistral.packages.x86_64-linux.keys;
      devShells.x86_64-linux.default = pkgs.mkShell { packages = [ pkgs.colmena pkgs.nixos-anywhere ]; };
    };
}
