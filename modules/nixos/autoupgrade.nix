# Update all flake inputs daily, and keep the old configuration unless the new
# one builds, passes the VM tests, and runs properly. Never reboots by itself.
# The steps are described in artifacts/scripts/nixos-nightly-upgrade.py.
#
#   Run it now:  sudo touch /var/lib/nixos-upgrade/force && sudo systemctl start nixos-upgrade
#   Follow it:   journalctl -fu nixos-upgrade
{ config, pkgs, lib, user, inputs, ... }:
let
  cfg = config.nightlyUpgrade;
  python = "${pkgs.python3}/bin/python3";
  script = ../../artifacts/scripts/nixos-nightly-upgrade.py;
  settings = (pkgs.formats.json { }).generate "nightly-upgrade.json" cfg;
  # The user service runs this for a new notice and at each login.
  showNotice = pkgs.writeShellApplication {
    name = "nixos-upgrade-notify";
    runtimeInputs = with pkgs; [ coreutils glib jq libnotify ];
    text = ''
      notice=/var/lib/nixos-upgrade/notice.json
      seen="$HOME/.local/state/nixos-upgrade-notice"
      [[ -r $notice ]] || exit 0
      id=$(jq -r .id "$notice")
      [[ -r $seen && $(< "$seen") == "$id" ]] && exit 0
      # At login the notification daemon starts later than this service.
      gdbus wait --session --timeout 300 org.freedesktop.Notifications
      notify-send --urgency=critical --app-name=nixos-upgrade --icon=system-software-update \
        "$(jq -r .title "$notice")" "$(jq -r .body "$notice")"
      mkdir -p "$(dirname "$seen")"
      printf '%s' "$id" > "$seen"
    '';
  };
  service = {
    environment = config.nix.envVars // {
      HOME = "/root";
      NIGHTLY_UPGRADE_CONFIG = settings;
    };
    path = with pkgs; [
      config.nix.package gitMinimal config.programs.ssh.package curl coreutils
      util-linux config.systemd.package
    ];
  };
in {
  imports = [ ./boot-fallback.nix ];

  options.nightlyUpgrade = lib.mkOption {
    type = (pkgs.formats.json { }).type;
    description = "Settings for nixos-nightly-upgrade.py.";
  };

  config = {
    nightlyUpgrade = lib.mapAttrs (_: lib.mkDefault) {
      inherit user;
      host = config.networking.hostName;
      checkout = "/etc/nixos";
      startHour = 4;
      staleDays = 5;
      checks = [ "desktop" ];
      probeUrls = [ "https://github.com" "https://cache.nixos.org/nix-cache-info" ];
      prepare = [
        python ../../artifacts/scripts/t3-settings-sync.py "sync"
        "--userdata" "/home/${user}/.t3/userdata" "--if-present"
      ];
      # If one of these ran before the switch, it must run after it.
      criticalUnits = [
        "NetworkManager.service" "systemd-resolved.service" "wpa_supplicant.service"
        "dbus-broker.service" "systemd-logind.service" "polkit.service" "nscd.service"
        "greetd.service" "bluetooth.service" "home-manager-${user}.service"
      ];
      criticalUserUnits = [
        "pipewire.service" "wireplumber.service" "swaync.service" "xdg-desktop-portal.service"
      ];
      minFreeMemory = 4500; # MB. The evaluator and the VM each need about 3 GB.
      networkWait = 180;
      healthWait = 120;
      healthInterval = 10;
    };

    # Updates start from the configuration that is running, not from whatever is
    # half-finished in the checkout. The private module is not included.
    system.systemBuilderCommands = "ln -s ${inputs.self} $out/config-source";

    systemd.services.nixos-upgrade = lib.recursiveUpdate service {
      description = "Test and apply NixOS updates";
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      # This service performs the switch, so the switch must not restart it.
      restartIfChanged = false;
      unitConfig.X-StopOnRemoval = false;
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${python} ${script}";
        StateDirectory = "nixos-upgrade";
        TimeoutStartSec = "4h";
        # If memory runs out, lose a build rather than the desktop.
        OOMScoreAdjust = 900;
        OOMPolicy = "continue";
        Nice = 10;
        IOSchedulingClass = "idle";
      };
    };

    # The script does one finished attempt per day, from 4am. Hourly starts let
    # it retry after being asleep, offline, or on battery, without waking up.
    systemd.timers.nixos-upgrade = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = "hourly";
        AccuracySec = "1min";
        Persistent = true;
      };
    };

    systemd.services.nixos-upgrade-after-boot = lib.recursiveUpdate service {
      description = "Report a fallback to an older NixOS configuration";
      wantedBy = [ "multi-user.target" ];
      restartIfChanged = false;
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;  # Once per boot, not at every switch.
        ExecStart = "${python} ${script} --after-boot";
        StateDirectory = "nixos-upgrade";
      };
    };

    systemd.user.services.nixos-upgrade-notify = {
      description = "Show NixOS update problems";
      wantedBy = [ "default.target" ];
      unitConfig.ConditionUser = user;
      serviceConfig = {
        Type = "exec";
        ExecStart = lib.getExe showNotice;
      };
    };

    # Builds and store cleanup roughly double the power draw, so skip them on
    # battery. nix-optimise already has this condition upstream.
    systemd.services.nix-gc.unitConfig.ConditionACPower = true;

    nix.gc = {
      automatic = true;
      dates = "weekly";
      options = "--delete-older-than 30d";
    };
    nix.optimise.automatic = true;
  };
}
