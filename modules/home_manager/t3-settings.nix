{ pkgs, lib, config, ... }:
let
  script = ../../artifacts/scripts/t3-settings-sync.py;
  snapshot = ../../artifacts/t3;
in {
  systemd.user.services.t3code = {
    Unit.Description = "T3 Code background server";

    Service = {
      ExecStart = "/etc/profiles/per-user/%u/bin/t3 serve --lan";
      Environment = [
        "T3CODE_CLOUDFLARED_PATH=${pkgs.cloudflared}/bin/cloudflared"
        "PATH=%h/.local/bin:/etc/profiles/per-user/%u/bin:/run/current-system/sw/bin"
      ];
      WorkingDirectory = "%h";
      Restart = "on-failure";
      RestartSec = 5;
    };

    Install.WantedBy = [ "default.target" ];
  };

  # Ordinary writable files: T3 retains ownership of subsequent edits.
  # Rebuilds never replace an existing file or symlink.
  home.activation.seedT3Settings = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    run ${pkgs.python3}/bin/python3 ${script} seed \
      --snapshot ${snapshot} \
      --userdata ${lib.escapeShellArg "${config.home.homeDirectory}/.t3/userdata"}
  '';
}
