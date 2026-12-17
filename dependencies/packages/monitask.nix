{
  autoPatchelfHook,
  cairo,
  coreutils,
  dpkg,
  fetchurl,
  fontconfig,
  freetype,
  glib,
  gnugrep,
  gtk3,
  icu,
  krb5,
  lib,
  libglvnd,
  libice,
  libnotify,
  libsm,
  libx11,
  libxcursor,
  libxext,
  libxfixes,
  libxi,
  libxrandr,
  libxrender,
  libxscrnsaver,
  makeBinaryWrapper,
  makeDesktopItem,
  openssl,
  stdenv,
  xdg-utils,
  zlib,
}:

let
  source = (lib.importJSON ../upstream.json).monitask;

  runtimeLibs = [
    cairo
    fontconfig
    freetype
    glib
    gtk3
    icu
    krb5
    libglvnd
    libice
    libsm
    libx11
    libxcursor
    libxext
    libxfixes
    libxi
    libxrandr
    libxrender
    libxscrnsaver
    openssl
    zlib
  ];

  desktopItem = makeDesktopItem {
    name = "monitask";
    desktopName = "Monitask";
    comment = "Monitask desktop time tracker";
    exec = "monitask";
    icon = "monitask";
    categories = [ "Office" ];
  };
in
stdenv.mkDerivation {
  pname = "monitask";
  inherit (source) version;

  src = fetchurl {
    inherit (source) url hash;
  };

  sourceRoot = ".";

  nativeBuildInputs = [
    autoPatchelfHook
    dpkg
    makeBinaryWrapper
  ];

  buildInputs = [
    fontconfig
    stdenv.cc.cc.lib
    zlib
  ];

  dontBuild = true;

  unpackPhase = ''
    runHook preUnpack
    dpkg-deb -x "$src" .
    runHook postUnpack
  '';

  installPhase = ''
    runHook preInstall

    mkdir -p "$out/opt" "$out/bin"
    cp -r opt/monitask "$out/opt/monitask"
    # Optional LTTng tracepoint provider pulls liblttng-ust; unused at runtime.
    rm "$out/opt/monitask/libcoreclrtraceptprovider.so"

    install -Dm644 usr/share/icons/mt_znak.svg \
      "$out/share/icons/hicolor/scalable/apps/monitask.svg"
    cp -r ${desktopItem}/share/applications "$out/share/"

    makeWrapper "$out/opt/monitask/Monitask" "$out/bin/monitask" \
      --chdir "$out/opt/monitask" \
      --prefix LD_LIBRARY_PATH : "${lib.makeLibraryPath runtimeLibs}" \
      --prefix PATH : "${
        lib.makeBinPath [
          coreutils
          gnugrep
          libnotify
          xdg-utils
        ]
      }"

    runHook postInstall
  '';

  dontStrip = true;

  meta = {
    description = "Monitask employee time tracker (X11 only)";
    homepage = "https://www.monitask.com/";
    license = lib.licenses.unfree;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    mainProgram = "monitask";
    platforms = [ "x86_64-linux" ];
  };
}
