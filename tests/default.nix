# The disks and firmware that vm.py starts its virtual machines from. Each disk is made
# once, in a VM, by the same installer that real computers use.
{ nixpkgs, pkgs, self, mkImage, parts }:
let
  inherit (pkgs) lib;
  machine = modules: nixpkgs.lib.nixosSystem {
    system = "x86_64-linux";
    modules = [ self.nixosModules.default ./target.nix ] ++ modules;
  };
  target = machine [ ./target-zfs.nix ];
  targetExt4 = machine [ ./target-ext4.nix ];
  targetLuks = machine [ ./target-luks.nix ];
  targetLuksLvm = machine [ ./target-luks-lvm.nix ];
  toplevel = target.config.system.build.toplevel;
  kernelPackages = target.config.boot.kernelPackages;
  modulesTree = pkgs.aggregateModules [ (lib.getOutput "modules" kernelPackages.kernel) kernelPackages.${target.config.boot.zfs.package.kernelModuleAttribute} ];
  tools = lib.makeBinPath (with pkgs; [
    nixos-enter nixos-install nix cryptsetup lvm2 parted dosfstools e2fsprogs f2fs-tools util-linux zfs coreutils gnugrep systemdMinimal
  ]);

  inVM = name: { size, script, memSize ? 4096, espSize ? "2500M", second ? false }:
    (pkgs.vmTools.override {
      rootModules = [ "9p" "9pnet_virtio" "virtio_blk" "virtio_pci" "virtiofs" "dm_crypt" "xts" "aesni_intel" "algif_skcipher" "zfs" "ext4" "f2fs" "vfat" "nls_cp437" "nls_iso8859_1" ];
      kernel = kernelPackages.kernel;
      kernelModules = modulesTree;
    }).runInLinuxVM (pkgs.runCommand name {
      inherit memSize;
      QEMU_OPTS = "-drive file=esp.raw,format=raw,if=virtio,cache=unsafe -drive file=pool.raw,format=raw,if=virtio,cache=unsafe${lib.optionalString second " -drive file=second.raw,format=raw,if=virtio,cache=unsafe"} -smp 8";
      preVM = ''
        mkdir $out
        ${pkgs.qemu_kvm}/bin/qemu-img create -f raw esp.raw ${espSize}
        ${pkgs.qemu_kvm}/bin/qemu-img create -f raw pool.raw ${size}
        ${lib.optionalString second "${pkgs.qemu_kvm}/bin/qemu-img create -f raw second.raw ${size}"}
      '';
      postVM = ''
        cp --sparse=always esp.raw $out/esp.raw
        ${pkgs.qemu_kvm}/bin/qemu-img convert -f raw -O qcow2 pool.raw $out/pool.qcow2
        ${lib.optionalString second "${pkgs.qemu_kvm}/bin/qemu-img convert -f raw -O qcow2 second.raw $out/second.qcow2"}
      '';
    } ("export PATH=${tools}:$PATH\nset -x\n" + script));

  pool = "zpool create -O mountpoint=none -O compression=lz4 -O xattr=sa -O acltype=posix rpool /dev/vdb";

  # The real installer, so that the tests cover it too. Installs to /mnt.
  installTo = system: ''
    install -Dm600 ${./keys/signing.key} /mnt/var/lib/mistral/signing.key
    install -m600 ${./keys/db.key} /mnt/var/lib/mistral/db.key
    install -m644 ${./keys/db.pem} /mnt/var/lib/mistral/db.pem
    export NIX_STATE_DIR=$TMPDIR/state HOME=$TMPDIR
    nix-store --load-db < ${pkgs.closureInfo { rootPaths = [ system ]; }}/registration
    nixos-install --root /mnt --no-root-passwd --no-channel-copy --system ${system} --substituters ""
  '';

  ext4 = inVM "mistral-test-ext4" {
    size = "12G";
    memSize = 8192;
    script = ''
      parted --script /dev/vda mklabel gpt mkpart ESP fat32 1MiB 100% set 1 esp on
      parted --script /dev/vdb mklabel gpt mkpart nixos ext4 1MiB 100%
      udevadm settle || sleep 1
      mkfs.vfat -F 32 -n ESP /dev/vda1
      mkfs.ext4 -q -L nixos /dev/vdb1
      mkdir -p /mnt; mount /dev/vdb1 /mnt
      mkdir -p /mnt/boot; mount /dev/vda1 /mnt/boot
      ${installTo targetExt4.config.system.build.toplevel}
      mkdir -p /mnt/boot/EFI/BOOT
      mv /mnt/boot/EFI/mistral/mistral.efi /mnt/boot/EFI/BOOT/BOOTX64.EFI
      umount /mnt/boot /mnt
    '';
  };

  # "correct horse" again. Weak on purpose: the tests open it often.
  format = "cryptsetup luksFormat -q --pbkdf pbkdf2 --pbkdf-force-iterations 1000";
  luksDisk = { lvm, system }: inVM "mistral-test-luks${lib.optionalString lvm "-lvm"}" {
    size = "12G";
    memSize = 8192;
    script = ''
      export DM_DISABLE_UDEV=1
      parted --script /dev/vda mklabel gpt mkpart ESP fat32 1MiB 100% set 1 esp on
      parted --script /dev/vdb mklabel gpt mkpart luks 1MiB 100%
      udevadm settle || sleep 1
      mkfs.vfat -F 32 -n ESP /dev/vda1
      echo -n "correct horse" | ${format} /dev/vdb1 -
      echo -n "correct horse" | cryptsetup open --key-file - /dev/vdb1 cryptroot
      ${if lvm then ''
        mkdir -p /run/lock
        pvcreate /dev/mapper/cryptroot; vgcreate lab /dev/mapper/cryptroot
        lvcreate -y -L 256M -n home lab; lvcreate -y -L 256M -n swap lab; lvcreate -y -l 100%FREE -n root lab
        root=/dev/mapper/lab-root
        mkfs.ext4 -q /dev/mapper/lab-home; mkswap /dev/mapper/lab-swap
        mkdir -p /dev/lab; ln -sf $root /dev/lab/root
      '' else "root=/dev/mapper/cryptroot"}
      mkfs.ext4 -q $root
      mkdir -p /mnt; mount $root /mnt
      mkdir -p /mnt/boot; mount /dev/vda1 /mnt/boot
      ${installTo system.config.system.build.toplevel}
      grep luks /mnt/nix/var/mistral/entries/1.json
      mkdir -p /mnt/boot/EFI/BOOT
      mv /mnt/boot/EFI/mistral/mistral.efi /mnt/boot/EFI/BOOT/BOOTX64.EFI
      cp /mnt/nix/var/mistral/entries/1.{json,sig} $out/
      umount /mnt/boot /mnt
      ${lib.optionalString lvm "vgchange -an lab"}
      cryptsetup close cryptroot
      cryptsetup luksUUID /dev/vdb1 > $out/uuid
    '';
  };

  luks = luksDisk { lvm = false; system = targetLuks; };

  # A disk that looks like it: the same names, UUID, passphrase and signed
  # entry. Only the key inside is another.
  luksTwin = inVM "mistral-test-luks-twin" {
    size = "1G";
    script = ''
      export DM_DISABLE_UDEV=1
      parted --script /dev/vdb mklabel gpt mkpart luks 1MiB 100%
      udevadm settle || sleep 1
      echo -n "correct horse" | ${format} --uuid $(cat ${luks}/uuid) /dev/vdb1 -
      echo -n "correct horse" | cryptsetup open --key-file - /dev/vdb1 cryptroot
      mkfs.ext4 -q /dev/mapper/cryptroot
      mkdir -p /mnt; mount /dev/mapper/cryptroot /mnt
      e=/mnt/nix/var/mistral/entries; mkdir -p $e /mnt/nix/store
      cp ${luks}/1.json ${luks}/1.sig $e/
      umount /mnt; cryptsetup close cryptroot
    '';
  };

  # An installed machine: an ESP disk and an encrypted pool, passphrase
  # "correct horse". Separate disks only so tests can edit the ESP cheaply.
  disk = inVM "mistral-test-disk" {
    size = "12G";
    memSize = 8192;
    script = ''
      parted --script /dev/vda mklabel gpt mkpart ESP fat32 1MiB 100% set 1 esp on
      udevadm settle || sleep 1
      mkfs.vfat -F 32 -n ESP /dev/vda1
      ${pool}
      echo "correct horse" | zfs create -o encryption=on -o keyformat=passphrase -o keylocation=prompt rpool/crypt
      zfs create -o mountpoint=legacy rpool/crypt/root
      zfs create -o mountpoint=legacy rpool/crypt/nix
      # Another system's dataset, with its own passphrase.
      echo "other horse" | zfs create -o encryption=on -o keyformat=passphrase -o keylocation=prompt -o org.mistral:entries=on rpool/second
      mkdir -p /mnt; mount -t zfs rpool/crypt/root /mnt
      mkdir -p /mnt/nix /mnt/boot /mnt/var/lib/mistral
      mount -t zfs rpool/crypt/nix /mnt/nix
      mount /dev/vda1 /mnt/boot
      ${installTo toplevel}
      # An entry nobody signed: generation 1's signature on edited contents.
      e=/mnt/nix/var/mistral/entries
      sed 's/"generation": 1/"generation": 99/' $e/1.json > $e/99.json
      cp $e/1.sig $e/99.sig
      # And one where only the second of the two signatures is wrong.
      cp $e/1.json $e/98.json; head -c -1 $e/1.sig > $e/98.sig; printf X >> $e/98.sig
      mkdir -p /mnt/boot/EFI/BOOT
      mv /mnt/boot/EFI/mistral/mistral.efi /mnt/boot/EFI/BOOT/BOOTX64.EFI
      ls -lR /mnt/boot $e
      mkdir -p $out; cp $e/1.json $e/1.sig $out/
      umount /mnt/boot /mnt/nix /mnt
      zpool export rpool
    '';
  };

  # A computer installed the way nixos-anywhere does it: disko makes the disk,
  # the keys are copied in, then nixos-install runs.
  fleetDisk = node: inVM "mistral-test-fleet" {
    size = "14G";
    second = true;
    memSize = 8192;
    espSize = "1M";
    script = ''
      # disko finds partitions by name, which is udev's work.
      mkdir -p /etc/udev /run/udev
      ln -sfn ${pkgs.systemd}/lib/udev/rules.d /etc/udev/rules.d
      ${pkgs.systemd}/lib/systemd/systemd-udevd --daemon
      udevadm trigger; udevadm settle
      echo -n "correct horse" > /tmp/mistral-passphrase
      ${node.config.system.build.destroyFormatMount}/bin/disko-destroy-format-mount --yes-wipe-all-disks
      ${parts.keys}/bin/mistral-keys /tmp/keys
      ${installTo node.config.system.build.toplevel}
      find /mnt/boot /mnt/nix/var/mistral | xargs ls -ld
      zfs get -r keylocation,encryptionroot,mountpoint rpool
      zpool status rpool
      umount -R /mnt; zpool export rpool
    '';
  };

  # A disk where nothing can be started: a damaged ext4, a healthy f2fs with no
  # system, a wiped partition, and a pool that lost one of its two devices.
  damaged = inVM "mistral-test-damaged" {
    size = "2G";
    script = ''
      parted --script /dev/vdb mklabel gpt mkpart a ext4 1MiB 200MiB mkpart b ext4 200MiB 400MiB mkpart c ext4 400MiB 500MiB \
        mkpart d ext4 500MiB 1000MiB mkpart e ext4 1000MiB 1500MiB
      udevadm settle || sleep 1
      mkfs.ext4 -q -b 4096 -L broken /dev/vdb1
      dd if=/dev/urandom of=/dev/vdb1 bs=4096 seek=1 count=8 conv=notrunc
      mkfs.f2fs -q -l files /dev/vdb2
      mkdir -p /mnt; mount -t f2fs /dev/vdb2 /mnt; echo hello > /mnt/file; umount /mnt
      zpool create -O mountpoint=none lost /dev/vdb4 /dev/vdb5
      zpool export lost
      dd if=/dev/zero of=/dev/vdb5 bs=1M count=500 conv=notrunc || true
      sync
    '';
  };

  # Pools an attacker could build from a stolen, genuinely signed entry.
  hostile = mode: inVM "mistral-hostile-${mode}" {
    size = "1G";
    script = ''
      ${pool}
      zfs create rpool/crypt
      zfs create -o mountpoint=legacy rpool/crypt/nix
      ${if mode == "plaintext" then ''
        # Same names, no encryption: would the passphrase be handed over?
        zfs create -o mountpoint=legacy rpool/crypt/root
        # Another dataset the user can really unlock, to get a passphrase in.
      '' else ''
        echo "correct horse" | zfs create -o mountpoint=legacy -o encryption=on -o keyformat=passphrase -o keylocation=prompt rpool/crypt/root
      ''}
      mkdir -p /mnt; mount -t zfs rpool/crypt/nix /mnt
      e=/mnt/var/mistral/entries; mkdir -p $e /mnt/store
      cp ${disk}/1.json ${disk}/1.sig $e/
      for f in $(grep -o '/nix/store/[^"]*' $e/1.json | grep -v ' '); do
        mkdir -p /mnt/$(dirname ''${f#/nix/}); cp $f /mnt/''${f#/nix/}
      done
      ${lib.optionalString (mode == "tampered") ''
        for f in $(find /mnt/store -name 'bzImage'); do chmod u+w $f; printf X >> $f; done
      ''}
      zfs set org.mistral:entries=on rpool/crypt/nix
      find /mnt -type f | xargs ls -l
      umount /mnt; zpool export rpool
    '';
  };

  # The same image on systemd's own stub. The attacks have to work on this one, or the test
  # that they fail on ours would prove nothing.
  control = pkgs.runCommand "control.efi" { nativeBuildInputs = [ pkgs.sbsigntool pkgs.systemdUkify ]; } ''
    stub=${pkgs.systemd}/lib/systemd/boot/efi/linuxx64.efi.stub
    sed "s#^Stub *=.*#Stub=$stub#" ${image.config.boot.uki.configFile} > conf
    ukify build --config=conf --output=u.efi
    sbsign --key ${./keys/db.key} --cert ${./keys/db.pem} --output $out u.efi
  '';
  image = target.config.boot.loader.mistral.image;

  # Everything vm.py needs, in one directory.
  bundle = pkgs.linkFarm "mistral-test-bundle" {
    inherit disk ext4 luks damaged firmware control;
    luks-twin = luksTwin;
    luks-lvm = luksDisk { lvm = true; system = targetLuksLvm; };
    plaintext = hostile "plaintext";
    tampered = hostile "tampered";
  };

  gpuImage = gpu: mkImage { inherit gpu; trustedKeys = [ (lib.fileContents ./keys/signing.pub) ]; };

  # Firmware that trusts only the test certificate.
  firmware = pkgs.runCommand "mistral-test-firmware" { nativeBuildInputs = [ pkgs.python3Packages.virt-firmware ]; } ''
    mkdir $out
    cp ${pkgs.OVMFFull.fd}/FV/OVMF_CODE*.fd $out/ && ls ${pkgs.OVMFFull.fd}/FV
    g=6d697374-7261-6c00-0000-000000000000
    virt-fw-vars --input ${pkgs.OVMFFull.fd}/FV/OVMF_VARS.fd --output $out/vars.fd --secure-boot \
      --set-pk $g ${./keys/db.pem} --add-kek $g ${./keys/db.pem} --add-db $g ${./keys/db.pem}
  '';
in
{
  inherit bundle target toplevel image fleetDisk;
  # The whole menu for a USB stick, unsigned. No key fits the fingerprint in it, so
  # it lists no NixOS system.
  sticks = lib.mapAttrs' (_: gpu: lib.nameValuePair "usb-${gpu}" (pkgs.runCommand "mistral-usb-${gpu}" { } ''
    mkdir -p $out/EFI/BOOT
    cp ${mkImage { inherit gpu; singleFile = true; trustedKeys = [ "v2-${lib.fixedWidthString 43 "A" ""}=" ]; }}/mistral.efi $out/EFI/BOOT/BOOTX64.EFI
  '')) (lib.genAttrs [ "amd" "intel" "nvidia" "none" ] lib.id);
  images = lib.genAttrs [ "amd" "intel" "nvidia" "none" ] gpuImage;
  checks = { inherit (parts) core ui view stub; };
}
