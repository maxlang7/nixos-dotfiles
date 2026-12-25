# Runs the nightly updater against good and broken systems. The switches, the
# rollbacks, and the health checks are real; only `nix` (updating and building)
# is replaced, so each case can choose what the update produces.
{ lib, pkgs, ... }:
let
  source = pkgs.writeTextDir "flake.lock" "old lock\n";

  fakeNix = pkgs.writeShellScriptBin "nix" ''
    echo "$*" >> /case/calls
    link=
    while [ $# -gt 1 ]; do
      [ "$1" = --out-link ] && link=$2
      [ "$1 $2" = "flake update" ] && update=1
      shift
    done
    if [ -n "''${update-}" ]; then
      echo "new lock" > "''${1#path:}/flake.lock"
      cat /case/update-output 2>/dev/null
      exit 0
    fi
    case "$1" in
      path:*) echo "''${1#path:}" ;; # Evaluation: name the attribute for the build.
      *#checks.*) [ ! -e /case/vm-test-fails ] ;;
      *) [ -e /case/candidate ] && ln -sfn "$(readlink -f /case/candidate)" "$link" ;;
    esac
  '';
  fakePower = pkgs.writeShellScriptBin "systemd-ac-power" "[ ! -e /case/battery ]";
in
{
  name = "autoupgrade";
  node.specialArgs = {
    user = "alice";
    inputs.self = source;
  };

  nodes.machine = { ... }: {
    imports = [ ../modules/nixos/autoupgrade.nix ];

    users.users.alice = {
      isNormalUser = true;
      linger = true;
    };
    systemd.services.nixos-upgrade.path = lib.mkBefore [ fakeNix fakePower ];
    systemd.timers.nixos-upgrade.enable = false;
    nightlyUpgrade = {
      checkout = "/checkout";
      criticalUnits = [ "critical.service" ];
      criticalUserUnits = [ "session.service" ];
      prepare = [ ];
      probeUrls = [ "file:///case/online" ];
      minFreeMemory = 0;
      networkWait = 0;
      healthWait = 8;
      healthInterval = 1;
    };

    systemd.services.critical = {
      wantedBy = [ "multi-user.target" ];
      serviceConfig.ExecStart = lib.mkDefault "${pkgs.coreutils}/bin/sleep infinity";
    };
    systemd.user.services.session = {
      wantedBy = [ "default.target" ];
      serviceConfig.ExecStart = "${pkgs.coreutils}/bin/sleep infinity";
    };
    system.switch.inhibitors.test = lib.mkDefault "old";

    specialisation = {
      good.configuration.environment.etc.version.text = "good";
      critical-stops.configuration.systemd.services.critical.serviceConfig.ExecStart =
        "${pkgs.coreutils}/bin/true";
      new-failure.configuration.systemd.services.extra = {
        wantedBy = [ "multi-user.target" ];
        serviceConfig.ExecStart = "${pkgs.coreutils}/bin/false";
      };
      crash-loop.configuration.systemd.services.extra = {
        wantedBy = [ "multi-user.target" ];
        startLimitIntervalSec = 0;
        serviceConfig = {
          ExecStart = "${pkgs.coreutils}/bin/false";
          Restart = "always";
          RestartSec = 3;
        };
      };
      breaks-network.configuration.systemd.services.extra = {
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = "${pkgs.coreutils}/bin/mv /case/online /case/offline";
          ExecStop = "${pkgs.coreutils}/bin/mv /case/offline /case/online";
        };
      };
      # Fails at first, like a VPN whose name lookup needs a second attempt.
      slow-start.configuration.systemd.services.extra = {
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          Restart = "on-failure";
          RestartSec = 2;
        };
        script = "[ -e /run/second-try ] || { touch /run/second-try; exit 1; }";
      };
      needs-reboot.configuration.system.switch.inhibitors.test = "new";
      no-boot-menu.configuration.system.build.installBootLoader =
        lib.mkForce (pkgs.writeShellScript "broken-boot-loader" "exit 1");
    };
  };

  testScript = { nodes, ... }: ''
    import json

    base = "${nodes.machine.system.build.toplevel}"
    state = "/var/lib/nixos-upgrade"

    def spec(name):
        return machine.succeed(f"readlink -f {base}/specialisation/{name}").strip()

    def current():
        return machine.succeed("readlink -f /run/current-system").strip()

    def default():
        return machine.succeed("readlink -f /nix/var/nix/profiles/system").strip()

    def lock():
        return machine.succeed("cat /checkout/flake.lock").strip()

    def notice():
        code, text = machine.execute(f"cat {state}/notice.json 2>/dev/null")
        return json.loads(text)["body"] if code == 0 else None

    def attempted():
        return "lastAttempt" in json.loads(machine.succeed(f"cat {state}/state.json"))

    def prepare(candidate=None, *flags):
        machine.succeed(
            f"{base}/bin/switch-to-configuration test",
            f"nix-env -p /nix/var/nix/profiles/system --set {base}",
            f"rm -rf /case /run/second-try {state}/*",
            "mkdir -p /case /checkout && touch /case/online",
            "cp --no-preserve=mode ${source}/flake.lock /checkout/flake.lock",
            "chown -R alice /checkout",
        )
        if candidate:
            machine.succeed(f"ln -s {spec(candidate)} /case/candidate")
        for flag in flags:
            machine.succeed(f"touch /case/{flag}")

    def upgrade(ok=True):
        code, _ = machine.execute("systemctl start nixos-upgrade.service")
        print(machine.succeed("journalctl -u nixos-upgrade -n 25 --no-pager -o cat"))
        assert (code == 0) == ok, f"unexpected exit status {code}"

    def assert_kept_old(reason):
        assert current() == base, f"running {current()}"
        assert default() == base, f"boots {default()}"
        assert lock() == "old lock"
        machine.succeed("systemctl is-active critical.service")
        assert reason in (notice() or ""), f"notice: {notice()}"

    machine.wait_for_unit("multi-user.target")
    machine.wait_for_unit("user@1000.service")

    with subtest("A good update is activated, made default, and saved"):
        prepare("good")
        upgrade()
        assert current() == default() == spec("good")
        assert lock() == "new lock"
        assert notice() is None
        assert machine.succeed("stat -c %U /checkout/flake.lock").strip() == "alice"

    with subtest("Only one finished attempt per day, unless forced"):
        machine.succeed("rm /case/calls")
        upgrade()
        machine.fail("test -e /case/calls")
        machine.succeed(f"touch {state}/force")
        upgrade()
        machine.succeed("test -e /case/calls")
        machine.fail(f"test -e {state}/force")

    for candidate, reason in {
        "critical-stops": "critical.service stopped",
        "new-failure": "extra.service fails",
        "crash-loop": "extra.service fails",
        "breaks-network": "internet connection broke",
    }.items():
        with subtest(f"Rolled back: {candidate}"):
            prepare(candidate)
            upgrade(ok=False)
            assert_kept_old(reason)
            assert "Rollback left problems" not in notice()
            assert attempted()

    with subtest("A failed build changes nothing"):
        prepare()
        upgrade(ok=False)
        assert_kept_old("does not build")

    with subtest("A failed VM test never reaches the running system"):
        prepare("good", "vm-test-fails")
        upgrade(ok=False)
        assert_kept_old("desktop VM test failed")
        machine.succeed("test $(grep -c 'build.*#checks' /case/calls) = 2")

    with subtest("A broken boot menu update is undone"):
        prepare("no-boot-menu")
        upgrade(ok=False)
        assert_kept_old("boot menu could not be updated")

    with subtest("A service that needs a second attempt is accepted"):
        prepare("slow-start")
        upgrade()
        assert current() == default() == spec("slow-start")

    with subtest("Changes that need a reboot wait for it"):
        prepare("needs-reboot")
        upgrade()
        assert current() == base
        assert default() == spec("needs-reboot")
        assert lock() == "new lock"

    with subtest("Offline, on battery, and stale downloads are retried quietly"):
        prepare("good")
        machine.succeed("rm /case/online")
        upgrade()
        assert current() == base and not attempted() and notice() is None
        prepare("good", "battery")
        upgrade()
        assert current() == base and not attempted() and notice() is None
        prepare("good")
        machine.succeed("echo 'warning: ...; using cached version' > /case/update-output")
        upgrade()
        assert current() == base and not attempted() and notice() is None
        # The next hourly start picks it up.
        machine.succeed("rm /case/update-output")
        upgrade()
        assert current() == spec("good")

    with subtest("Being stuck for days is reported"):
        prepare("good", "battery")
        machine.succeed(f"mkdir -p {state}; echo '{{\"lastSuccess\": 1000}}' > {state}/state.json")
        upgrade()
        assert "last successful update" in notice()

    with subtest("Edits to the checkout's lock file are not overwritten"):
        prepare("good")
        machine.succeed("echo mine > /checkout/flake.lock")
        upgrade()
        assert current() == spec("good")
        assert lock() == "mine"

    with subtest("A kernel that failed to boot is not offered again"):
        prepare("good")
        parts = machine.succeed(f"readlink -f {spec('good')}/kernel {spec('good')}/systemd").split()
        machine.succeed(f"echo '{json.dumps({'unbootable': [parts]})}' > {state}/state.json")
        upgrade(ok=False)
        assert_kept_old("kernel that failed to boot")
  '';
}
