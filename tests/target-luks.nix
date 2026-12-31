# The same machine on an encrypted partition, without ZFS. The menu is on the
# second display, which only the test `monitors` has.
{ lib, ... }:
{
  boot.loader.mistral.interface.display = "Virtual-2";
  boot.initrd.luks.devices.cryptroot.device = "/dev/disk/by-partlabel/luks";
  fileSystems = lib.mkForce {
    "/" = { device = "/dev/mapper/cryptroot"; fsType = "ext4"; };
    "/boot" = { device = "/dev/disk/by-label/ESP"; fsType = "vfat"; };
  };
}
