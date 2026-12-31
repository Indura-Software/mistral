{
  description = "Mistral: a boot menu and rescue environment for NixOS on ZFS, signed for Secure Boot";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";

  outputs =
    { self, nixpkgs }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
      parts = import ./nix/packages.nix { inherit pkgs; };
      mkImage = import ./nix/image { inherit nixpkgs system parts; };
      tests = import ./tests { inherit nixpkgs pkgs self mkImage parts; };
    in
    {
      # mkImage { gpu = "amd"; trustedKeys = [ "..." ]; rescuePasswordHash = "..."; }
      lib.mkImage = mkImage;

      nixosModules.default = import ./nix/host { inherit mkImage parts; };

      packages.${system} = {
        inherit (parts) core view ui stub;
        inherit (parts) keys;
        default = parts.core;
        # USB sticks, to try the menu on other hardware. See docs/HARDWARE.md.
        inherit (tests.sticks) usb-amd usb-intel usb-nvidia usb-none;
      };

      checks.${system} = tests.checks;
      legacyPackages.${system}.tests = tests;

      devShells.${system}.default = pkgs.mkShell {
        packages = with pkgs; [ cargo rustc clippy rustfmt nodejs pkg-config ];
        buildInputs = with pkgs; [ webkitgtk_6_0 gtk4 libsoup_3 ];
      };
    };
}
