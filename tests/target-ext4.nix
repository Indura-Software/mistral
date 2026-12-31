# The same machine without ZFS and without a recovery password.
{ lib, ... }:
{
  boot.loader.mistral.rescuePasswordHash = lib.mkForce null;
  boot.loader.mistral.lockPasswordHash = lib.fileContents ./keys/rescue.hash;
  boot.loader.mistral.interface = {
    name = "LAB-01";
    theme = "mono";
    kanji = false;
    keyboard.layout = "gb";
    # Test machines have no graphics card, so this is OpenGL on the processor.
    graphics = "gpu";
    components = ../examples/components;
  };
  fileSystems = lib.mkForce {
    "/" = { device = "/dev/disk/by-label/nixos"; fsType = "ext4"; };
    "/boot" = { device = "/dev/disk/by-label/ESP"; fsType = "vfat"; };
  };
}
