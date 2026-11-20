final: prev: {
  grok-build = prev.grok-build.overrideAttrs (old: {
    version = "1.0.89";
    src = prev.fetchurl {
      url = "https://x.ai/cli/grok-1.0.89-linux-x86_64";
      hash = "sha256-o9+s5R2b3HH9Eh4Egd0C2bRqch96a4kvdWSA6WZuuh8=";
    };
    meta = old.meta // { platforms = [ "x86_64-linux" ]; };
  });
  # Use OpenAI's complete release package to avoid a large Rust build.
  codex = prev.stdenvNoCC.mkDerivation {
    pname = "codex";
    version = "0.171.0";
    src = prev.fetchurl {
      url = "https://github.com/openai/codex/releases/download/rust-v0.171.0/codex-package-x86_64-unknown-linux-musl.tar.gz";
      sha256 = "sha256-g5HWd1dJa/0UiT7KbL8MlplL8mJ1Zv8fAY9wYAye9rM=";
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
  t3code = prev.t3code.override {
    t3code-unwrapped = prev.t3code.unwrapped.overrideAttrs (finalAttrs: old: {
      # Pin the current stable release without updating unrelated packages.
      version = "0.1.7";
      src = prev.fetchFromGitHub {
        owner = "pingdotgg";
        repo = "t3code";
        tag = "v${finalAttrs.version}";
        hash = "sha256-oQLmDCDuJPNBsf8MHMD2xhMq+CF6L836/PQesM91Clw=";
      };
      pnpmDeps = prev.fetchPnpmDeps {
        pnpm = prev.pnpm_12;
        inherit (finalAttrs) pname version src pnpmWorkspaces;
        fetcherVersion = 5;
        hash = "sha256-o3RujO4r84ncdp75XE6wiiwhbD9DLmZDXgYHjpLCGMA=";
      };
      patches = (old.patches or []) ++ [
        ../artifacts/patches/t3code-shortcuts.patch
      ];
    });
  };
  # Home "feature carousel" painted torn fragments of previously shown
  # album art around each cover (drop-shadow filter + GPU raster).
  feishin = prev.feishin.overrideAttrs (old: {
    patches = (old.patches or []) ++ [
      ../artifacts/patches/feishin-carousel-shadow.patch
    ];
  });
}
