{config, pkgs, lib, user, userApps, ... }:
let
  calendarTui = userApps.calendarTui;
  msga = pkgs.callPackage ../../packages/msga.nix { };
  syncUsbLinks = pkgs.writeShellScript "sync-usb-links" ''
    set -eu
    export PATH=${lib.makeBinPath [ pkgs.coreutils pkgs.util-linux ]}
    exec 9>"''${XDG_RUNTIME_DIR}/usb-home-links.lock"
    flock 9
    media="/run/media/${user}"
    home="/home/${user}"

    # Only remove links with our prefix and the matching target; never replace files.
    for link in "$home"/USB\ -\ *; do
      [ -L "$link" ] || continue
      name="''${link##*/USB - }"
      target="$media/$name"
      [ "$(readlink -- "$link")" = "$target" ] || continue
      mountpoint -q -- "$target" || rm -- "$link"
    done
    for target in "$media"/*; do
      [ -d "$target" ] || continue
      mountpoint -q -- "$target" || continue
      name="''${target##*/}"
      ln -s -- "$target" "$home/USB - $name" 2>/dev/null || true
    done
  '';

in
{
  imports =
    [
      ../../modules/home_manager/audio.nix
      ../../modules/home_manager/yazi.nix
      ../../modules/home_manager/zsh.nix
      ../../modules/home_manager/taskwarrior.nix
      ../../modules/home_manager/codex-shortcuts.nix
      ../../modules/home_manager/t3-settings.nix
      ../../modules/home_manager/t3-history-backup.nix
      ../../modules/home_manager/hyprland.nix
      ../../modules/home_manager/minecraft.nix
      ../../modules/home_manager/waybar.nix
      ../../modules/home_manager/notifications.nix
      ../../modules/home_manager/rofi.nix
      ../../modules/home_manager/brave.nix
      ../../modules/home_manager/hypridle.nix
      ../../modules/home_manager/zed.nix
      ../../modules/home_manager/filepicker.nix
      ../../modules/home_manager/ghostty.nix
      ../../modules/home_manager/system-monitors.nix
      ../../modules/home_manager/gc.nix
      ../../modules/home_manager/topspin.nix
    ];

  home.stateVersion = "25.05";
  # The old writable Waybar and wallet files predate their managed symlinks.
  # Preserve them before Home Manager checks for collisions. `run` also keeps
  # this migration read-only during a Home Manager dry run.
  home.activation.adoptDesktopConfigs = lib.hm.dag.entryBefore [ "checkLinkTargets" ] ''
    run ${pkgs.coreutils}/bin/env PATH=${lib.makeBinPath [ pkgs.coreutils ]} \
      ${pkgs.bash}/bin/bash ${../../artifacts/scripts/adopt-desktop-configs.sh} \
      ${lib.escapeShellArg config.xdg.configHome} ${lib.escapeShellArg config.xdg.stateHome}
  '';
  # One wake-up every thirty minutes; the app refreshes the full cache hourly.
  systemd.user.services.calendar-tui-sync = {
    Unit.Description = "Sync CMU Google Calendar cache";
    Service = {
      Type = "oneshot";
      ExecStart = "${calendarTui}/bin/calendar-tui --sync";
      TimeoutStartSec = "10min";
      UMask = "0077";
    };
  };
  systemd.user.timers.calendar-tui-sync = {
    Unit.Description = "Refresh CMU calendar every thirty minutes";
    Timer = {
      OnCalendar = "*-*-* *:0/30:00";
      Persistent = true;
      AccuracySec = "15s";
    };
    Install.WantedBy = [ "timers.target" ];
  };
  xdg.configFile."bat/config".source = ../../artifacts/bat.conf;
  xdg.configFile."com.github.johnfactotum.Foliate/themes/foliate-gruvbox.json".source = ../../artifacts/foliate-gruvbox.json;

  # MsgA writes its own user-level launcher on startup. Its generated Exec line
  # points past the Nix wrapper at the raw static binary, which then crashes
  # because it cannot find xkeyboard-config. Own the higher-priority launcher
  # here so app launches keep going through the wrapper.
  home.file.".local/share/applications/msga.desktop" = {
    force = true;
    text = ''
      [Desktop Entry]
      Name=MSGA
      Comment=Fast native Slack client
      Exec=${msga}/bin/msga %u
      Icon=msga
      Type=Application
      Categories=Network;InstantMessaging;
      StartupWMClass=msga
      MimeType=x-scheme-handler/msga;
    '';
  };

  xdg.desktopEntries = {
      reading = {
        name = "Reading";
        genericName = "Reading";
        exec = ''${pkgs.kdePackages.okular}/bin/okular "/home/${user}/Documents/books/The_Greatest_Story_Ever_Told-Bear_Grylls.pdf"'';
        icon = "okular";
        categories = [];
        settings = {
          Keywords = "Reading";
        };
      };
    };
  xdg.configFile."kwalletrc".text = ''
      [Wallet]
      Enabled=false
      First Use=false
  '';

  # For USB Drive autodetection
  services.udiskie = {
      enable = true;
      automount = true;
      tray = "never";
      settings = {
          # workaround for
          # https://github.com/nix-community/home-manager/issues/632
          program_options = {
              # replace with your favorite file manager
              file_manager = "${pkgs.nemo-with-extensions}/bin/nemo";
              event_hook = "${syncUsbLinks}";
          };
      };
  };

  # This Hyprland session does not start graphical-session.target.
  systemd.user.services.udiskie = {
    Install.WantedBy = lib.mkForce [ "default.target" ];
    Unit.After = lib.mkForce [ ];
    Unit.PartOf = lib.mkForce [ ];
    Service.Restart = "on-failure";
    Service.ExecStartPost = "${syncUsbLinks}";
  };
}
