{ lib, pkgs, ... }:
{
  # Framework recommends Linux 7.0+ for the Core Ultra Series 3 laptop.
  boot.kernelPackages = lib.mkForce pkgs.linuxPackages_7_3;
  system.nixos.tags = [ "fallback" ];
}
