{pkgs, pkgs-unstable, lib, config, user, hostName, ... }:
let
  keyringCredential = "/var/lib/keyring-unlock/login-password.cred";
  unlockAtLogin = pkgs.writeShellScript "unlock-login-keyring" ''
    if [ "$PAM_USER" = ${lib.escapeShellArg user} ]; then
      exec ${pkgs.systemd}/bin/systemctl start keyring-unlock.service
    fi
  '';
in
{
  imports =
    [ # Include the results of the hardware scan.
      ./hardware-configuration.nix
      ../../modules/nixos/desktop-common.nix
      ../../modules/nixos/aragorn-packages.nix
      ../../modules/nixos/battery_management.nix
      ../../modules/nixos/graphics.nix
      ../../modules/nixos/terminal_utils.nix
      ../../modules/nixos/codemeter.nix
      ../../modules/nixos/maxlang.nix
      # ../../modules/nixos/sddm.nix
      ../../modules/nixos/regreet.nix
      #../../modules/nixos/firefox.nix
      ../../modules/nixos/brave.nix
      ../../modules/nixos/hyprland.nix
      ../../modules/nixos/networking.nix
      ../../modules/nixos/wifi-private-wifi.nix
      ../../modules/nixos/roku-cast.nix
      ../../modules/nixos/bluetooth.nix
      # ../../modules/nixos/minecraft_server.nix
    ];

  networking.hostName = hostName;

  # Compressed swap provides headroom for memory-intensive local builds.
  zramSwap.enable = true;
  nix.settings.max-jobs = 1;

  systemd.services.chord = {
    description = "Chord messaging backend";
    wantedBy = [ "multi-user.target" ];
    wants = [ "network-online.target" ];
    after = [ "network-online.target" ];
    path = import ../../artifacts/chord/runtime-packages.nix { inherit pkgs; };
    environment.CHORD_DISCORD_EXAMPLE = "${pkgs.mautrix-discord.src}/example-config.yaml";
    unitConfig.RequiresMountsFor = "/home/${user}/Projects/chord";
    serviceConfig = {
      User = user;
      WorkingDirectory = "/home/${user}/Projects/chord";
      ExecStart = "${pkgs.python3}/bin/python3 scripts/launch-client.py --backend-only --prepared-runtime";
      Restart = "always";
      RestartSec = "15s";
      UMask = "0077";
    };
  };

  # Prefer the directly connected LAN when its subnet also has a tunnel route.
  networking.wireguard.interfaces.private-vpn.metric = 1024;
  networking.firewall.extraCommands = ''
    iptables -A nixos-fw -i private-vpn -s 192.0.2.1/32 -d 192.0.2.1/32 -p tcp --dport 3773 -j nixos-fw-accept
  '';

  # T3 Code encrypts saved server connections with the desktop secret store.
  services.gnome.gnome-keyring.enable = true;
  security.pam.services.greetd.enableGnomeKeyring = true;

  # Run after pam_systemd and pam_gnome_keyring, before the desktop starts.
  security.pam.services.greetd.rules.session.tpm-keyring-unlock = {
    order = config.security.pam.services.greetd.rules.session.gnome_keyring.order + 1;
    control = "optional";
    modulePath = "${pkgs.pam}/lib/security/pam_exec.so";
    args = [ "type=open_session" "quiet" "${unlockAtLogin}" ];
  };

  users.users.${user}.packages = [
    (pkgs.writeShellApplication {
      name = "enroll-keyring-unlock";
      runtimeInputs = [ pkgs.coreutils pkgs.systemd ];
      text = ''
        if [[ $EUID != 0 ]]; then
          echo "Run sudo \$(command -v enroll-keyring-unlock) from a local terminal." >&2
          exit 1
        fi
        umask 077
        install -d -m 0700 "$(dirname ${keyringCredential})"
        credential=$(mktemp ${keyringCredential}.XXXXXX)
        trap 'rm -f -- "$credential"' EXIT
        read -rsp 'Current Login keyring password: ' password
        printf '\n' >&2
        [[ -n $password ]]
        printf '%s' "$password" | systemd-creds encrypt --with-key=tpm2 \
          --name=login-password - - > "$credential"
        unset password
        mv -T -- "$credential" ${keyringCredential}
        systemctl start keyring-unlock.service
      '';
    })
  ];

  systemd.services.keyring-unlock = {
    description = "Unlock the login keyring with a TPM-backed credential";
    unitConfig.ConditionPathExists = keyringCredential;
    serviceConfig = {
      Type = "oneshot";
      User = user;
      TimeoutStartSec = "5s";
      LoadCredentialEncrypted = "login-password:${keyringCredential}";
      ExecStart = pkgs.writeShellScript "keyring-unlock-service" ''
        export XDG_RUNTIME_DIR="/run/user/$(${pkgs.coreutils}/bin/id -u)"
        export DBUS_SESSION_BUS_ADDRESS="unix:path=$XDG_RUNTIME_DIR/bus"
        test -S "$XDG_RUNTIME_DIR/keyring/control" || exit 1
        exec ${pkgs.gnome-keyring}/bin/gnome-keyring-daemon --unlock --components=secrets \
          < "$CREDENTIALS_DIRECTORY/login-password"
      '';
      StandardOutput = "null";
    };
  };

  # Keep the Framework airplane key from toggling radios at the kernel level.
  services.udev.extraHwdb = ''
    evdev:input:b0018v32ACp0006*
      KEYBOARD_KEY_100c6=reserved
  '';

  # Distrust roots involved in the eMudhra intermediate CA compromise.
  security.pki.caCertificateBlacklist = [
    "Comodo AAA Services root"
    # emSign ECC Root CA - G3 is absent from NSS 3.131.1.
    # Listing an absent root makes buildcatrust fail.
  ];

  nix = {
    settings = {
      experimental-features = [ "nix-command" "flakes" ];
      # Deduplicate identical store files.
      auto-optimise-store = true;
    };

    gc = {
      automatic = true;
      dates = "weekly";
      # Retain a month of system generations for rollback.
      options = "--delete-older-than 30d";
    };

    # User-profile retention is handled by modules/home_manager/gc.nix.
    optimise.automatic = true;
  };

    # Bootloader.
  boot.loader.systemd-boot.enable = true;  boot.loader.efi.canTouchEfiVariables = true;

  # Pinned, independently built recovery system. Keep the normal default boot.
  boot.loader.systemd-boot.extraInstallCommands = ''
    ${pkgs.coreutils}/bin/install -Dm644 /nix/store/0cfpx4lg0gjljxddwmzszpdpmh5kv8kq-nixos-system-Aragorn-fallback-26.05.20261213.5a607ee/kernel /boot/EFI/aragorn-fallback/linux.efi
    ${pkgs.coreutils}/bin/install -Dm644 /nix/store/0cfpx4lg0gjljxddwmzszpdpmh5kv8kq-nixos-system-Aragorn-fallback-26.05.20261213.5a607ee/initrd /boot/EFI/aragorn-fallback/initrd
  '';
  boot.loader.systemd-boot.extraEntries."aragorn-fallback.conf" = ''
    title Aragorn fallback (Linux 7.3.8)
    linux /EFI/aragorn-fallback/linux.efi
    initrd /EFI/aragorn-fallback/initrd
    options init=/nix/store/0cfpx4lg0gjljxddwmzszpdpmh5kv8kq-nixos-system-Aragorn-fallback-26.05.20261213.5a607ee/init root=fstab loglevel=4 lsm=landlock,yama,bpf
  '';

  boot.kernelPackages = pkgs.linuxPackages_latest;

  environment.sessionVariables = {
    TERMINAL = "ghostty";
    EDITOR = "zeditor";
    # libnewt applications such as nmtui use the terminal's Gruvbox ANSI
    # palette, with green for focused controls and headings.
    NEWT_COLORS = lib.concatStringsSep ";" [
      "root=lightgray,black"
      "border=green,black"
      "window=lightgray,black"
      "shadow=black,black"
      "title=green,black"
      "button=lightgray,black"
      "actbutton=black,green"
      "checkbox=lightgray,black"
      "actcheckbox=green,black"
      "entry=lightgray,black"
      "label=lightgray,black"
      "listbox=lightgray,black"
      "actlistbox=black,green"
      "textbox=lightgray,black"
      "acttextbox=black,green"
      "helpline=black,lightgray"
      "roottext=green,black"
      "emptyscale=gray,black"
      "fullscale=green,black"
      "disentry=gray,black"
      "compactbutton=lightgray,black"
      "sellistbox=lightgray,black"
      "actsellistbox=black,green"
    ];
  };

  services.pipewire.wireplumber = {
    extraConfig."90-silent-notifications"."stream.rules" = [
      {
        matches = [
          { "media.role" = "~(?i)^(notification|event)$"; }
        ];
        actions.update-props = {
          "state.restore-props" = false;
          "state.default-volume" = 0.0;
        };
      }
    ];
  };

  # This value determines the NixOS release from which the default
  # settings for stateful data, like file locations and database versions
  # on your system were taken. It‘s perfectly fine and recommended to leave
  # this value at the release version of the first install of this system.
  # Before changing this value read the documentation for this option
  # (e.g. man configuration.nix or on https://nixos.org/nixos/options.html).
  system.stateVersion = "24.11"; # Did you read the comment?

}
