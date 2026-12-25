# Boots Aragorn's real configuration in a VM and uses the desktop: greeter,
# Hyprland session, bar, notifications, audio, terminal, and browser. Only the
# private module (Wi-Fi, WireGuard, secrets) and physical hardware are missing.
{ self, host, user }:
{ lib, ... }:
{
  name = "aragorn-desktop";
  node.specialArgs = host.specialArgs;
  globalTimeout = 25 * 60;

  nodes.machine = { pkgs, config, ... }: {
    imports = host.modules;

    virtualisation = {
      cores = 4;
      memorySize = 3072;
      diskSize = 8192; # Browser profiles overflow the default 1 GB.
      # Hyprland needs a DRM device; software rendering is enough.
      qemu.options = [ "-vga none -device virtio-gpu-pci" ];
    };

    # Waybar and Hyprland run scripts straight from the checkout.
    environment.etc."nixos".source = self;

    # Used after the greeter check to enter the session without a password.
    environment.etc."greetd-autologin.toml".text = ''
      [terminal]
      vt = 1
      [default_session]
      command = "${pkgs.coreutils}/bin/sleep infinity"
      user = "greeter"
      [initial_session]
      command = "${lib.getExe' config.programs.hyprland.package "start-hyprland"} -- --config ${config.home-manager.users.${user}.xdg.configFile."hypr/hyprland.lua".source}"
      user = "${user}"
    '';
  };

  testScript = { nodes, ... }: ''
    import json
    import shlex

    def user(command, timeout=60):
        inner = (
            "export XDG_RUNTIME_DIR=/run/user/1000 "
            "DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus; "
            "export WAYLAND_DISPLAY=$(cd $XDG_RUNTIME_DIR && ls wayland-? 2>/dev/null | head -1); "
            "export HYPRLAND_INSTANCE_SIGNATURE=$(ls $XDG_RUNTIME_DIR/hypr 2>/dev/null | head -1); "
        ) + command
        return f"timeout {timeout} su - ${user} -s /bin/sh -c {shlex.quote(inner)}"

    # These need the private module, real hardware, or files from home.
    expected_failures = {"chord.service", "navidrome.service"}

    machine.start()
    machine.wait_for_unit("multi-user.target")

    with subtest("The greeter starts and stays up"):
        machine.wait_for_unit("greetd.service")
        machine.wait_until_succeeds("pgrep -f [r]egreet", timeout=60)
        machine.sleep(5)
        machine.succeed("pgrep -f [r]egreet")
        machine.screenshot("greeter")

    with subtest("The boot counts as good"):
        machine.succeed("systemctl start boot-complete.target")

    with subtest("Core services run"):
        for unit in [
            "NetworkManager", "systemd-resolved", "dbus-broker", "systemd-logind",
            "polkit", "nscd", "firewall", "home-manager-${user}",
        ]:
            machine.wait_for_unit(f"{unit}.service", timeout=60)

    with subtest("Hyprland starts with a valid configuration"):
        machine.succeed(
            "mkdir -p /run/systemd/system/greetd.service.d",
            "printf '[Service]\\nExecStart=\\nExecStart=${nodes.machine.services.greetd.package}/bin/greetd --config /etc/greetd-autologin.toml\\n' > /run/systemd/system/greetd.service.d/autologin.conf",
            "systemctl daemon-reload",
            # greetd uses this marker to log in automatically only once per boot.
            "rm -f /run/greetd.run",
            # As on the laptop, the T3 window uses the background service.
            user('mkdir -p ~/.t3/userdata && jq -n "{localEnvironmentEnabled: false}" > ~/.t3/userdata/desktop-settings.json'),
            # The TPM unlocks the real login keyring. Without one, apps wait
            # behind a password prompt.
            "systemctl start user@1000",
            user("printf test | gnome-keyring-daemon --unlock --components=secrets --daemonize"),
            "systemctl restart greetd",
        )
        machine.wait_until_succeeds(user("hyprctl monitors -j | grep -q '\"name\"'"), timeout=90)
        errors = machine.succeed(user("hyprctl configerrors")).strip()
        assert errors == "", errors

    with subtest("The bar and startup apps appear"):
        machine.wait_until_succeeds(user("hyprctl layers | grep -q 'namespace: waybar'"), timeout=90)
        # The wallpaper is assigned to the laptop's own display, so only the
        # process can be checked here.
        machine.wait_until_succeeds("pgrep -f [h]yprpaper", timeout=30)
        wanted = {"com.mitchellh.ghostty", "brave-browser", "feishin", "com.t3tools.T3Code"}
        for _ in range(45):
            clients = json.loads(machine.succeed(user("hyprctl clients -j")))
            missing = wanted - {client["class"] for client in clients}
            if not missing:
                break
            machine.sleep(2)
        else:
            machine.screenshot("missing-windows")
            seen = [(client["class"], client["title"]) for client in clients]
            raise AssertionError(f"no window from {missing}; saw {seen}")

    with subtest("Session services run"):
        for unit in ["pipewire", "wireplumber", "xdg-desktop-portal", "t3code"]:
            machine.wait_until_succeeds(user(f"systemctl --user is-active {unit}"), timeout=60)
        machine.succeed(user("wpctl status"))

    with subtest("Update problems reach the notification center"):
        machine.succeed(
            "mkdir -p /var/lib/nixos-upgrade",
            "echo '{\"id\": 1, \"title\": \"NixOS update rejected\", \"body\": \"This is a test.\"}' > /var/lib/nixos-upgrade/notice.json",
        )
        before = int(machine.succeed(user("swaync-client --count")))
        # Starting it again must not repeat the notice.
        for _ in range(2):
            machine.succeed(user("systemctl --user start nixos-upgrade-notify"))
            machine.wait_until_succeeds(
                user("test $(systemctl --user show -P ActiveState nixos-upgrade-notify) = inactive"), timeout=30
            )
            assert int(machine.succeed(user("swaync-client --count"))) == before + 1
        machine.screenshot("session")

    with subtest("Everyday programs start"):
        # The page sets its own title, which proves that Brave runs it.
        machine.succeed("echo '<script>document.title = 6 * 7 + \" works\"</script>' > /tmp/page.html")
        machine.succeed(user("brave file:///tmp/page.html > /dev/null 2>&1 &"))
        machine.wait_until_succeeds(user("hyprctl clients | grep -q 'title: 42 works'"), timeout=60)
        for command in [
            "claude --version", "codex --version", "t3 --version", "gh --version", "yazi --version",
            "ghostty --version", "rofi -version", "mpv --version", "nvim --version",
            "zsh -ic exit", "git --version", "python3 --version",
        ]:
            machine.succeed(user(command + " </dev/null"))

    with subtest("Nothing else failed"):
        failed = {
            line.split()[0]
            for line in machine.succeed("systemctl list-units --failed --plain --no-legend").splitlines()
        }
        assert failed <= expected_failures, f"failed units: {failed - expected_failures}"
  '';
}
