{pkgs-unstable, ...}: 
{
	programs.yazi = {
		enable = true;
		package = pkgs-unstable.yazi.override {
      yazi-unwrapped = pkgs-unstable.yazi-unwrapped.overrideAttrs (old: {
        patches = (old.patches or []) ++ [ ../../artifacts/yazi/patches/hidden-paths.patch ];
      });
    };
		enableZshIntegration = true;
		shellWrapperName = "y";
	};
	xdg.configFile."yazi/hidden-paths".text = ''
      /home/maxlang/go
      /home/maxlang/m
      /home/maxlang/result
      /home/maxlang/Public
      /home/maxlang/SupportFiles
      /home/maxlang/nohup.out
      /home/maxlang/nixos-prefilter-backup-20260618.bundle
      /home/maxlang/nixos-prestrip2-backup-20260618.bundle
    '';
	xdg.configFile."yazi/yazi.toml".source = ../../artifacts/yazi/yazi.toml;
	xdg.configFile."yazi/keymap.toml".source = ../../artifacts/yazi/keymap.toml;
	xdg.configFile."yazi/plugins/open-exit.yazi/main.lua".source = ../../artifacts/yazi/plugins/open-exit.yazi/main.lua;
	xdg.configFile."yazi/theme-dark.toml".source = ../../artifacts/yazi/theme-dark.toml;
	xdg.configFile."yazi/theme-light.toml".source = ../../artifacts/yazi/theme-light.toml;

}
