# Expire user profiles on the same schedule as Aragorn's system profiles.
{ ... }:
{
  nix.gc = {
    automatic = true;
    dates = "daily";
    options = "--delete-older-than 7d";
  };
  systemd.user.services.nix-gc.Unit.ConditionACPower = true;
}
