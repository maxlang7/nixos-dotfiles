# Daily encrypted copy of T3 Code's history to up. The password and repository
# come from the manual backup in ~/.config/aragorn-backup.
{ pkgs, ... }:
let
  backup = pkgs.writeShellApplication {
    name = "t3-history-backup";
    runtimeInputs = with pkgs; [ coreutils findutils util-linux openssh restic sqlite libnotify systemd ];
    text = builtins.readFile ../../artifacts/scripts/t3-history-backup.sh;
  };
in {
  home.packages = [ backup ];

  systemd.user.services.t3-history-backup = {
    Unit.Description = "Back up T3 Code history to up";
    Service = {
      Type = "oneshot";
      ExecStart = "${backup}/bin/t3-history-backup";
      TimeoutStartSec = "1h";
      UMask = "0077";
    };
  };
  # Checks hourly but uploads once a day, so a day away from home only delays it.
  systemd.user.timers.t3-history-backup = {
    Unit.Description = "Back up T3 Code history daily";
    Timer = {
      OnCalendar = "hourly";
      Persistent = true;
      RandomizedDelaySec = "5min";
    };
    Install.WantedBy = [ "timers.target" ];
  };
}
