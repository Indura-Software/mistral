# For disko: two disks, each with an EFI partition, so that the computer still starts when
# one of them is lost. The rest is an encrypted ZFS mirror. Mistral does not depend on this
# layout: any will do that has an EFI partition of 1.5 GB or more.
{
  disk =
    let
      disk = device: boot: {
        type = "disk";
        inherit device;
        content = {
          type = "gpt";
          partitions = {
            ESP = {
              size = "2G"; # room for two copies of the menu
              type = "EF00";
              content = {
                type = "filesystem";
                format = "vfat";
                mountpoint = boot;
                mountOptions = [ "umask=0077" "nofail" ]; # start without it if its disk is gone
              };
            };
            zfs = { size = "100%"; content = { type = "zfs"; pool = "rpool"; }; };
          };
        };
      };
    in
    { one = disk "/dev/nvme0n1" "/boot"; two = disk "/dev/nvme1n1" "/boot2"; };

  zpool.rpool = {
    type = "zpool";
    mode = "mirror";
    options.ashift = "12";
    rootFsOptions = { mountpoint = "none"; compression = "zstd"; acltype = "posixacl"; xattr = "sa"; atime = "off"; };
    datasets =
      let legacy = mountpoint: { type = "zfs_fs"; inherit mountpoint; options.mountpoint = "legacy"; };
      in {
        crypt = {
          type = "zfs_fs";
          options = {
            mountpoint = "none";
            encryption = "aes-256-gcm";
            keyformat = "passphrase";
            keylocation = "file:///tmp/mistral-passphrase"; # only while installing
          };
          postCreateHook = "zfs set keylocation=prompt rpool/crypt";
        };
        "crypt/root" = legacy "/";
        "crypt/nix" = legacy "/nix";
        "crypt/home" = legacy "/home";
      };
  };
}
