# Return to an older generation when a new one cannot boot.
#
# systemd-boot gives each new entry two tries. An entry that never reaches a
# working login screen and network uses them up and is skipped from then on, so
# a hang only needs the power button. A good boot removes the counter.
{ config, lib, pkgs, ... }:
{
  options.bootFallback.requiredUnits = lib.mkOption {
    type = lib.types.listOf lib.types.str;
    default = [ "greetd.service" "NetworkManager.service" "systemd-logind.service" ];
    description = "Units that must be running for a boot to count as good.";
  };

  config = {
    boot.loader.systemd-boot.bootCounting = {
      enable = true;
      tries = 2;
    };

    systemd.services.boot-check = {
      description = "Check that this configuration boots";
      requiredBy = [ "boot-complete.target" ];
      before = [ "boot-complete.target" ];
      after = config.bootFallback.requiredUnits;
      restartIfChanged = false;
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        for unit in ${lib.escapeShellArgs config.bootFallback.requiredUnits}; do
          for _ in $(${pkgs.coreutils}/bin/seq 60); do
            ${config.systemd.package}/bin/systemctl --quiet is-active "$unit" && continue 2
            ${pkgs.coreutils}/bin/sleep 1
          done
          echo "$unit is not running" >&2
          exit 1
        done
      '';
    };
  };
}
