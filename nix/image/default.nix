# Builds mistral.efi. It is unsigned: only the computer it is for has the Secure Boot
# key, and signs it when it installs it (nix/host). Takes the options in
# ../options.nix, and `modules` for anything else.
{ nixpkgs, system, parts }:
{ modules ? [ ], ... }@options:
let
  eval = nixpkgs.lib.nixosSystem {
    inherit system;
    specialArgs = { inherit parts; };
    modules = [
      ./image.nix
      ./kernel.nix
      ./drivers.nix
      ./session.nix
      ./network.nix
      ./start.nix
      ./trim.nix
      ./hardening.nix
      ./gpu.nix
      ./graphics.nix
      ./splash.nix
      ./unlock-keys.nix
      ./ssh.nix
      ./network-unlock.nix
      ./wifi.nix
      { mistral = removeAttrs options [ "modules" ]; }
    ] ++ modules;
  };
in
eval.config.system.build.mistral // { inherit (eval) config; }
