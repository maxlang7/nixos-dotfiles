{fallback, pkgs, pkgs-unstable, lib, config, user, hostName, ... }:
let
  # GC root: ~/.local/state/nix/aragorn-fallback/recovery-7.3. Keep this pinned across upgrades.
  recovery = "/nix/store/4d1vqndb1992vdqw2m29idc9dlfv3j34-nixos-system-Aragorn-fallback-26.11.20261220.1fbe61b";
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
      ./session.nix
      ../../modules/nixos/desktop-common.nix
      ../../modules/nixos/battery_management.nix
      ../../modules/nixos/graphics.nix
      ../../modules/nixos/terminal_utils.nix
      # ../../modules/nixos/sddm.nix
      ../../modules/nixos/regreet.nix
      #../../modules/nixos/firefox.nix
      ../../modules/nixos/brave.nix
      ../../modules/nixos/hyprland.nix
      ../../modules/nixos/networking.nix
      ../../modules/nixos/bluetooth.nix
      # ../../modules/nixos/minecraft_server.nix
    ] ++ lib.optionals (!fallback) [
      ../../modules/nixos/aragorn-packages.nix
      ../../modules/nixos/maxlang.nix
      ../../modules/nixos/codemeter.nix
      ../../modules/nixos/roku-cast.nix
    ];

  networking.hostName = hostName;

  # Cisco AnyConnect via OpenConnect. The proprietary Secure Client is not packaged.
  # CMU's gateway is vpn.cmu.edu. Login is the NetworkManager auth dialog (Andrew ID, Duo).
  # The stock auth dialog misses the HttpOnly SAML cookie on WebKitGTK 2.46+.
  # OpenConnect also starts SSO before re-posting a changed group, so the first
  # response's faculty tunnel group (FACSTAFF_VPN) is what gets authenticated.
  networking.networkmanager.plugins = let
    openconnect = pkgs.openconnect.overrideAttrs (old: {
      patches = lib.toList (old.patches or [ ]) ++ [
        ../../artifacts/patches/openconnect-sso-after-group.patch
      ];
    });
  in [
    ((pkgs.networkmanager-openconnect.override {
      inherit openconnect;
    }).overrideAttrs (old: {
      patches = lib.toList (old.patches or [ ]) ++ [
        ../../artifacts/patches/nm-openconnect-saml-cookies.patch
      ];
    }))
  ];
  networking.networkmanager.ensureProfiles.profiles."cmu-vpn" = {
    connection = {
      id = "CMU VPN";
      type = "vpn";
      autoconnect = false;
    };
    vpn = {
      service-type = "org.freedesktop.NetworkManager.openconnect";
      gateway = "vpn.cmu.edu";
      protocol = "anyconnect";
      useragent = "AnyConnect Linux_64 4.10.07061";
    };
    vpn-secrets = {
      "form:main:group_list" = "Student VPN";
    };
    ipv4.method = "auto";
    ipv6.method = "auto";
  };
  # dbus-broker rejects the plugin policy unless this user exists.
  users.users.nm-openconnect = {
    isSystemUser = true;
    group = "networkmanager";
    description = "NetworkManager OpenConnect VPN";
  };

  # Compressed swap provides headroom for memory-intensive local builds.
  zramSwap.enable = true;
  nix.settings.max-jobs = 1;

  # Cap each T3 agent so a runaway command dies instead of the desktop.
  systemd.user.units."t3code-.scope" = {
    overrideStrategy = "asDropin";
    text = ''
      [Scope]
      MemoryMax=5G
      MemorySwapMax=1G
      OOMPolicy=continue
    '';
  };

  # Kill the worst offender before memory runs out completely.
  services.earlyoom = {
    enable = true;
    enableNotifications = true;
  };

  systemd.services.chord = lib.mkIf (!fallback) {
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

  # T3 Code encrypts saved server connections with the desktop secret store.
  services.gnome.gnome-keyring.enable = true;
  security.pam.services.login.enableGnomeKeyring = true;

  # Greetd includes the login PAM stack, which starts systemd and GNOME Keyring.
  security.pam.services.greetd.rules.session.tpm-keyring-unlock = {
    order = config.security.pam.services.greetd.rules.session.login.order + 1;
    control = "optional";
    modulePath = "${pkgs.pam}/lib/security/pam_exec.so";
    args = [ "type=open_session" "quiet" "${unlockAtLogin}" ];
  };

  users.users.${user}.packages = [
    pkgs.networkmanagerapplet
    pkgs.openconnect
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
      dates = lib.mkForce "daily";
      options = lib.mkForce "--delete-older-than 7d";
    };

    # User-profile retention is handled by modules/home_manager/gc.nix.
    optimise.automatic = true;
  };

    # Bootloader.
  boot.loader.systemd-boot.enable = true;  boot.loader.efi.canTouchEfiVariables = true;

  boot.loader.timeout = lib.mkForce 4;

  # Bound EFI usage independently of the number of rebuilds this week.
  boot.loader.systemd-boot.configurationLimit = 5;
  boot.loader.systemd-boot.extraInstallCommands = lib.mkIf (!fallback) ''
    ${pkgs.coreutils}/bin/install -Dm644 ${recovery}/kernel /boot/EFI/aragorn-fallback/linux.efi
    ${pkgs.coreutils}/bin/install -Dm644 ${recovery}/initrd /boot/EFI/aragorn-fallback/initrd
  '';
  boot.loader.systemd-boot.extraEntries = lib.mkIf (!fallback) {
    "aragorn-fallback.conf" = ''
      title Aragorn fallback (Linux 7.3)
      linux /EFI/aragorn-fallback/linux.efi
      initrd /EFI/aragorn-fallback/initrd
      options init=${recovery}/init root=fstab loglevel=4 lsm=landlock,yama,bpf
    '';
  };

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
