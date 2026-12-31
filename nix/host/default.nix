# The module for the installed system. It does two things:
#
# - As NixOS' boot loader installer, part of nixos-rebuild, it signs each generation and
#   keeps the menu on the ESP up to date.
# - In the initrd, it takes the passphrase that was typed in the menu, so that nobody has
#   to type it twice.
{ mkImage, parts }:
{ config, lib, pkgs, ... }:
let
  cfg = config.boot.loader.mistral;
  root = config.fileSystems."/";
  onZfs = root.fsType == "zfs";
  pool = lib.head (lib.splitString "/" root.device);
  # The filesystem with /nix, which has the boot entries too.
  store = config.fileSystems."/nix" or root;
  luks = config.boot.initrd.luks.devices;
  # The LUKS volume with the root filesystem. That is clear only if the root is named
  # after it, or there is just one. Otherwise nothing starts by itself.
  rootVolume = luks.${lib.removePrefix "/dev/mapper/" root.device} or (if lib.length (lib.attrNames luks) == 1 then lib.head (lib.attrValues luks) else null);
  onLuks = !onZfs && luks != { };
  options = import ../options.nix { inherit lib; };
  image = mkImage (lib.getAttrs (lib.attrNames options) cfg // {
    default = { root = root.device; partition = if store.fsType == "zfs" then null else store.device; luks = if onLuks && rootVolume != null then rootVolume.device else null; };
    modules = cfg.extraModules;
  });
  file = if cfg.removable then "BOOTX64.EFI" else "mistral.efi";
  signImage = cfg.secureBoot.keyFile != null;

  install = pkgs.writeShellApplication {
    name = "install-mistral";
    excludeShellChecks = [ "SC2043" ]; # with one EFI partition, the loop runs once
    runtimeInputs = [ parts.core pkgs.cryptsetup pkgs.sbsigntool pkgs.efibootmgr pkgs.coreutils pkgs.findutils pkgs.util-linux pkgs.gnugrep config.systemd.package ] ++ lib.optional config.boot.zfs.enabled config.boot.zfs.package;
    text = ''
      if [ ! -e ${lib.escapeShellArg cfg.signingKeyFile} ]; then
        echo "mistral: no signing key at ${cfg.signingKeyFile} on this computer. Copy the one that belongs to trustedKeys there; see Fleets in Mistral's guide." >&2
        exit 1
      fi
      mistral-sign install ${lib.escapeShellArgs (lib.optionals (cfg.configurationLimit != null) [ "--newest" (toString cfg.configurationLimit) ] ++ [ cfg.signingKeyFile ] ++ cfg.trustedKeys)}

      image=${image}/mistral.efi
      # Most of the menu, in a file named by its SHA-256. Empty with `singleFile`.
      large=$(find ${image}/ -name '*.img' -printf '%f')
      mkdir -p /var/lib/mistral/installed.d
      new=
      trap 'rm -f "$new"' EXIT
      installed=0
      keys=${lib.escapeShellArg (lib.concatStringsSep "," cfg.trustedKeys)}
      boot=$(cat /proc/sys/kernel/random/boot_id)
      keep=${lib.optionalString cfg.keepPrevious "1"}
      subdir=${if cfg.removable then "BOOT" else "mistral"}
      # Not from lsblk: it asks udev, which is not there while installing.
      on_disk() { blkid -p -s "PART_ENTRY_$1" -o value "$part"; }
      hash() { sha256sum < "$1" | cut -d ' ' -f 1; }
      # Whether the file has room beside what is there, in MB: a signature adds a
      # few kilobytes, and others need some too.
      room() {
        need=$(( $(stat -Lc %s "$1") / 1048576 + 16 ))
        free=$(( $(df -m --output=avail "$dir" | tail -1) ))
        [ "$free" -ge "$need" ]
      }
      # The large file that a menu needs. Its name is in the signed one.
      large_of() { grep -aoE -m 1 '[0-9a-f]{64}\.img' "$1" | head -n 1 || true; }
      # Deletes the large files that none of these menus need.
      tidy() {
        local f menu wanted=" $large "
        for menu in "$@"; do
          if [ -f "$menu" ]; then wanted="$wanted$(large_of "$menu") "; fi
        done
        while read -r f; do
          case $wanted in *" ''${f##*/} "*) ;; *) rm "$f" ;; esac
        done < <(find "$dir" -maxdepth 1 -type f -regextype posix-extended -regex '.*/[0-9a-f]{64}\.img')
      }

      # Which menu is known to work: the one this system was started from. Only that one
      # is worth keeping as the previous one. If nobody has restarted since the last
      # update, the menu on the ESP has never been tried.
      from() {
        { tail -c +5 "/sys/firmware/efi/efivars/$1-4a67b082-0a4c-41cf-b6c7-440b29bb8c4f" 2> /dev/null || true; } | tr -d '\0' | tr '[:upper:]\134' '[:lower:]/'
      }
      works=
      if [ "$(from LoaderImageIdentifier)" = "$(tr '[:upper:]' '[:lower:]' <<< "/EFI/$subdir/${file}")" ]; then
        partition=$(from StubDevicePartUUID)
        for esp in ${lib.escapeShellArgs cfg.installTo}; do
          state=/var/lib/mistral/installed.d/$(systemd-escape --path "$esp")
          if ! mountpoint -q "$esp" || [ ! -f "$state" ]; then continue; fi
          part=$(findmnt -no SOURCE "$esp")
          read -r was _ was_boot _ < "$state" || true
          # Installed since the last start, it has not been tried.
          if [ "$(on_disk UUID)" = "$partition" ] && [ "$was_boot" != "$boot" ]; then works=$was; fi
        done
      fi

      # In reverse, because the firmware puts each new boot entry before the others, and
      # the first partition's should end up in front.
      for esp in ${lib.escapeShellArgs (lib.reverseList cfg.installTo)}; do
        if ! mountpoint -q "$esp"; then
          echo "mistral: warning: nothing is mounted at $esp, so the menu there was not updated" >&2
          continue
        fi
        part=$(findmnt -no SOURCE "$esp")
        dir=$esp/EFI/$subdir
        file=$dir/${file}
        previous=$dir/mistral-previous.efi
        # What was installed is noted on the root filesystem. On the ESP, anyone could
        # change the note along with the file.
        state=/var/lib/mistral/installed.d/$(systemd-escape --path "$esp")
        mkdir -p "$dir"
        # Left by an installation that was cut off.
        rm -f "$file.new" "$previous.new"
        find "$dir" -maxdepth 1 -type f -regextype posix-extended -regex '.*/[0-9a-f]{64}\.img\.new' -delete

        was="" was_hash="" was_boot="" was_keys=""
        if [ -f "$state" ]; then read -r was was_hash was_boot was_keys < "$state" || true; fi
        same=
        if [ -f "$file" ] && [ "$was_hash" = "$(hash "$file")" ]; then same=1; fi

        # The previous menu, for when the new one does not start. One that trusts
        # other keys would show nothing, or what it should not.
        old_hash="" old_keys=""
        if [ -f "$state.previous" ]; then read -r old_hash old_keys < "$state.previous" || true; fi
        if [ -f "$previous" ] && { [ "$keys" != "$old_keys" ] || [ "$old_hash" != "$(hash "$previous")" ] || [ -z "$keep" ]; }; then
          rm -f "$previous" "$state.previous"
        fi
        if [ "$keep" ] && [ "$same" ] && [ "$was" != "$image" ] && [ "$was" = "$works" ] && [ "$keys" = "$was_keys" ]; then
          rm -f "$previous"
          tidy "$file"
          if room "$file"; then
            echo "$was_hash $keys" > "$state.previous"
            new=$previous.new
            cp "$file" "$new"
            sync -f "$new"
            mv "$new" "$previous"
            sync -f "$dir"
          fi
        fi

        # The new large file is written before the signed one, and the old one deleted
        # after it. So whenever the power fails, the signed file that is there has the
        # large one it needs.
        if [ -n "$large" ] && { [ ! -f "$dir/$large" ] || [ "$(hash "$dir/$large")" != "''${large%.img}" ]; }; then
          tidy "$file" "$previous"
          if ! room ${image}/"$large" && [ -f "$previous" ]; then
            echo "mistral: warning: $esp has no room for the previous menu beside the new one, so it is not kept" >&2
            rm -f "$previous" "$state.previous"
            tidy "$file"
          fi
          if ! room ${image}/"$large"; then
            echo "mistral: $esp has $free MB free and the new menu needs $need MB beside the old one. The old menu is still in place." >&2
            exit 1
          fi
          new=$dir/$large.new
          echo "mistral: copying the boot menu's files to $dir"
          cp ${image}/"$large" "$new"
          sync -f "$new"
          mv "$new" "$dir/$large"
          sync -f "$dir"
        fi
        if [ -z "$same" ] || [ "$was" != "$image" ]; then
          if ! room "$image"; then
            echo "mistral: $esp has $free MB free and the new menu needs $need MB beside the old one. The old menu is still in place." >&2
            exit 1
          fi
          new=$file.new
          echo "mistral: installing the boot menu to $dir"
          ${if signImage then ''
            sbsign --key ${lib.escapeShellArg cfg.secureBoot.keyFile} --cert ${lib.escapeShellArg cfg.secureBoot.certFile} --output "$new" "$image"
          '' else ''
            echo "mistral: warning: no Secure Boot key set, installing an unsigned image" >&2
            cp "$image" "$new"
          ''}
          sync -f "$new"
          mv "$new" "$file"
          sync -f "$dir"
          echo "$image $(hash "$file") $boot $keys" > "$state"
        fi
        tidy "$previous"
        installed=$((installed + 1))
        ${lib.optionalString config.boot.loader.efi.canTouchEfiVariables ''
          # The boot entries for a file on this partition.
          entries_for() { grep -iF "\\$1" <<< "$entries" | grep -i "$(on_disk UUID)" | grep -oP '^Boot\K[0-9A-F]{4}' || true; }
          create() {
            efibootmgr --quiet "$1" --disk "/dev/$(lsblk -no PKNAME "$part")" --part "$(on_disk NUMBER)" --label "$2" --loader "\\EFI\\$subdir\\$3"
          }
          if ! entries=$(efibootmgr); then
            echo "mistral: warning: the firmware's boot entries cannot be reached from here; add EFI/$subdir/${file} in its setup" >&2
          else
            ${lib.optionalString (!cfg.removable) ''
              if [ -z "$(entries_for mistral.efi)" ]; then create --create Mistral mistral.efi; fi
            ''}
            if [ ! -f "$previous" ]; then
              for id in $(entries_for mistral-previous.efi); do efibootmgr --quiet --delete-bootnum --bootnum "$id"; done
            elif [ -z "$(entries_for mistral-previous.efi)" ]; then
              create --create-only "Mistral (previous)" mistral-previous.efi
              # The firmware tries entries in order. This one's turn comes after the
              # current menu on every disk, and before any other system.
              entries=$(efibootmgr)
              id=$(entries_for mistral-previous.efi)
              order=$(grep -oP '^BootOrder: \K.*' <<< "$entries" || true)
              first="" rest=$order
              for menu in $(grep -iE '\\EFI\\mistral\\mistral(-previous)?\.efi' <<< "$entries" | grep -oP '^Boot\K[0-9A-F]{4}' || true); do
                case ,$order, in *",$menu,"*) ;; *) continue ;; esac
                upto=''${order%%"$menu"*}$menu
                if [ ''${#upto} -gt ''${#first} ]; then first=$upto; rest=''${order#"$upto"}; rest=''${rest#,}; fi
              done
              new_order=$first,$id,$rest
              ${lib.optionalString cfg.removable ''new_order=$order,$id''}
              new_order=''${new_order#,}
              efibootmgr --quiet --bootorder "''${new_order%,}"
            fi
          fi
        ''}
      done
      if [ "$installed" = 0 ]; then
        echo "mistral: no EFI partition is mounted at ${toString cfg.installTo}. Nothing was installed." >&2
        exit 1
      fi
    '';
  };
in
{
  options.boot.loader.mistral = options // {
    image = lib.mkOption { type = lib.types.raw; readOnly = true; internal = true; default = image; };
    enable = lib.mkEnableOption "the Mistral boot menu";
    signingKeyFile = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/mistral/signing.key";
      description = "Private key from `mistral-sign keygen`. Keep it on an encrypted dataset.";
    };
    installTo = lib.mkOption {
      type = lib.types.nonEmptyListOf lib.types.str;
      default = [ config.boot.loader.efi.efiSysMountPoint ];
      defaultText = lib.literalExpression "[ config.boot.loader.efi.efiSysMountPoint ]";
      example = [ "/boot" "/boot2" ];
      description = ''
        Where the EFI partitions are mounted that the menu goes on. With one on
        each disk of a mirror, the computer still starts when a disk is lost.
        One that is not mounted is skipped with a warning.
      '';
    };
    removable = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Install to EFI/BOOT/BOOTX64.EFI, which firmware starts without a boot
        entry. For computers whose entries cannot be set while installing.
      '';
    };
    keepPrevious = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Keep the menu from before an update, as `mistral-previous.efi` with a boot
        entry of its own, in case the new one does not start. Only a menu
        that has started this system is kept. Needs up to 400 MB more
        on each EFI partition, and goes without if there is no room.
      '';
    };
    configurationLimit = lib.mkOption {
      type = lib.types.nullOr lib.types.ints.positive;
      default = null;
      example = 10;
      description = ''
        How many generations the menu lists, the newest ones. The one that is set
        and the one that is running are always listed. By default all are.
      '';
    };
    extraModules = lib.mkOption {
      type = lib.types.listOf lib.types.deferredModule;
      default = [ ];
      description = "Extra NixOS modules for the boot menu's own system.";
    };
    secureBoot.keyFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "/var/lib/sbctl/keys/db/db.key";
      description = "Secure Boot signature database key.";
    };
    secureBoot.certFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "/var/lib/sbctl/keys/db/db.pem";
      description = "Certificate for secureBoot.keyFile.";
    };
  };

  config = lib.mkIf cfg.enable {
    boot.loader.mistral.interface = {
      timeZone = lib.mkIf (config.time.timeZone != null) (lib.mkDefault config.time.timeZone);
      hardwareClockInLocalTime = lib.mkDefault config.time.hardwareClockInLocalTime;
    };
    assertions = [
      { assertion = config.boot.initrd.secrets == { }; message = "mistral: boot.initrd.secrets is not supported."; }
      { assertion = (cfg.secureBoot.keyFile == null) == (cfg.secureBoot.certFile == null); message = "mistral: set both secureBoot.keyFile and certFile."; }
      { assertion = cfg.networkUnlock -> config.boot.zfs.enabled; message = "mistral: networkUnlock is for encrypted ZFS datasets."; }
    ];

    environment.systemPackages = [ parts.core ]
      ++ lib.optional signImage (pkgs.callPackage ./revoke.nix { inherit (cfg) installTo secureBoot; })
      ++ lib.optional cfg.networkUnlock (pkgs.callPackage ./setup-network-unlock.nix { zfs = config.boot.zfs.package; });
    boot.loader.external = { enable = true; installHook = "${install}/bin/install-mistral"; };
    boot.bootspec.extensions."org.mistral.v1" = { rootDevice = root.device; rootType = root.fsType; };

    # Unlocks the pool with the passphrase that the menu passed on, and deletes it. After
    # any other kind of start there is none, and NixOS asks as usual.
    boot.initrd.systemd.services.mistral-unlock = lib.mkIf onZfs {
      description = "Unlock the root pool with the key from Mistral";
      unitConfig = { DefaultDependencies = false; ConditionPathExists = "/.mistral/dataset"; };
      wantedBy = [ "zfs-import-${pool}.service" ];
      before = [ "zfs-import-${pool}.service" "shutdown.target" ];
      conflicts = [ "shutdown.target" ];
      after = [ "systemd-modules-load.service" "systemd-udevd.service" ];
      # zpool, zfs and coreutils are in the initrd's /bin.
      serviceConfig = { Type = "oneshot"; RemainAfterExit = true; };
      script = ''
        trap 'rm -rf /.mistral' EXIT
        # Wait for every disk: a mirror that is imported while a slow disk is missing stays
        # degraded. After 30 seconds the disk is probably gone, so start without it.
        online() {
          local found= key value
          while read -r key value; do
            [ "$key $value" = "pool: ${pool}" ] && found=1
            [ -n "$found" ] && [ "$key" = "state:" ] && { [ "$value" = ONLINE ]; return; }
          done < <(zpool import -d ${config.boot.zfs.devNodes} 2>/dev/null)
          return 1
        }
        SECONDS=0 # bash counts it up; one look can take seconds itself
        while ! online && [ $SECONDS -lt 30 ]; do sleep 0.5; done
        zpool import -d ${config.boot.zfs.devNodes} -N ${lib.optionalString config.boot.zfs.forceImportRoot "-f"} ${lib.escapeShellArg pool}
        zfs load-key -L prompt "$(cat /.mistral/dataset)" < /.mistral/key
      '';
    };

    # The same for LUKS. systemd looks for a passphrase in this folder by the volume's
    # name, and asks if it does not fit. Every volume without a key file gets it: which one
    # it belongs to is found out by trying.
    boot.initrd.systemd.services.mistral-unlock-luks = lib.mkIf onLuks {
      description = "Unlock encrypted partitions with the key from Mistral";
      unitConfig = { DefaultDependencies = false; ConditionPathExists = "/.mistral/luks"; };
      wantedBy = [ "cryptsetup.target" ];
      wants = [ "cryptsetup-pre.target" ];
      before = [ "cryptsetup-pre.target" "shutdown.target" ];
      conflicts = [ "shutdown.target" ];
      serviceConfig = { Type = "oneshot"; RemainAfterExit = true; };
      script = lib.concatMapStrings (name: ''
        install -D -m 400 /.mistral/key ${lib.escapeShellArg "/run/cryptsetup-keys.d/${name}.key"}
      '') (lib.attrNames (lib.filterAttrs (_: d: d.keyFile == null) luks));
    };
    # Deletes it before anything is mounted, so that it is gone even if the start fails
    # after this and leaves someone at a prompt.
    boot.initrd.systemd.services.mistral-forget-key = lib.mkIf onLuks {
      description = "Forget the key from Mistral";
      unitConfig = { DefaultDependencies = false; ConditionPathExists = "/.mistral/luks"; };
      requiredBy = [ "sysroot.mount" ];
      after = [ "cryptsetup.target" ];
      before = [ "sysroot.mount" "shutdown.target" ];
      conflicts = [ "shutdown.target" ];
      serviceConfig = { Type = "oneshot"; RemainAfterExit = true; };
      script = "rm -rf /run/cryptsetup-keys.d /.mistral/key";
    };
    # The disks could have been exchanged since the menu checked them. This runs after they
    # are mounted and before anything on them is used, and turns the computer off if they
    # are not the ones (core/src/bin/mistral-check-root.rs).
    boot.initrd.systemd.services.mistral-check-root = lib.mkIf onLuks {
      description = "Check that the root filesystem is on the signed encrypted volume";
      unitConfig = {
        DefaultDependencies = false;
        ConditionPathExists = "/.mistral/luks";
        RequiresMountsFor = [ "/sysroot" "/sysroot/nix/store" ];
        FailureAction = "poweroff-force";
      };
      requiredBy = [ "initrd-fs.target" "initrd-switch-root.service" ];
      before = [ "initrd-fs.target" "initrd-parse-etc.service" "initrd-find-nixos-closure.service" "initrd-switch-root.service" "shutdown.target" ];
      after = [ "cryptsetup.target" ];
      conflicts = [ "shutdown.target" ];
      serviceConfig = { Type = "oneshot"; RemainAfterExit = true; StandardError = "journal+console"; };
      script = ''
        if ! mistral-check-root; then
          echo "Refusing to start. Turning off in 15 seconds." >&2
          sleep 15
          exit 1
        fi
        rm -rf /.mistral
      '';
    };
    boot.initrd.systemd.extraBin = lib.mkIf onLuks {
      mistral-check-root = "${parts.core}/bin/mistral-check-root";
      cryptsetup = "${pkgs.cryptsetup}/bin/cryptsetup";
    };
  };
}
