# The boot menu's own system: a NixOS that lives entirely in RAM. Here is what
# the image is made of, and the service that handles disks and passphrases.
{ config, lib, pkgs, parts, ... }:
let
  cfg = config.mistral;
in
{
  options.mistral = import ../options.nix { inherit lib; } // {
    default = lib.mkOption {
      type = lib.types.nullOr (lib.types.attrsOf (lib.types.nullOr lib.types.str));
      default = null;
      description = "The system to start by itself or over SSH: `root`, and unless that is ZFS, the `partition` with its /nix and the `luks` partition they are in.";
    };
  };

  config = {
    system.stateVersion = "26.11";
    system.nixos.distroName = "Mistral";
    networking.hostName = "mistral";
    time.timeZone = cfg.interface.timeZone;
    time.hardwareClockInLocalTime = cfg.interface.hardwareClockInLocalTime;
    networking.hostId = "6d697374";

    boot.uki.name = "mistral";
    boot.uki.settings.UKI = {
      Initrd = "${config.system.build.start}/initrd";
      Stub = "${parts.stub}/linuxx64.efi.stub";
    };
    # The signed file, and the large one that it reads, unless `singleFile`. That one
    # is named by its hash, so an old menu and a new one can be side by side while an
    # update is being installed.
    system.build.mistral = pkgs.runCommand "mistral.efi" { } ''
      mkdir $out
      cp ${config.system.build.uki}/mistral.efi $out/
      ${lib.optionalString (!cfg.singleFile) "ln -s ${config.system.build.store}/squashfs $out/$(cut -d ' ' -f 1 ${config.system.build.store}/large)"}
    '';

    boot.kernelParams = [
      # systemd otherwise takes in five mounts a second and then pauses. There are
      # more than that at the start, and the menu would wait for them.
      "SYSTEMD_DEFAULT_MOUNT_RATE_LIMIT_BURST=1000"
    ];

    documentation.enable = false;
    nix.enable = false;
    # These keep records from one start to the next, or do things in the background.
    # Everything here is gone after a restart, so they would only cost time and space.
    systemd.services.lastlog2-import.enable = lib.mkForce false;
    systemd.services.systemd-boot-random-seed.enable = false;
    systemd.services.systemd-machine-id-commit.enable = false;
    services.logrotate.enable = false;
    systemd.oomd.enable = false;
    environment.defaultPackages = lib.mkForce [ ];
    system.switch.enable = false;
    programs.command-not-found.enable = false;
    xdg = { autostart.enable = false; icons.enable = false; menus.enable = false; mime.enable = false; sounds.enable = false; };

    environment.etc."mistral/settings.json" = {
      # Only for root. It has the hashes of the passwords.
      mode = "0400";
      text = builtins.toJSON {
        inherit (cfg) gpu;
        gpu_modules = cfg.gpuModules;
        wifi_modules = cfg.wifiModules;
        version = parts.core.version;
        ui_uid = config.users.users.mistral-ui.uid;
        trusted_keys = lib.concatLines cfg.trustedKeys;
        rescue_password_hash = cfg.rescuePasswordHash;
        lock_password_hash = cfg.lockPasswordHash;
        ssh_uid = config.users.users.unlock.uid or null;
        network_uid = config.users.users.mistral-net.uid or null;
        socket_gid = config.users.groups.unlock.gid or null;
        inherit (cfg) default;
        auto_start = cfg.autoStart;
        interface = { inherit (cfg.interface) name theme backdrop motion kanji; time_zone = cfg.interface.timeZone; };
      };
    };

    systemd.services.mistrald = {
      wantedBy = [ "multi-user.target" ];
      # Not `after`: the service answers the menu at once, so that it can be drawn,
      # and waits for these itself before it looks at a disk.
      wants = [ "mistral-devices.service" "mistral-zfs.service" ];
      path = [ config.boot.zfs.package pkgs.cryptsetup (lib.getBin pkgs.lvm2) pkgs.util-linux pkgs.kmod config.systemd.package ];
      serviceConfig = {
        Type = "notify";
        ExecStart = "${parts.core}/bin/mistrald";
        Restart = "always";
        RestartSec = 1;
        LimitCORE = 0;
      };
    };
  };
}
