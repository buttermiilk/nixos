{
  lib,
  fetchurl,
  runCommand,
  brotli,
  gnutar,
  appimageTools,
  writeShellScript,
  sunbird,
  xclip,
  wl-clipboard,
  libnotify,
  python3,
  libayatana-appindicator,
  gobject-introspection,
  gst_all_1,
  libva,
}:

let
  source = (lib.importJSON ../upstream.json).discord-phoenix;
  pname = "discord-phoenix";
  inherit (source) version;
  src = fetchurl { inherit (source) url hash; };
  sunbirdPython = python3.withPackages (ps: [ ps.pygobject3 ]);
  launcher = writeShellScript "${pname}-sunbird" ''
    use_sunbird=1
    while [ $# -gt 0 ]; do
      case "$1" in
        --no-runtime|--gate-only)
          export SUNBIRD_GATE_ONLY=1
          shift
          ;;
        --no-sunbird)
          use_sunbird=0
          shift
          ;;
        *)
          break
          ;;
      esac
    done

    if [ "$use_sunbird" = 1 ]; then
      export GI_TYPELIB_PATH="/usr/lib64/girepository-1.0''${GI_TYPELIB_PATH:+:$GI_TYPELIB_PATH}"
      export PHOENIX_SCROLL_SCALE="''${PHOENIX_SCROLL_SCALE:-1.75}"
      export LD_PRELOAD="${sunbird}/lib/libphoenix.so''${LD_PRELOAD:+:$LD_PRELOAD}"
    fi

    here="$(dirname "$(readlink -f "$0")")"
    exec "$here/usr/bin/discord-phoenix" "$@"
  '';
  # Unpack Discord's brotli-compressed .distro archive into an AppDir layout
  # and hook AppRun directly (Nixpkgs 26.11's wrapAppImage overrides runScript).
  contents =
    runCommand "${pname}-${version}-extracted"
      {
        nativeBuildInputs = [
          brotli
          gnutar
        ];
      }
      ''
        mkdir -p "$out/usr"
        brotli -dc ${src} | tar -xf - -C "$out/usr" --strip-components=1 files
        install -Dm755 ${launcher} "$out/AppRun"
      '';
in
appimageTools.wrapAppImage {
  inherit pname version;
  src = contents;

  extraPkgs = _: [
    xclip
    wl-clipboard
    libnotify
    sunbirdPython
    libayatana-appindicator
    gobject-introspection
    gst_all_1.gst-libav
    gst_all_1.gst-plugins-good
    gst_all_1.gst-plugins-bad
    libva
  ];

  extraInstallCommands = ''
    install -Dm644 ${contents}/usr/share/applications/com.discord.libdiscord.desktop \
      "$out/share/applications/com.discord.libdiscord.desktop"
    cp -r ${contents}/usr/share/icons "$out/share/icons"
  '';

  meta = {
    description = "Development build of Discord's native desktop client with Sunbird";
    homepage = "https://discord.com/";
    license = lib.licenses.unfree;
    mainProgram = pname;
    platforms = [ "x86_64-linux" ];
  };
}
