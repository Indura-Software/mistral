# From the kernel to systemd.
#
# NixOS would first run a small system of its own that can find and mount any kind of
# disk. Here there is only one thing to mount: the large file beside the signed one,
# or with `singleFile` inside it. A short script does that in a fraction of the time,
# and has far less that an unsigned disk could influence.
{ config, lib, pkgs, ... }:
let
  cfg = config.mistral;
  modules = config.system.build.mistralModules;

  # Writes to `paths` everything that `roots` need, with the replacements of trim.nix
  # in the place of the originals. closureInfo alone would still include what only an
  # original needs, so this follows the references itself. Sorted, so that the same
  # files always give the same image.
  replacements = config.system.build.replacements;
  listPaths = roots: ''
    cat > replacements << 'END'
    ${lib.concatMapStringsSep "\n" (r: "${r.original} ${r.replacement}") replacements}
    END
    # The format of `registration`, for each path: the path, its hash, size and origin,
    # how many others it needs, and those, each on a line of its own.
    awk -v roots='${toString roots}' '
      FILENAME == "replacements" { from[$1] = $2; next }
      !left { if (++line == 1) path = $0; if (line == 5) { known[path] = 1; left = $0; line = 0 }; next }
      { needs[path] = needs[path] " " $0; left-- }
      END {
        n = split(roots, todo, " ")
        for (i = 1; i <= n; i++) seen[todo[i]] = 1
        for (i = 1; i <= n; i++) {
          path = source = todo[i]
          if (path in from) { path = source = from[path]; sub("/[^/]*$", "", path) }
          if (!(path in known)) { print "not in the list: " path > "/dev/stderr"; exit 1 }
          file = source; sub(".*/", "", file)
          print file, source
          count = split(needs[path], next_, " ")
          for (j = 1; j <= count; j++) if (!(next_[j] in seen)) { seen[next_[j]] = 1; todo[++n] = next_[j] }
        }
      }' replacements ${pkgs.closureInfo { rootPaths = roots ++ map (r: dirOf r.replacement) replacements; }}/registration > unsorted
    sort unsorted | cut -d ' ' -f 2 > paths
  '';
  pack = "SOURCE_DATE_EPOCH=0 mksquashfs $(cat todo) $out/squashfs -no-hardlinks -keep-as-directory -all-root -root-mode 0755 -processors $NIX_BUILD_CORES";
  compress = "-b 1048576 -comp zstd -Xcompression-level 19";
  squashfs = name: pkgs.runCommand name {
    __structuredAttrs = true;
    # The image contains these paths instead of needing them in the store. Without
    # this, Nix would find their names in it and copy everything along twice.
    unsafeDiscardReferences.out = true;
    nativeBuildInputs = [ pkgs.squashfs-tools pkgs.openssl ];
  };

  # Compressing takes the longest part of a rebuild. The large packages hardly ever
  # change, so they are packed once by themselves, and the rest is added to that.
  large = squashfs "mistral-large" ''
    mkdir $out
    ${listPaths ([ pkgs.webkitgtk_6_0 config.systemd.package config.hardware.firmware modules ]
      ++ lib.optionals config.hardware.graphics.enable [ config.hardware.graphics.package pkgs.ghostty ])}
    cp paths todo
    ${pack} ${compress}
    mv paths $out/
  '';
  store = squashfs "mistral-store" ''
    mkdir $out
    ${listPaths [ systemd ]}
    if grep -vxFf paths ${large}/paths; then
      echo "The image does not need these, so nothing can be added to the large packages."
      cp paths todo
      ${pack} ${compress}
    else
      cp --no-preserve=mode ${large}/squashfs $out/
      grep -vxFf ${large}/paths paths > todo
      ${pack} -no-recovery
    fi

    # What `load` checks the file with (view/load.c): the hashes of its pieces go at its
    # end, and only the hash of those has to be in the signed file.
    f=$out/squashfs
    size=$(stat -c %s $f)
    split -b 256K --filter='openssl dgst -sha256 -binary' $f > list
    cat list >> $f
    top=$(sha256sum < list | cut -d ' ' -f 1)
    echo "$(sha256sum < $f | cut -d ' ' -f 1).img $size $top" > $out/large
    # `load` has two hash functions of its own. A mistake in either would leave a menu
    # that does not start, so both have to accept this file now.
    for p in "" -p; do
      ${load}/bin/load $p $f copy $size $top
      cmp -n $size $f copy; rm -f copy
    done
  '';

  # What NixOS does between mounting its files and starting systemd. Its own script is
  # slower, because it also covers containers, installers and running systems.
  systemd = pkgs.writeScript "start-systemd" ''
    #!${pkgs.runtimeShell}
    system=${config.system.build.toplevel}
    export PATH=${pkgs.coreutils}/bin HOME=/root
    # Reading files and loading the graphics driver take the longest, so both begin now,
    # in the background. If the driver fails to load here, systemd-modules-load tries
    # again, and it waits for one that is still loading.
    nice -n 5 ${pkgs.findutils}/bin/xargs -a ${config.system.build.ahead} -n 1 -P 6 cat < /dev/null > /dev/null 2>&1 &
    ${lib.optionalString (cfg.gpuModules != [ ]) ''
      echo -n ${config.hardware.firmware}/lib/firmware > /sys/module/firmware_class/parameters/path
      ${pkgs.kmod}/bin/modprobe -d ${modules} -C ${config.system.build.etc}/etc/modprobe.d -a -q ${toString cfg.gpuModules} < /dev/null > /dev/null 2>&1 &
    ''}
    mkdir -m 1777 /tmp
    mkdir -m 0700 /root
    $system/activate
    ln -sfn $system /run/booted-system
    exec -c $system/systemd/lib/systemd/systemd
  '';

  init = pkgs.writeScript "init" ''
    #!/bin/busybox sh
    b=/bin/busybox
    failed() {
      # To the kernel's log, which appears on every console. /dev/console is only one of
      # them, and may be a serial port.
      echo "<2>Mistral could not start: $1. Restarting in 30 seconds." > /dev/kmsg
      $b sleep 30
      $b reboot -f
    }
    $b mkdir -p /dev /proc /sys /new
    $b mount -t devtmpfs none /dev || failed "no devices"
    $b mount -t proc none /proc
    $b mount -t sysfs none /sys
    for m in loop squashfs; do
      $b modprobe $m || failed "$m"
    done
    # Large pages: with small ones, the kernel takes longer to hand out the memory than the
    # disk to fill it.
    $b mkdir -p /memory
    $b mount -t tmpfs -o mode=0700,huge=always none /memory || $b mount -t tmpfs -o mode=0700 none /memory || failed "no memory"
    ${if cfg.singleFile then "file=/store.squashfs" else ". /find; file=/memory/squashfs"}
    $b mount -t tmpfs -o mode=0755 none /new || failed "no memory"
    $b mkdir -p /new/nix/store /new/proc /new/sys /new/dev /new/run
    $b mount -t squashfs -o loop,ro,nosuid,nodev,threads=multi $file /new/nix/store || failed "its files"
    # Hides it from the system that starts now. The mount above keeps the file itself.
    $b umount -l /memory
    $b umount /dev /proc /sys
    $b mount -t devtmpfs none /new/dev
    $b mount -t proc none /new/proc
    $b mount -t sysfs none /new/sys
    $b mount -t tmpfs -o mode=0755 none /new/run
    exec $b switch_root /new ${builtins.unsafeDiscardStringContext "${systemd}"}
  '';

  # Copies the large file to memory and checks the copy. Static, because there are no
  # libraries yet: they are in that file.
  load = pkgs.pkgsStatic.runCommandCC "mistral-load" { } ''
    mkdir -p $out/bin
    $CC -O2 -Wall -Wextra -Werror -static -pthread ${../../view/load.c} -o $out/bin/load
  '';
  find = pkgs.writeText "find" ''
    read -r name size top < /large
    short="its second file ($($b cut -c 1-8 /large)...img)"
    problem="$short is missing"

    try() {
      $b mount -t vfat -o ro,nosuid,nodev,noexec "/dev/$1" /esp 2> /dev/null || return 1
      ok=
      for f in /esp/EFI/mistral/$name /esp/EFI/BOOT/$name; do
        [ -f "$f" ] || continue
        if /load "$f" /memory/squashfs $size $top; then ok=1; break; fi
        problem="$short is damaged"
      done
      $b umount /esp
      [ "$ok" ]
    }

    $b mkdir -p /esp /efivars
    for m in vfat nls_cp437 nls_iso8859_1 efivarfs sd_mod mmc_block; do $b modprobe $m; done
    # The stub notes which partition the signed file came from.
    $b mount -t efivarfs none /efivars
    from=$($b tr -d '\0' < /efivars/StubDevicePartUUID-4a67b082-0a4c-41cf-b6c7-440b29bb8c4f | $b tail -c 36 | $b tr A-Z a-z)
    $b umount /efivars

    # That one first. The others get a turn if the file is not on it, or if it has not
    # appeared after a few seconds: another disk of a mirror has the file too. Any disk
    # will do, because the hash decides. Times are in seconds since Linux began.
    others= tried= again=10
    [ "$from" ] || others=1
    until [ "$ok" ]; do
      # Drivers for whatever has turned up since: disks behind controllers take a
      # moment. Those of disks first (PCI class 01). Meanwhile the search goes on,
      # because the disk can be there already, with a driver in the kernel.
      if [ ! -e /loading ]; then
        : > /loading
        {
          $b cat $($b find /sys/devices -name modalias) 2> /dev/null | $b sort -u > /aliases
          $b grep '^pci:.*bc01' /aliases | $b xargs $b modprobe -a -q 2> /dev/null
          $b xargs $b modprobe -a -q < /aliases 2> /dev/null
          $b rm /loading
        } &
      fi
      for d in /sys/class/block/*; do
        n=''${d##*/}
        case $n in loop* | ram* | zram* | sr* | dm-* | md*) continue ;; esac
        case " $tried " in *" $n "*) continue ;; esac
        [ -b "/dev/$n" ] || continue
        if $b grep -qix "PARTUUID=$from" $d/uevent; then others=1; elif [ ! "$others" ]; then continue; fi
        tried="$tried $n"
        try "$n" && break
      done
      [ "$ok" ] && break
      read -r now _ < /proc/uptime; now=''${now%.*}
      [ $now -lt 4 ] || others=1
      # A second look, in case reading failed only once.
      [ $now -lt $again ] || { tried= again=99; }
      [ $now -lt 20 ] || failed "$problem"
      $b usleep 10000
    done
    # The drivers that are still loading are read from this first stage, which is gone
    # after this.
    wait
  '';

  # systemd reads all of its units first. NixOS keeps each in a package of its own, all
  # over the image, and reading one means unpacking the megabyte around it. Copied
  # together into one place, they are read in one go.
  units = pkgs.runCommand "mistral-units" { } ''
    cp -dR --no-preserve=mode ${config.environment.etc."systemd/system".source}/. $out
    # Without a change to make, sed still puts a file in the place of the link.
    find $out -type l -lname '/nix/store/*' -xtype f -exec sed -i "" {} +
  '';

  # /etc, worked out in advance: links, and the few files that have to be real ones,
  # because they have an owner or permissions. NixOS does this with a Perl script at
  # every start, and here that would be the only use of Perl. The accounts come first,
  # because the other files can belong to them.
  etc = pkgs.runCommand "mistral-etc" { } ''
    mkdir -p $out/links; touch $out/copies
    cd ${config.system.build.etc}/etc
    find . -type l -printf '%P\n' | sort | while read -r f; do
      if [ ! -e "$f.mode" ]; then
        mkdir -p "$out/links/$(dirname "$f")"; ln -s "/etc/static/$f" "$out/links/$f"
      elif [ "$(cat "$f.mode")" = direct-symlink ]; then
        mkdir -p "$out/links/$(dirname "$f")"; ln -s "$(readlink "$f")" "$out/links/$f"
      else
        echo "install -D -m $(cat "$f.mode") -o $(cat "$f.uid") -g $(cat "$f.gid") '/etc/static/$f' '/etc/$f'"
      fi
    done > $TMPDIR/all
    grep -E "'/etc/(passwd|group)'$" $TMPDIR/all > $out/copies
    grep -vE "'/etc/(passwd|group)'$" $TMPDIR/all >> $out/copies
  '';
in
{
  config = {
    boot.initrd.enable = false;
    boot.loader.grub.enable = false;
    fileSystems."/" = { device = "none"; fsType = "tmpfs"; options = [ "mode=0755" ]; };

    system.build = { inherit store; };
    system.build.start = pkgs.makeInitrdNG {
      # Nearly all of it is compressed already, or small. Unpacking would cost more
      # time than reading less saves.
      compressor = "cat";
      contents = [
        { source = init; target = "/init"; }
        { source = "${pkgs.pkgsStatic.busybox}/bin/busybox"; target = "/bin/busybox"; }
        # The kernel runs this path when it needs a module itself.
        { source = "${pkgs.pkgsStatic.busybox}/bin/busybox"; target = "/sbin/modprobe"; }
        { source = "${modules}/start/lib/modules"; target = "/lib/modules"; }
      ] ++ (if cfg.singleFile then [
        { source = "${store}/squashfs"; target = "/store.squashfs"; }
      ] else [
        { source = find; target = "/find"; }
        { source = "${load}/bin/load"; target = "/load"; }
        { source = "${store}/large"; target = "/large"; }
      ]);
    };

    # The accounts too are made with the image. NixOS normally does it at every start,
    # to keep IDs stable across updates. Nothing here outlives a restart, so there is
    # nothing to keep them stable for.
    services.userborn = { enable = true; static = true; };
    system.activationScripts.etc = lib.mkForce {
      deps = [ "specialfs" ];
      text = ''
        mkdir -p /etc
        ln -sfn ${config.system.build.etc}/etc /etc/static
        cp -dR --no-preserve=mode ${etc}/links/. /etc/
        . ${etc}/copies
        ln -sfn ${units} /etc/systemd/system
        touch /etc/NIXOS
      '';
    };
  };
}
