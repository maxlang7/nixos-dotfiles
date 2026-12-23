{
  lib,
  stdenvNoCC,
  fetchurl,
  makeDesktopItem,
  makeWrapper,
  writeShellScriptBin,
  xkeyboard_config,
  dejavu_fonts,
  noto-fonts-color-emoji,
}:

let
  braveBrowserShim = writeShellScriptBin "brave-browser" ''
    exec brave "$@"
  '';

  desktopItem = makeDesktopItem {
    name = "msga";
    desktopName = "MSGA";
    comment = "Fast native Slack client";
    exec = "msga %u";
    icon = "msga";
    categories = [ "Network" "InstantMessaging" ];
    startupWMClass = "msga";
    mimeTypes = [ "x-scheme-handler/msga" ];
  };
in
stdenvNoCC.mkDerivation rec {
  pname = "msga";
  version = "2026-12-23";

  src = fetchurl {
    url = "https://github.com/punarinta/make-slack-great-again/releases/download/${version}/msga-linux-x86_64";
    hash = "sha256-707392aTjWB7zZROqnSgh2wdTL+2y8pT/V+OATBUOpo=";
  };

  icon = fetchurl {
    url = "https://raw.githubusercontent.com/punarinta/make-slack-great-again/a36aabd14bc92a1ec67f86dd60a5f2d364a18ace/gfx/icon_256.png";
    hash = "sha256-lnwtC6WgrPxhIvTXbc0q1XGEflO8SpOMtvATOWw7IX8=";
  };

  dontUnpack = true;
  nativeBuildInputs = [ makeWrapper ];

  installPhase = ''
    runHook preInstall

    install -Dm755 "$src" "$out/bin/msga"
    install -Dm644 "$icon" "$out/share/icons/hicolor/256x256/apps/msga.png"
    mkdir -p "$out/share/applications"
    cp "${desktopItem}/share/applications/msga.desktop" "$out/share/applications/"

    wrapProgram "$out/bin/msga" \
      --set XKB_CONFIG_ROOT "${xkeyboard_config}/share/X11/xkb" \
      --prefix MSGA_NEXT_FONT_DIRS : "${dejavu_fonts}/share/fonts/truetype:${noto-fonts-color-emoji}/share/fonts/noto" \
      --prefix PATH : "${braveBrowserShim}/bin"

    runHook postInstall
  '';

  meta = {
    description = "Native Slack client";
    homepage = "https://msga.app/";
    license = lib.licenses.gpl3Only;
    mainProgram = "msga";
    platforms = [ "x86_64-linux" ];
  };
}
