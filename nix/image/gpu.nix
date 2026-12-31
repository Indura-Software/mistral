# The display driver. One per image, because each brings a lot of firmware that would
# be read at every start. graphics.nix has what draws with it.
{ config, lib, pkgs, ... }:
let
  cfg = config.mistral;
  nvidia = config.boot.kernelPackages.nvidiaPackages.production;
  firmware = dirs: pkgs.runCommand "mistral-firmware" { } ''
    for d in ${toString dirs}; do
      mkdir -p $out/lib/firmware/$(dirname $d)
      cp -r ${pkgs.linux-firmware}/lib/firmware/$d $out/lib/firmware/$d
    done
  '';
  drivers = {
    amd = {
      modules = [ "amdgpu" ];
      firmware = [ (firmware [ "amdgpu" ]) ];
    };
    intel = {
      modules = [ "i915" "xe" ];
      firmware = [ (firmware [ "i915" "xe" ]) ];
    };
    # The open kernel modules: Turing (GTX 16 / RTX 20) and newer.
    nvidia = {
      modules = [ "nvidia_drm" "nvidia_modeset" "nvidia" ];
      packages = [ nvidia.open ];
      firmware = [ nvidia.firmware ];
      options = "options nvidia_drm modeset=1 fbdev=1";
    };
    # Linux goes on with the screen as the firmware left it. With no driver to unload,
    # the system started from the menu can do the same until it has loaded its own.
    none = {
      modules = [ ];
      firmware = [ ];
    };
    # Virtual machines and tests.
    virtio = {
      modules = [ "virtio_gpu" ];
      firmware = [ ];
    };
  };
  driver = drivers.${cfg.gpu};
in
{
  config = {
    nixpkgs.config.allowUnfreePredicate = p: cfg.gpu == "nvidia" && lib.hasPrefix "nvidia" (lib.getName p);
    mistral.gpuModules = driver.modules;
    mistral.modules = driver.modules;
    mistral.earlyModules = driver.modules;
    boot.extraModulePackages = driver.packages or [ ];
    # They would take the card before NVIDIA's own driver does.
    boot.blacklistedKernelModules = [ "nouveau" "nova_core" ];
    boot.extraModprobeConfig = driver.options or "";
    # `rtl_nic` and `tigon` are for wired network cards.
    hardware.firmware = driver.firmware ++ [ (firmware [ "rtl_nic" "tigon" ]) ];
  };
}
