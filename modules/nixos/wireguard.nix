{ config, pkgs, ... }:
{
  # NixOS manages this tunnel and peer; NetworkManager must not overwrite them.
  networking.networkmanager.unmanaged = [ "interface-name:seltsam" ];

  security.polkit.extraConfig = ''
    polkit.addRule(function(action, subject) {
        if (action.id === "org.freedesktop.systemd1.manage-units" &&
            action.lookup("unit") === "wireguard-seltsam.service" &&
            (action.lookup("verb") === "start" || action.lookup("verb") === "stop") &&
            subject.user === "maxlang" && subject.local && subject.active) {
            return polkit.Result.YES;
        }
    });
  '';

  # Enable WireGuard
  networking.wireguard.interfaces = {
    seltsam = {
      # Determines the IP address and subnet of the client's end of the tunnel interface.
      ips = [ "192.168.99.8/32" ];
      listenPort = 51820; # to match firewall allowedUDPPorts (without this wg uses random port numbers)

      # ── sops secret (requires ./sops.nix). Plaintext fallback below. ──
      privateKeyFile = config.sops.secrets."wireguard-private-key".path;
      # privateKeyFile = "/etc/nixos/artifacts/keys/wireguard/private_key";

      peers = [
        {
          name = "up";
          # Public key of the server (not a file path).
          publicKey = "fLSyzuBDLomN37RSqIz1TQNNHLud5HjafYd6xVto8gU=";
          # ── sops secret (requires ./sops.nix). Plaintext fallback below. ──
          presharedKeyFile = config.sops.secrets."wireguard-preshared-key".path;
          # presharedKeyFile = "/etc/nixos/artifacts/keys/wireguard/preshared_key";
          # Or forward only particular subnets
          allowedIPs = [ "192.168.9.0/24" "192.168.99.0/24" "192.168.1.0/24" ];

          # Set this to the server IP and port.
          endpoint = "seltsam.langhorst.com:51820";

          # Send keepalives every 25 seconds. Important to keep NAT tables alive.
          persistentKeepalive = 25;
        }
      ];
    };
  };

  # The endpoint is under langhorst.com. Resolve it normally before routing
  # that domain's DNS through the tunnel, including on peer restarts.
  systemd.services.wireguard-seltsam-peer-up = {
    # DNS may be unavailable briefly while NetworkManager reconnects.
    unitConfig.StartLimitIntervalSec = 0;
    serviceConfig = { Restart = "on-failure"; RestartSec = "10s"; };
    preStart = "${pkgs.systemd}/bin/resolvectl revert seltsam";
    postStart = ''
      ${pkgs.systemd}/bin/resolvectl dns seltsam 192.168.1.2
      ${pkgs.systemd}/bin/resolvectl domain seltsam '~langhorst.com'
    '';
  };
}
