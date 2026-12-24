{ lib, pkgs, user, pkgs-unstable, ... }:
{
  imports = [
    ../../modules/nixos/user.nix
    ../../modules/nixos/desktop_environment_apps.nix
  ];
  system.nixos.tags = [ "fallback" ];
  boot.kernelPackages = lib.mkForce pkgs.linuxPackages_7_3;
  environment.sessionVariables.ARAGORN_RECOVERY = "1";
  users.users.${user}.packages = with pkgs; [
    ghostty yazi btop python3 networkmanagerapplet wl-clipboard
    pkgs-unstable.brave t3code
  ];
}
