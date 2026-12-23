{ pkgs, pkgs-unstable, pkgs-current, user, fallback ? false, ... }:
{
  users.users.${user}.packages = if fallback then
    (with pkgs; [
      kitty (callPackage ../../packages/audio-select {})
      (callPackage ../../packages/capture-select {})
      (callPackage ../../packages/popup-launch {})
      mpv nemo-with-extensions sops yubikey-manager ghostty
      python314 btop imv zip bitwarden-desktop google-chrome
      ffmpeg imagemagick gh rclone claude-code yt-dlp-light feishin yazi codex
      pkgs-current.t3code
      (callPackage ../../packages/opencode { pkgs-unstable = pkgs; })
    ])
  else
      (with pkgs; [
        kitty
        (pkgs.callPackage ../../packages/audio-select {})
        (pkgs.callPackage ../../packages/capture-select {})
        (pkgs.callPackage ../../packages/popup-launch {})
        audacity
        (mpv.override {
          # The stable Deno build fails in rusty-v8. Use the cached unstable build.
          yt-dlp = pkgs.yt-dlp.override { jsRuntime = pkgs-unstable.deno; };
        })
        inkscape
        gimp
        nemo-with-extensions
        #activitywatch
        #aw-watcher-window-wayland
        #awatcher
        wineWow64Packages.waylandFull
        winetricks
        evince #pdf
        fastfetch
        cbonsai
        dconf-editor # For Gnome Theming
        gruvbox-dark-gtk
        sway-audio-idle-inhibit
        libreoffice
        uair # timer utility
        upower
        easyeffects
        shtris
        sops
        yubikey-manager
        ghostty
        qdirstat
        opustags
        # obs-studio
        kdePackages.okular
        pymol
        python314
        typst
        foliate
        wl-clipboard
        video-trimmer
        nodejs-slim_latest
        btop
        clipse
        imv
        zip
        nix-search-tv
        parted
        bitwarden-desktop
        zathura
        (pkgs.callPackage ../../packages/msga.nix {})
        qbittorrent
        google-chrome
        anki
        cloudflared
        (pkgs.callPackage ../../packages/zotero {})
      ])


    ++

    (with pkgs-unstable; [
      obs-studio
      claude-code
      grok-build
      yt-dlp-light
      feishin
      yazi
      picard
      codex
      vesktop
      # bluebubbles
      lunar-client
      obsidian
      remnote
      # kiro-fhs
      ffmpeg
      imagemagick
      gh
      rclone
      nixd
      nil
      vscode
      (pkgs.callPackage ../../packages/opencode { inherit pkgs-unstable; })
      t3code
    ]);
}
