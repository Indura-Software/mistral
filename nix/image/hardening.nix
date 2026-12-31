# Closes the ways a disk, the ESP or the firmware's tables could feed code or settings
# into this system. Signing the menu would be worth little if an unsigned file could
# still change what it does. docs/SECURITY.md lists every one of them.
{ lib, ... }:
let
  off = "/dev/null";
in
{
  boot.kernelParams = [
    # systemd would otherwise accept units, passwords and tmpfiles rules from
    # the ESP, SMBIOS strings and QEMU fw_cfg.
    "systemd.import_credentials=no"
    # No mounting of /var, /usr, /home or swap by partition type.
    "systemd.gpt_auto=0"
    # An EFI variable can otherwise point resume at an attacker's memory image.
    "noresume"
    "nohibernate"
    # Devices can read memory by themselves. These confine each to its own, so that
    # something plugged in cannot read a passphrase.
    "intel_iommu=on"
    "iommu.passthrough=0"
    "iommu.strict=1"
    "slab_nomerge"
  ];

  systemd.generators = {
    systemd-gpt-auto-generator = off;
    systemd-hibernate-resume-generator = off;
    systemd-debug-generator = off;
    systemd-run-generator = off;
    systemd-ssh-generator = off;
    systemd-system-update-generator = off;
  };

  # Hides kernel addresses and other processes' memory, so that a hole in the browser
  # or the menu is harder to build on.
  boot.kernel.sysctl = {
    "kernel.sysrq" = 0;
    "kernel.dmesg_restrict" = 1;
    "kernel.kptr_restrict" = 2;
    "kernel.yama.ptrace_scope" = 2;
    "kernel.core_pattern" = "|/bin/false";
  };
  systemd.coredump.enable = false;

  # Buses made to give a device direct access to memory. Nothing needs them to boot.
  boot.blacklistedKernelModules = [ "firewire_ohci" "firewire_core" "thunderbolt" ];

  # No login prompts, emergency shells or other consoles: each would be a way past the
  # menu's password. The recovery terminal is the one shell there is.
  systemd.enableEmergencyMode = false;
  systemd.services = {
    "getty@".enable = false;
    "autovt@".enable = false;
    "serial-getty@".enable = false;
    "getty@tty1".enable = false;
  };
  services.logind.settings.Login = { NAutoVTs = 0; ReserveVT = 0; };
  users.mutableUsers = false;
  users.allowNoPasswordLogin = true;
  security.sudo.enable = false;
  # No setuid programs: no user here needs to become root, and the start would wait
  # for them to be set up.
  security.enableWrappers = false;

  # Nothing on a disk is assembled or started unasked. mistrald opens what someone
  # chose, read-only.
  boot.swraid.enable = false;
  services.lvm.enable = false;
  boot.zfs.forceImportRoot = false;
  boot.zfs.forceImportAll = false;
  systemd.services.zfs-import-cache.enable = false;
  systemd.services.zfs-import-scan.enable = false;
  systemd.services.zfs-mount.enable = false;
  systemd.services.zfs-share.enable = false;
  systemd.services.zfs-zed.enable = false;
  swapDevices = lib.mkForce [ ];
}
