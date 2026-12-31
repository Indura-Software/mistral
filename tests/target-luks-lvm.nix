# And with LVM inside, on a display that stands on its side, from a single file.
{ lib, ... }:
{
  imports = [ ./target-luks.nix ];
  boot.loader.mistral.singleFile = true;
  boot.loader.mistral.interface.rotate."Virtual-1" = 90; # and is the only one
  fileSystems = lib.mkOverride 40 {
    "/" = { device = "/dev/lab/root"; fsType = "ext4"; };
    "/boot" = { device = "/dev/disk/by-label/ESP"; fsType = "vfat"; };
  };
}
