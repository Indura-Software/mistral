# What draws the menu, the browser and the terminal: the graphics card if that works,
# and otherwise the processor, which is slower but always works. Decided at every start,
# because a menu that shows nothing cannot be used to repair itself.
{ config, lib, pkgs, ... }:
let
  cfg = config.mistral;
  # Mesa cannot use NVIDIA's own kernel modules, and NVIDIA's libraries are closed and
  # large.
  opengl = cfg.gpu != "nvidia" && cfg.gpu != "none" && cfg.interface.graphics != "cpu";

  # Only the OpenGL half of Mesa, and of LLVM only the library it loads. The rest is
  # Vulkan, video and compilers, and several times the size.
  mesa = pkgs.runCommand "mistral-mesa" { nativeBuildInputs = [ pkgs.patchelf pkgs.removeReferencesTo ]; } ''
    mkdir -p $out/lib/gbm $out/share/glvnd/egl_vendor.d
    cp -P ${pkgs.mesa}/lib/libEGL_mesa.so.0* ${pkgs.mesa}/lib/libgallium-*.so $out/lib/
    cp -L ${pkgs.mesa}/lib/gbm/dri_gbm.so $out/lib/gbm/
    cp -r ${pkgs.mesa}/share/drirc.d $out/share/
    llvm=$(patchelf --print-rpath $out/lib/libgallium-*.so | tr : '\n' | grep -- '-llvm-')
    cp -L $llvm/$(patchelf --print-needed $out/lib/libgallium-*.so | grep LLVM) $out/lib/
    chmod -R u+w $out
    for f in $(find $out/lib -type f); do
      patchelf --set-rpath "$out/lib:$(patchelf --print-rpath $f | tr : '\n' | grep -vxF -e ${pkgs.mesa}/lib -e $llvm | paste -sd:)" $f
      remove-references-to -t ${pkgs.mesa} -t ''${llvm%/lib} $f
    done
    echo '{"file_format_version":"1.0.0","ICD":{"library_path":"'$out/lib/libEGL_mesa.so.0'"}}' > $out/share/glvnd/egl_vendor.d/50_mesa.json
  '';

  check = pkgs.runCommandCC "mistral-gpu-check" { buildInputs = [ pkgs.libglvnd pkgs.libgbm ]; } ''
    mkdir -p $out/bin
    $CC -O2 -Wall -Werror ${../../view/gpu-check.c} -o $out/bin/gpu-check -lEGL -lgbm
  '';

  cpuEnv = pkgs.writeText "cpu.env" ''
    WLR_RENDERER=pixman
    GSK_RENDERER=cairo
    WEBKIT_SKIA_ENABLE_CPU_RENDERING=1
  '';
  # The last one matters only with `graphics = "gpu"`; `auto` never gets there.
  gpuEnv = pkgs.writeText "gpu.env" ''
    MISTRAL_GPU=1
    WLR_RENDERER=gles2
    GSK_RENDERER=gl
    WLR_RENDERER_ALLOW_SOFTWARE=1
  '';

  ghosttyConfig = pkgs.writeText "ghostty.conf" ''
    title = Recovery terminal
    term = xterm-256color
    font-family = DejaVu Sans Mono
    font-size = 12
    background = 060405
    foreground = f4e8dc
    cursor-color = f08724
    selection-background = f08724
    selection-foreground = 060405
    window-padding-x = 10
    window-padding-y = 10
    window-decoration = none
    window-theme = dark
    resize-overlay = never
    app-notifications = false
    confirm-close-surface = false
    quit-after-last-window-closed = true
    shell-integration = none
    gtk-single-instance = false
    linux-cgroup = never
    auto-update = off
    custom-shader = ${./bloom.glsl}
    custom-shader-animation = false
  '';
in
{
  options.mistral.terminal = lib.mkOption { type = lib.types.functionTo lib.types.package; internal = true; };

  config = {
    hardware.graphics = lib.mkIf opengl { enable = true; package = mesa; };

    # Waits until the graphics card's devices have their names and permissions. Waiting
    # for udev as a whole would include every disk. The driver itself is loaded by now:
    # start.nix began with it.
    systemd.services.mistral-screens = {
      unitConfig.DefaultDependencies = false;
      after = [ "systemd-modules-load.service" "systemd-udevd.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "-${config.systemd.package}/bin/udevadm trigger --settle --subsystem-match=drm";
        TimeoutStartSec = 5;
      };
    };

    systemd.services.mistral-gpu = {
      description = "Choose what draws the screen";
      unitConfig.DefaultDependencies = false;
      wants = [ "mistral-screens.service" ];
      after = [ "mistral-screens.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        RuntimeDirectory = "mistral-gpu";
        ProtectSystem = "strict";
        PrivateNetwork = true;
        # Without PrivateTmp, which would have it wait for all filesystems.
      };
      script = ''
        env=${cpuEnv} found=
        ${lib.optionalString (opengl && cfg.interface.graphics == "auto") ''
          if found=$(timeout 8 ${check}/bin/gpu-check); then env=${gpuEnv}; fi
        ''}
        ${lib.optionalString (opengl && cfg.interface.graphics == "gpu") "env=${gpuEnv}"}
        ln -sfn $env /run/mistral-gpu/env
        [ $env = ${gpuEnv} ] && with="the graphics card" || with="the processor"
        echo "drawing with $with ''${found:+(found: $found)}"
      '';
    };

    systemd.services.mistral-session = {
      wants = [ "mistral-gpu.service" ];
      after = [ "mistral-gpu.service" ];
      serviceConfig = {
        EnvironmentFile = "-/run/mistral-gpu/env";
        # If drawing fails, the menu starts again without the graphics card.
        ExecStopPost = "+${pkgs.writeShellScript "gpu-failed" ''
          [ "$MISTRAL_GPU" = 1 ] || exit 0
          if [ "$SERVICE_RESULT" != success ] || [ -e /run/mistral-session/gpu-failed ]; then
            echo "drawing with the processor from now on"
            ${pkgs.coreutils}/bin/ln -sfn ${cpuEnv} /run/mistral-gpu/env
          fi
        ''}";
      };
    };
    systemd.services.mistral-browser.serviceConfig.EnvironmentFile = "-/run/mistral-gpu/env";
    systemd.services.mistral-terminal.serviceConfig.EnvironmentFile = "-/run/mistral-gpu/env";

    # Two terminals: Ghostty needs OpenGL, and is far too slow without a graphics card.
    # `foot` always draws on the processor.
    mistral.terminal = footConfig: pkgs.writeShellScript "terminal" ''
      ${lib.optionalString opengl ''
        if [ "$MISTRAL_GPU" = 1 ]; then
          ${pkgs.ghostty}/bin/ghostty --config-default-files=false --config-file=${ghosttyConfig} --command="direct:$*" && exit
          echo "Ghostty did not start, using foot"
        fi
      ''}
      exec ${pkgs.foot}/bin/foot -c ${footConfig} "$@"
    '';
  };
}
