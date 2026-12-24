{ config, pkgs, lib, ... }:
let
  hypr = config.programs.hyprland.package;
  lua = pkgs.runCommand "hyprland.lua" {} ''
    export HOME=$TMPDIR XDG_RUNTIME_DIR=$TMPDIR/runtime
    mkdir -m700 "$XDG_RUNTIME_DIR"
    cp ${../../artifacts/hypr/hyprland.lua} "$out"
    ${hypr}/bin/Hyprland --verify-config -c "$out" >check.log 2>&1 || { cat check.log; exit 1; }
    grep -Fx 'config ok' check.log || { cat check.log; exit 1; }
  '';
  session = pkgs.runCommand "aragorn-hyprland-session" {
    passthru.providedSessions = [ "hyprland" ];
  } ''
    mkdir -p "$out/share/wayland-sessions"
    substitute ${hypr}/share/wayland-sessions/hyprland.desktop \
      "$out/share/wayland-sessions/hyprland.desktop" \
      --replace-fail 'Exec=${hypr}/bin/start-hyprland' \
        'Exec=${hypr}/bin/start-hyprland -- --config ${lua}'
  '';
in {
  services.displayManager.sessionPackages = lib.mkForce [ session ];
}
