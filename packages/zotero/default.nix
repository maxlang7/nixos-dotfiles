{ stdenv, fetchurl, autoPatchelfHook, alsa-lib, curl, dbus-glib, gtk3
, libxtst, libva, pciutils, pipewire, ffmpeg, makeWrapper, patchelfUnstable }:

stdenv.mkDerivation rec {
  pname = "zotero";
  version = "11.0";

  src = fetchurl {
    url = "https://download.zotero.org/client/release/${version}/Zotero-${version}_linux-x86_64.tar.xz";
    hash = "sha256-twGzocI1AJghFySofcOdyxXjcEaugYtf9wENe1RUB7o=";
  };

  nativeBuildInputs = [ patchelfUnstable autoPatchelfHook makeWrapper ];
  buildInputs = [ alsa-lib dbus-glib gtk3 libxtst ];
  runtimeDependencies = [ curl libva.out pciutils pipewire ffmpeg ];
  patchelfFlags = [ "--no-clobber-old-sections" ];

  installPhase = ''
    runHook preInstall
    mkdir -p "$out/lib/zotero" "$out/bin"
    cp -r . "$out/lib/zotero"
    makeWrapper "$out/lib/zotero/zotero" "$out/bin/zotero"
    install -Dm644 icons/icon128.png "$out/share/icons/hicolor/128x128/apps/zotero.png"
    install -Dm644 zotero.desktop "$out/share/applications/zotero.desktop"
    sed -i -e 's|^Exec=.*|Exec=zotero -url %U|' -e 's|^Icon=.*|Icon=zotero|' \
      "$out/share/applications/zotero.desktop"
    runHook postInstall
  '';
}
