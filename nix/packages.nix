{ pkgs }:
let
  inherit (pkgs) lib;
  src = dir: files: lib.fileset.toSource {
    root = dir;
    fileset = lib.fileset.unions files;
  };

  # Compiles the libraries in a build of their own. They take most of the time, and this
  # way only a change to Cargo.toml, Cargo.lock or Rust itself compiles them again.
  rustPackage = dir: args:
    let
      lockFile = dir + "/Cargo.lock";
      vendor = pkgs.rustPlatform.importCargoLock { inherit lockFile; };
      manifest = [ (dir + "/Cargo.toml") lockFile ];
      common = args // {
        version = (lib.importTOML (dir + "/Cargo.toml")).package.version;
        cargoDeps = vendor;
        # Cargo compiles a library again if its source has moved, and nixpkgs unpacks it
        # to a new folder for every build. So point Cargo at the one in the store.
        postPatch = ''
          sed -i 's#^directory = .*#directory = "${vendor}"#' ../.cargo/config.toml
          grep -qF '${vendor}' ../.cargo/config.toml
        '';
        # Panic messages contain the path of the source. Nix would find it in the program,
        # and put the source of every library in the image.
        RUSTFLAGS = "--remap-path-prefix=${vendor}=/crates";
        # The same for the C of aws-lc-sys.
        NIX_CFLAGS_COMPILE = "-ffile-prefix-map=${vendor}=/crates";
        # nixpkgs would swap in its own build of libraries such as AWS-LC, in whatever
        # version it has. For the code that checks signatures, use the one in Cargo.lock.
        dontCargoUseSystemLibs = true;
      };
      libraries = pkgs.rustPlatform.buildRustPackage (common // {
        pname = "${args.pname}-libraries";
        src = src dir manifest;
        # Cargo cannot compile only the libraries, so there is an empty program in the
        # place of ours. It has to be of the same kind, with a library and programs or
        # without, because Cargo compiles the libraries differently for each.
        preBuild = ''
          mkdir -p src/bin
          echo 'fn main() {}' | tee src/main.rs > src/bin/empty.rs
          ${lib.optionalString (lib.pathExists (dir + "/src/lib.rs")) "rm src/main.rs; touch src/lib.rs"}
        '';
        # Without the empty program itself, or Cargo would take it for ours, already
        # compiled.
        installPhase = ''
          rm -rf target/*/release-tmp
          find target -depth -path '*/.fingerprint/${args.pname}-*' -delete
          mv target $out
        '';
        dontFixup = true;
      });
    in
    pkgs.rustPlatform.buildRustPackage (common // {
      src = src dir (manifest ++ [ (dir + "/src") ]);
      # With their times, or Cargo would think that everything has changed.
      preBuild = "cp -r --preserve=timestamps --no-preserve=mode ${libraries} target; find target -path '*/build/*' -type f -name 'build-script-*' -exec chmod +x {} +";
      disallowedReferences = [ vendor libraries ];
      passthru = { inherit libraries; };
    });
in
rec {
  core = rustPackage ../core { pname = "mistral-core"; };

  view = rustPackage ../view {
    pname = "mistral-view";
    nativeBuildInputs = [ pkgs.pkg-config ];
    buildInputs = with pkgs; [ webkitgtk_6_0 gtk4 libsoup_3 ];
  };

  keys = import ./keys.nix { inherit pkgs core; };

  ui = mkUi null;

  # `components` is a folder that replaces ui/src/custom, or null.
  mkUi = components: pkgs.buildNpmPackage {
    pname = "mistral-ui";
    version = "0.1.0";
    src = src ../ui [
      ../ui/package.json ../ui/package-lock.json ../ui/tsconfig.json
      ../ui/vite.config.ts ../ui/index.html ../ui/src ../ui/test
    ];
    npmDeps = pkgs.importNpmLock { npmRoot = ../ui; };
    npmConfigHook = pkgs.importNpmLock.npmConfigHook;
    postPatch = lib.optionalString (components != null) ''
      rm -r src/custom
      cp -r --no-preserve=mode ${components} src/custom
    '';
    doCheck = true;
    checkPhase = "npm test";
    installPhase = ''
      # Every font is there twice, and WebKit takes the .woff2.
      for f in dist/assets/*.woff; do
        for twin in "''${f%-????????.woff}"-????????.woff2; do
          if [ -e "$twin" ]; then rm -f "$f"; fi
        done
      done
      if [ "$(find dist -name 'shippori*.woff' | wc -l)" != 0 ]; then echo "the fonts are still there twice"; exit 1; fi
      cp -r dist $out
    '';
  };

  # systemd-stub, the program at the front of the signed file that starts its kernel,
  # without any input that is not signed. Upstream appends an SMBIOS string to the
  # command line even under Secure Boot, packs loose files from the ESP into the initrd,
  # and accepts an initrd from whatever started it. See docs/SECURITY.md.
  #
  # `--replace-fail` stops the build if an update moves one of these lines, so that none
  # of them can come back unnoticed. The last change is cosmetic: it fills the screen
  # around the logo with the logo's own background instead of black.
  stub = pkgs.systemd.overrideAttrs (old: {
    pname = "mistral-stub";
    outputs = [ "out" ];
    separateDebugInfo = false;
    postPatch = (old.postPatch or "") + ''
      substituteInPlace src/boot/stub.c \
        --replace-fail '        cmdline_append_and_measure_smbios(&cmdline, &parameters_measured);' \
                       '        if (false) cmdline_append_and_measure_smbios(&cmdline, &parameters_measured);' \
        --replace-fail '        load_all_addons(image,' '        if (false) load_all_addons(image,' \
        --replace-fail '        acquire_previous_initrd(initrds);' '        if (false) acquire_previous_initrd(initrds);' \
        --replace-fail '        generate_sidecar_initrds(loaded_image,' '        if (false) generate_sidecar_initrds(loaded_image,'
      substituteInPlace src/boot/splash.c \
        --replace-fail '        if (dib->x < GraphicsOutput->Mode->Info->HorizontalResolution)' \
                       '        if (dib->depth == 24) { background.Blue = pixmap[0]; background.Green = pixmap[1]; background.Red = pixmap[2]; }
        if (dib->x < GraphicsOutput->Mode->Info->HorizontalResolution)'
    '';
    ninjaFlags = [ "src/boot/linuxx64.efi.stub" ];
    doCheck = false;
    doInstallCheck = false;
    installPhase = "install -Dm644 src/boot/linuxx64.efi.stub $out/linuxx64.efi.stub";
    postInstall = "";
    preFixup = "";
    postFixup = "";
    dontFixup = true;
  });
}
