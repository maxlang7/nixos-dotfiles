{ pkgs-unstable }:
pkgs-unstable.stdenv.mkDerivation {
  pname = "opencode";
  version = "2.4.3";
  src = pkgs-unstable.fetchurl {
    url = "https://github.com/anomalyco/opencode/releases/download/v2.4.3/opencode-linux-x64.tar.gz";
    hash = "sha256-G/UJ6AVbAGk78U0WI/10cSp8bBB1ZeKs84BElE51Ndc=";
  };
  sourceRoot = ".";
  nativeBuildInputs = with pkgs-unstable; [ autoPatchelfHook makeWrapper ];
  buildInputs = with pkgs-unstable; [ stdenv.cc.cc.lib wayland ];
  dontStrip = true;
  installPhase = ''
    runHook preInstall
    install -Dm755 opencode $out/bin/opencode
    wrapProgram $out/bin/opencode \
      --set OPENCODE_DISABLE_AUTOUPDATE true \
      --suffix PATH : ${pkgs-unstable.lib.makeBinPath [ pkgs-unstable.ripgrep ]} \
      --prefix LD_LIBRARY_PATH : ${pkgs-unstable.lib.makeLibraryPath [ pkgs-unstable.wayland ]}
    runHook postInstall
  '';
  meta.mainProgram = "opencode";
}
