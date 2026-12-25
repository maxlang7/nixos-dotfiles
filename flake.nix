{
  description = "Max's NixOS configuration";

  inputs = {
    nixpkgs-unstable.url = "github:nixos/nixpkgs/nixos-unstable";
    nixpkgs.url = "github:nixos/nixpkgs/nixos-26.11";
    crane.url = "github:ipetkov/crane";

    # Brave was removed from nixpkgs; use the signed upstream binary package.
    brave = {
      url = "github:cmm/brave-nix";
      inputs.nixpkgs.follows = "nixpkgs-unstable";
    };

    sops-nix.url = "github:Mic92/sops-nix";
    sops-nix.inputs.nixpkgs.follows = "nixpkgs";

    home-manager.url = "github:nix-community/home-manager/release-26.11";
    home-manager.inputs.nixpkgs.follows = "nixpkgs";

    nix-minecraft.url = "github:Infinidoge/nix-minecraft";
  };

  outputs = inputs @ {
    self,
    nixpkgs,
    nixpkgs-unstable,
    home-manager,
    ...
  }: let
    system = "x86_64-linux";
    user = "maxlang";
    privateModule = /etc/nixos/private/system.nix;
    mkNixosSystem = { hostName, modules, homeModules, fallback ? false }: let
      loadPrivate = !fallback && hostName != "simple" && builtins.pathExists privateModule;
      pkgs-current = import nixpkgs-unstable { inherit system; config.allowUnfree = true; };
      pkgs-unstable = import (if fallback then nixpkgs else nixpkgs-unstable) {
        inherit system;
        config.allowUnfree = true;
        # Local package pins and patches. Patch files live in artifacts/patches/.
        overlays = [
          inputs.brave.overlays.default
          (import ./overlays/desktop.nix)
        ];
      };
    in
      nixpkgs.lib.nixosSystem {
        inherit system;
        specialArgs = {
          inherit pkgs-unstable pkgs-current inputs user hostName fallback;
        };
        modules = modules
          ++ nixpkgs.lib.optional loadPrivate privateModule
          ++ nixpkgs.lib.optional (hostName == "Aragorn" && !fallback && !loadPrivate) {
            # Pure evaluation cannot see the local Wi-Fi and WireGuard module.
            system.preSwitchChecks.aragornPrivate = ''
              if [[ -f /etc/nixos/private/system.nix ]]; then
                echo "Aragorn's local settings were omitted. Rebuild with --impure or use nrs."
                exit 1
              fi
            '';
          }
          ++ nixpkgs.lib.optionals (!fallback) [
          home-manager.nixosModules.home-manager
          ({ config, pkgs, ... }: let
            home = config.home-manager.users.${user};
            # Use the same packages and rendered settings as the configured apps.
            userApps = import ./packages/user-apps.nix {
              inherit pkgs inputs;
              yazi = home.programs.yazi.package;
              notificationConfig = home.xdg.configFile."swaync/config.json".source;
              notificationStyle = home.services.swaync.style;
            };
          in {
            _module.args.userApps = userApps;
            home-manager = {
              useGlobalPkgs = true;
              useUserPackages = true;
              extraSpecialArgs = { inherit pkgs-unstable inputs user hostName userApps; };
              users.${user} = { imports = homeModules; };
            };
          })
        ];
      };
  in {
    packages.${system}.calendar-tui = let
      pkgs = import nixpkgs { inherit system; };
    in pkgs.callPackage ./packages/calendar-tui { craneLib = inputs.crane.mkLib pkgs; };

    nixosConfigurations = {
      Aragorn = mkNixosSystem {
        hostName = "Aragorn";
        modules = [
          ./hosts/Aragorn/configuration.nix
          ./modules/nixos/blueferry.nix
        ];
        homeModules = [ ./hosts/Aragorn/home.nix ./modules/home_manager/blueferry.nix ];
      };
      Aragorn-fallback = mkNixosSystem {
        hostName = "Aragorn";
        fallback = true;
        modules = [
          ./hosts/Aragorn/configuration.nix
          ./hosts/Aragorn/fallback.nix
        ];
        homeModules = [];
      };
      Gandalf = mkNixosSystem {
        hostName = "Gandalf";
        modules = [ ./hosts/Gandalf/configuration.nix ];
        homeModules = [ ./hosts/Gandalf/home.nix ];
      };
      simple = mkNixosSystem {
        hostName = "simple";
        modules = [ ./hosts/simple/configuration.nix ];
        homeModules = [ ./hosts/simple/home.nix ];
      };
    };
  };
}
