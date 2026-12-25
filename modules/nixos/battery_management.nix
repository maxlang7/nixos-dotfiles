{ ... }:
{
  imports =
    [ # Include the results of the hardware scan.
      #./hibernate.nix
    ];

  powerManagement = {
    enable = true;
    # powertop.enable runs `powertop --auto-tune` once at boot, writing the
    # *same* knobs TLP owns (PCIe ASPM, USB/runtime PM, SATA link power).
    # Whichever service landed second won, so those tunables ended up in a
    # nondeterministic state and TLP's AC/battery switching was quietly
    # fighting a one-shot. TLP below is the single owner now.
    powertop.enable = false;
  };

  # Better scheduling for CPU cycles (System76 scheduler)
  services.system76-scheduler.settings.cfsProfiles.enable = true;

  # Disable power-profiles-daemon (TLP is generally better)
  services.power-profiles-daemon.enable = false;

  # Enable TLP (power management tool)
  services.tlp = {
    enable = true;
    settings = {
      # CPU settings. Boost stays on. The old Aragorn override capped the
      # Ultra 5 325 at its 2.1 GHz base, which made bursts take longer.
      CPU_BOOST_ON_AC = 1;
      CPU_BOOST_ON_BAT = 1;
      CPU_SCALING_GOVERNOR_ON_AC = "performance"; # Performance governor on AC
      CPU_SCALING_GOVERNOR_ON_BAT = "powersave";   # Powersave governor on battery

      # Same values as `tlp power-saver`, applied whenever AC is unplugged.
      CPU_ENERGY_PERF_POLICY_ON_BAT = "power";
      PLATFORM_PROFILE_ON_BAT = "low-power";
      INTEL_GPU_POWER_PROFILE_ON_BAT = "power_saving";

      # USB autosuspend
      USB_AUTOSUSPEND = 1;                      # Enable USB autosuspend
      USB_AUTOSUSPEND_DISABLE_ON_WAKEUP = 1; # Recommended

      # Runtime power management for PCI(e) devices
      RUNTIME_PM_ON_BAT = "auto"; # Auto power management on battery
      RUNTIME_PM_ON_AC = "auto";  # Auto power management on AC

      # Disable Wake-on-LAN
      WOL_DISABLE = "Y"; # Disable Wake-on-LAN
    };
  };

  # Enable thermald (thermal management daemon)
  services.thermald.enable = true;
}
