{config, pkgs, home, ... }:
{
  imports =
    [
      ../../modules/home-manager/yazi.nix
    ];
  home.stateVersion = "24.11"; 
  
  home.packages = with pkgs; [
      hello
  ];
}

