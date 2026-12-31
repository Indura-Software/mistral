# The disk that tests/default.nix makes by hand.
{
  fileSystems."/" = { device = "rpool/crypt/root"; fsType = "zfs"; };
  fileSystems."/nix" = { device = "rpool/crypt/nix"; fsType = "zfs"; };
  fileSystems."/boot" = { device = "/dev/disk/by-label/ESP"; fsType = "vfat"; };
}
