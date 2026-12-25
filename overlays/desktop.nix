final: prev: {
  remnote = if prev.remnote.version == "1.30.15" then prev.remnote.override {
    fetchurl = args: prev.fetchurl (args // {
      hash = "sha256-uXI9A85kwkYKrk5FqIhf+KyM6yCG6AvzG9AAe0Lot9Y=";
    });
  } else prev.remnote;
  grok-build = prev.grok-build.overrideAttrs (old: {
    version = "1.0.112";
    src = prev.fetchurl {
      url = "https://x.ai/cli/grok-1.0.112-linux-x86_64";
      hash = "sha256-zq/RHjn5emCLf/RnvHgwpPIQKuXKJGVEXwMsEuIjMUU=";
    };
    meta = old.meta // { platforms = [ "x86_64-linux" ]; };
  });
  # nixos-unstable lags Claude Code releases. The pin retires itself once
  # nixpkgs ships this version or newer.
  claude-code = if prev.lib.versionOlder prev.claude-code.version "2.1.358" then
    prev.claude-code.override {
      manifest = {
        version = "2.1.358";
        platforms.linux-x64 = {
          binary = "claude.zst";
          checksum = "b6c7bb2d1f4e027908d26d995486368c4e28b394a9f2534d3dadfbc1660b3612";
        };
      };
    }
  else prev.claude-code;
  # Use OpenAI's complete release package to avoid a large Rust build.
  codex = prev.stdenvNoCC.mkDerivation {
    pname = "codex";
    version = "0.177.3";
    src = prev.fetchurl {
      url = "https://github.com/openai/codex/releases/download/rust-v0.177.3/codex-package-x86_64-unknown-linux-musl.tar.gz";
      sha256 = "sha256-OFrSO6blyD/s09uo4B8Dsao/htGD4IKKDnr4aZ8NuFA=";
    };
    sourceRoot = ".";
    nativeBuildInputs = [ prev.autoPatchelfHook ];
    buildInputs = [ prev.stdenv.cc.cc.lib prev.alsa-lib ];
    dontConfigure = true;
    dontBuild = true;
    dontStrip = true;
    installPhase = ''
      runHook preInstall
      mkdir -p $out
      cp -a bin codex-package.json codex-path codex-resources $out/
      runHook postInstall
    '';
    doInstallCheck = true;
    installCheckPhase = ''
      $out/bin/codex --version
      $out/bin/codex-code-mode-host --help >/dev/null
    '';
    meta = prev.codex.meta;
  };
  t3code = (prev.t3code.override (let
    t3code-unwrapped = prev.t3code.unwrapped.overrideAttrs (finalAttrs: old: {
      # Pin the current stable release without updating unrelated packages.
      version = "0.1.13";
      src = prev.fetchFromGitHub {
        owner = "pingdotgg";
        repo = "t3code";
        tag = "v${finalAttrs.version}";
        hash = "sha256-Frk9YQmkR5MrIo0+eMmYqFkit/Y2tf3JkOXy1c6srbs=";
      };
      pnpmDeps = prev.fetchPnpmDeps {
        pnpm = prev.pnpm_12;
        inherit (finalAttrs) pname version src pnpmWorkspaces;
        fetcherVersion = 5;
        hash = "sha256-5ncmrXOIU3sxrB6XaauC/6PPL4YyHaUO62ST1y1O2B8=";
      };
      # Enable T3 Connect using the upstream public production configuration.
      postPatch = (old.postPatch or "") + ''
        cp .env.example .env
      '';
      # The prebuilt transcription libraries load Vulkan and the C++ runtime.
      postFixup = (old.postFixup or "") + ''
        for program in t3 t3code-desktop; do
          wrapProgram "$out/bin/$program" \
            --prefix LD_LIBRARY_PATH : "${prev.lib.makeLibraryPath [ prev.stdenv.cc.cc.lib prev.vulkan-loader ]}"
        done
      '';
      patches = (old.patches or []) ++ [
        ../artifacts/patches/t3code-shortcuts.patch
        ../artifacts/patches/t3code-notification-workspace.patch
      ];
    });
  in {
    inherit t3code-unwrapped;
    t3code-resource-monitor = (prev.t3code.resourceMonitor.override {
      inherit t3code-unwrapped;
      rustPlatform = prev.rustPlatform // {
        buildRustPackage = args: prev.rustPlatform.buildRustPackage (args // {
          cargoHash = "sha256-QartZALjE2BxgfKcV3CJjtG6oSNE/Vcbz2ESx1UrRbk=";
        });
      };
    });
  })).overrideAttrs (old: let
    revealWorkspace = prev.writeShellScript "t3code-reveal-workspace" ''
      set -euo pipefail
      if [[ -z "''${HYPRLAND_INSTANCE_SIGNATURE:-}" ]]; then
        HYPRLAND_INSTANCE_SIGNATURE="$(hyprctl instances -j | ${prev.jq}/bin/jq -er '
          select(length == 1) | .[0].instance
        ')"
        export HYPRLAND_INSTANCE_SIGNATURE
      fi
      workspace=special:t3code
      address="$(hyprctl -j clients | ${prev.jq}/bin/jq -er --arg workspace "$workspace" '
        first(.[] | select(.mapped and .class == "com.t3tools.T3Code" and .workspace.name == $workspace) | .address)
      ')"
      if ! hyprctl -j monitors | ${prev.jq}/bin/jq -e --arg workspace "$workspace" '
        any(.[]; .specialWorkspace.name == $workspace)
      ' >/dev/null; then
        hyprctl eval 'hl.dispatch(hl.dsp.workspace.toggle_special("t3code"))'  >/dev/null
      fi
      hyprctl eval "hl.dispatch(hl.dsp.focus({window='address:$address'}))" >/dev/null
    '';
    waitForShutdown = prev.writeShellScript "t3code-wait-for-shutdown" ''
      # A desktop paired with the background service starts no local server.
      # The service keeps its ownership lock for its entire lifetime.
      settings="''${T3CODE_HOME:-$HOME/.t3}/userdata/desktop-settings.json"
      if ${prev.jq}/bin/jq -e '.localEnvironmentEnabled == false' "$settings" >/dev/null 2>&1; then
        exit 0
      fi

      # A second invocation should reach Electron immediately while its window
      # is open, so single-instance activation and URL handoff still work.
      if [[ -n "''${HYPRLAND_INSTANCE_SIGNATURE:-}" ]] &&
        ${prev.hyprland}/bin/hyprctl clients -j 2>/dev/null |
          ${prev.jq}/bin/jq -e 'any(.[]; .class == "com.t3tools.T3Code" and .mapped)' >/dev/null 2>&1; then
        exit 0
      fi

      # Electron releases its singleton before the backend finishes shutting
      # down. Wait for that backend's exclusive SQLite transaction to end.
      # Open the existing lock read-only; never remove or replace it.
      owner="''${T3CODE_HOME:-$HOME/.t3}/userdata/server-owner.sqlite"
      if [[ -f "$owner" ]]; then
        ${prev.sqlite}/bin/sqlite3 -readonly -cmd '.timeout 45000' "$owner" \
          'SELECT count(*) FROM sqlite_schema;' >/dev/null || true
      fi
    '';
  in {
    # This package uses buildEnv's buildCommand, which skips fixup hooks.
    buildCommand = old.buildCommand + ''
      mv "$out/bin/t3code-desktop" "$out/bin/.t3code-desktop-before-shutdown-guard"
      printf '%s\n' \
        '#!${prev.runtimeShell}' \
        'export T3CODE_REVEAL_WORKSPACE=${revealWorkspace}' \
        '${waitForShutdown}' \
        "exec \"$out/bin/.t3code-desktop-before-shutdown-guard\" \"\$@\"" \
        > "$out/bin/t3code-desktop"
      chmod +x "$out/bin/t3code-desktop"
    '';
  });
  # Home "feature carousel" painted torn fragments of previously shown
  # album art around each cover (drop-shadow filter + GPU raster).
  feishin = prev.feishin.overrideAttrs (old: {
    patches = (old.patches or []) ++ [
      ../artifacts/patches/feishin-carousel-shadow.patch
      ../artifacts/patches/feishin-alt-click-queue.patch
      ../artifacts/patches/feishin-player-hotkeys.patch
      ../artifacts/patches/feishin-playback-power.patch
      ../artifacts/patches/feishin-lean.patch
      ../artifacts/patches/feishin-mpv-cleanup.patch
      ../artifacts/patches/feishin-reconnect.patch
      ../artifacts/patches/feishin-playback-stability.patch
      ../artifacts/patches/feishin-audio-power.patch
    ];
    # Coalesce timer wakeups in Feishin and its helper processes only.
    postFixup = (old.postFixup or "") + ''
      sed -i '2i echo 50000000 > /proc/self/timerslack_ns || true' "$out/bin/feishin"
    '';
  });
}
