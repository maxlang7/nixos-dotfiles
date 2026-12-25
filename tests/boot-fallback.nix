# A generation that never becomes healthy is abandoned after two boots.
{ lib, ... }:
let
  common = {
    imports = [ ../modules/nixos/autoupgrade.nix ];
    virtualisation.useBootLoader = true;
    virtualisation.useEFIBoot = true;
    boot.loader.systemd-boot.enable = true;
    boot.loader.efi.canTouchEfiVariables = true;
    boot.loader.timeout = lib.mkForce 0;
    bootFallback.requiredUnits = [ "login-screen.service" ];
    systemd.timers.nixos-upgrade.enable = false;
    systemd.services.login-screen = {
      wantedBy = [ "multi-user.target" ];
      script = lib.mkDefault "sleep infinity";
    };
    users.users.alice.isNormalUser = true;
    # dbus-broker needs a valid machine ID that survives reboots.
    environment.etc."machine-id".text = "1234567890abcdef1234567890abcdef\n";
  };
in
{
  name = "boot-fallback";
  node.specialArgs = {
    user = "alice";
    inputs.self = ../tests;
  };

  nodes.machine = { nodes, ... }: {
    imports = [ common ];
    system.extraDependencies = [ nodes.bad.system.build.toplevel ];
  };
  nodes.bad = {
    imports = [ common ];
    systemd.services.login-screen.script = "exit 1";
  };

  testScript = { nodes, ... }: ''
    good = "${nodes.machine.system.build.toplevel}"
    bad = "${nodes.bad.system.build.toplevel}"

    def booted():
        machine.wait_for_unit("multi-user.target")
        return machine.succeed("readlink -f /run/booted-system").strip()

    machine.start(allow_reboot=True)

    with subtest("A healthy boot is marked good"):
        assert booted() == good
        machine.wait_for_unit("systemd-bless-boot.service")
        machine.fail("ls /boot/loader/entries | grep -F +")

    machine.succeed(f"nix-env -p /nix/var/nix/profiles/system --set {bad}")
    machine.succeed(f"{bad}/bin/switch-to-configuration boot")

    with subtest("The bad generation gets two tries"):
        for _ in range(2):
            machine.reboot()
            assert booted() == bad

    with subtest("Then the old one starts again and says so"):
        machine.reboot()
        assert booted() == good
        machine.wait_for_unit("nixos-upgrade-after-boot.service")
        machine.succeed("grep -q 'failed to boot' /var/lib/nixos-upgrade/notice.json")
  '';
}
