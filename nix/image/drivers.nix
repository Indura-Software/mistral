# Kernel modules: which are in the image, which are loaded at every start, and
# when the disks are ready. Graphics drivers are in gpu.nix, Wi-Fi in wifi.nix.
{ config, lib, pkgs, ... }:
let
  cfg = config.mistral;

  allModules = pkgs.aggregateModules (
    [ (lib.getOutput "modules" config.boot.kernelPackages.kernel) ] ++ config.boot.extraModulePackages
  );
  startModules = [
    "loop" "squashfs" "efivarfs" "vfat" "nls_cp437" "nls_iso8859_1"
    "nvme" "ahci" "sd_mod" "usb_storage" "uas" "mmc_block" "sdhci_pci" "sdhci_acpi" "vmd" "mpt3sas" "megaraid_sas"
    "virtio_pci" "virtio_blk" "virtio_scsi" "xhci_pci" "ehci_pci" "ohci_pci" "uhci_hcd"
  ];
  # Only the modules in the list, uncompressed and without debugging names.
  smallModules = pkgs.runCommand "mistral-modules" {
    nativeBuildInputs = [ pkgs.kmod pkgs.xz pkgs.binutils ];
  } ''
    cp -r --no-preserve=mode ${pkgs.makeModulesClosure {
      rootModules = cfg.modules;
      kernel = allModules;
      firmware = config.hardware.firmware;
      allowMissing = true;
    }} $out
    # `insmod-list` names the packages the modules came from, and Nix would keep all of
    # those for it.
    rm -rf $out/lib/firmware $out/insmod-list
    cd $out/lib/modules/*
    cp --no-preserve=mode ${allModules}/lib/modules/*/modules.{order,builtin,builtin.modinfo} .
    # The image is compressed as a whole, with zstd, which unpacks much faster than xz.
    find . -name '*.ko.xz' -exec xz -d {} +
    sed -i 's/\.ko\.xz$/.ko/' modules.order
    # Without the names of their functions, which only debugging needs. For each
    # function of a module, Linux looks through all of its names to see if it
    # can be traced: with amdgpu that takes three quarters of the loading time.
    # It also drops their signatures; the image they are in is signed.
    find . -name '*.ko' -exec strip --strip-unneeded {} +
    depmod -b $out "$(basename "$PWD")"
    # For start.nix: what it takes to read a file from the disk the menu is on.
    v=$(basename "$PWD"); start=$out/start/lib/modules/$v
    mkdir -p $start
    cp modules.{order,builtin,builtin.modinfo} $start/
    for m in ${toString startModules}; do modprobe -d $out -S $v --show-depends $m; done > $TMPDIR/needed
    sed -n "s#^insmod $out/lib/modules/$v/##p" $TMPDIR/needed | sort -u | while read -r f; do install -Dm644 "$f" "$start/$f"; done
    depmod -b $out/start $v
  '';
in
{
  options.mistral = {
    gpuModules = lib.mkOption { type = lib.types.listOf lib.types.str; };
    earlyModules = lib.mkOption { type = lib.types.listOf lib.types.str; description = "Loaded at every start."; };
    modules = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      description = "Kernel modules to include, with their dependencies.";
    };
  };

  config = {
    boot.supportedFilesystems = { zfs = true; vfat = true; };
    # Not zfs: it takes a while to load, and systemd would wait for it before starting
    # anything else. mistral-zfs below loads it while the menu comes up.
    boot.kernelModules = lib.mkForce ([ "efivarfs" "vfat" "nls_cp437" "nls_iso8859_1" "atkbd" ] ++ cfg.earlyModules);

    # cryptsetup waits for what these rules do. LVM's other rules would start volume
    # groups by themselves, and nothing here may open what is on a disk unasked.
    services.udev.packages = [
      (pkgs.runCommand "dm-udev-rules" { } "install -Dt $out/lib/udev/rules.d ${lib.getOutput "out" pkgs.lvm2}/lib/udev/rules.d/{10-dm,13-dm-disk,95-dm-notify}.rules")
    ];

    mistral.modules = [
      # filesystems
      "zfs" "vfat" "nls_cp437" "nls_iso8859_1" "nls_utf8" "efivarfs" "squashfs" "overlay" "loop" "fuse"
      "ext4" "btrfs" "xfs" "f2fs" "jfs" "nilfs2" "ntfs3" "exfat" "hfs" "hfsplus" "udf" "isofs" "erofs" "minix"
      # encrypted partitions
      "dm_mod" "dm_crypt" "aes" "aesni_intel" "serpent_generic" "twofish_generic" "camellia_generic" "adiantum" "nhpoly1305" "xts" "cbc" "essiv"
      "sha1" "sha256" "sha512" "af_alg" "algif_skcipher" "cryptd"
      # storage
      "nvme" "ahci" "sd_mod" "sr_mod" "usb_storage" "uas" "mmc_block" "sdhci_pci" "sdhci_acpi" "vmd" "mpt3sas" "megaraid_sas"
      "virtio_pci" "virtio_blk" "virtio_scsi"
      # input
      "xhci_pci" "ehci_pci" "ohci_pci" "uhci_hcd" "usbhid" "hid_generic" "hid_multitouch" "hid_apple" "hid_logitech_hidpp" "hid_logitech_dj"
      "hid_microsoft" "hid_cherry" "hid_lenovo" "hid_roccat" "atkbd" "i8042" "psmouse" "evdev" "i2c_hid_acpi" "i2c_designware_platform"
      "intel_lpss_pci" "pinctrl_amd"
      # wired network
      "e1000e" "igb" "igc" "ixgbe" "i40e" "ice" "r8169" "tg3" "bnxt_en" "atlantic" "mlx5_core" "alx" "virtio_net"
      "r8152" "ax88179_178a" "cdc_ether" "cdc_ncm" "asix" "af_packet"
      "nf_tables" "nft_ct" "nft_reject_inet" "nft_fib_inet" "nft_limit" "nft_compat" "xt_conntrack" "xt_pkttype" "xt_LOG" "xt_tcpudp"
      "ipt_REJECT" "ip6t_REJECT" "ip6t_rpfilter" "ipt_rpfilter"
    ];
    # Instead of the whole module tree, which is several hundred megabytes.
    system.modulesTree = lib.mkForce [ smallModules ];
    system.build.mistralModules = smallModules;
    hardware.enableRedistributableFirmware = lib.mkForce false;

    # Finished once every device that was there at the start has its driver and its
    # names. mistrald waits for this, or it would report too few disks.
    systemd.services.mistral-devices = {
      unitConfig.DefaultDependencies = false;
      wantedBy = [ "sysinit.target" ];
      after = [ "systemd-udev-trigger.service" "systemd-modules-load.service" ];
      requires = [ "systemd-udev-trigger.service" ];
      serviceConfig = { Type = "oneshot"; RemainAfterExit = true; ExecStart = "-${config.systemd.package}/bin/udevadm settle --timeout=30"; };
    };
    systemd.services.mistral-zfs = {
      unitConfig.DefaultDependencies = false;
      wantedBy = [ "sysinit.target" ];
      after = [ "systemd-udevd.service" ];
      serviceConfig = { Type = "oneshot"; RemainAfterExit = true; ExecStart = "${pkgs.kmod}/bin/modprobe zfs"; };
    };
  };
}
