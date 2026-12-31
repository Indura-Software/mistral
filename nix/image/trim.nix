# Leaves out what packages bring along and nothing here uses. All of the menu is read
# and checked at every start, so size is time.
#
# Compiling the packages without those parts would be cleaner, but then WebKit and
# most others would have to be compiled here instead of downloaded.
{ pkgs, lib, ... }:
let
  # Each replacement holds one directory with the name of the original, and start.nix
  # puts that in the image in its place. So nothing that points to the original has
  # to change. (nixpkgs' replaceDependencies rewrites every such package instead,
  # which made rebuilds much slower.)
  name = original: builtins.unsafeDiscardStringContext (baseNameOf original.outPath);
  replace = original: replacement: {
    original = builtins.unsafeDiscardStringContext original.outPath;
    replacement = "${replacement}/${name original}";
  };
  empty = original: replace original (pkgs.runCommand "empty-${original.name}" { } "mkdir -p $out/${name original}");

  # Only these libraries of a package. `extra` can add stand-ins for others to $lib.
  only = original: libraries: extra: replace original (pkgs.runCommandCC "only-${original.name}" { NIX_NO_SELF_RPATH = true; } ''
    lib=$out/${name original}/lib
    mkdir -p $lib
    cd ${original}/lib
    ${lib.optionalString (libraries != "") "cp -P ${libraries} $lib/"}
    chmod -R u+w $out
    cd $TMPDIR
    ${extra}
    # In the image there is no such path.
    if grep -rqF "$(basename $out)" $out; then echo "a library points to $out"; exit 1; fi
  '');
in
{
  config = {
    system.build.replacements =
      # Scripts, tools for dictionaries, sound fonts, codec tables, NFS, DNS.
      map empty [ pkgs.python3 pkgs.perl pkgs.freepats pkgs.isocodes pkgs.nfs-utils pkgs.hwdata pkgs.gst_all_1.gst-plugins-good pkgs.host ]
      ++ [
        # GTK links to one of its libraries. The rest is plugins, for cameras,
        # broadcasting and the like, and all of ffmpeg.
        (only (lib.getLib pkgs.gst_all_1.gst-plugins-bad) "libgstplay-1.0.so*" "")
        # Some packages link to this second, smaller systemd, for two libraries.
        (only (lib.getLib pkgs.systemdMinimal) "libsystemd.so* libudev.so*" "")
        # Speech. The voices are most of it, and WebKit does not start without them,
        # so there are empty ones. view/src/main.rs turns speech off, so nothing ever
        # asks for one.
        (only (lib.getLib pkgs.flite) "libflite.so* libflite_usenglish.so* libflite_cmulex.so*" ''
          for v in awb kal rms slt; do
            echo "static char none[4096]; void *register_cmu_us_$v(const char *d) { return none; } void unregister_cmu_us_$v(void *v) { }" > $v.c
            $CC -shared -O2 -Wl,-soname,libflite_cmu_us_$v.so.1 $v.c -o $lib/libflite_cmu_us_$v.so.1
          done
        '')
        # Sound. Programs link to it, so its functions are there but do nothing.
        (only (lib.getLib pkgs.libpulseaudio) "" ''
          echo 'PULSE_0 { *; };' > versions
          for l in libpulse libpulse-simple; do
            nm -D --defined-only ${lib.getLib pkgs.libpulseaudio}/lib/$l.so.0 | sed -nE 's/.* T ([a-z0-9_]+)@.*/void *\1(void) { return 0; }/p' > $l.c
            grep -q pa_ $l.c
            $CC -shared -O2 -Wl,-soname,$l.so.0 -Wl,--version-script=versions $l.c -o $lib/$l.so.0
          done
        '')
      ];
    documentation.man.enable = false;
    # NixOS puts more here than is needed. These are the ones that the recovery
    # terminal does not already bring itself (session.nix).
    environment.corePackages = lib.mkForce (with pkgs; [
      acl attr bashInteractive bzip2 cpio diffutils getent gnupatch gzip procps time which xz stdenv.cc.libc
    ]);
  };
}
