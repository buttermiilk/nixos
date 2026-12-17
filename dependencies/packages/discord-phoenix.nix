{
  lib,
  fetchurl,
  runCommand,
  brotli,
  gnutar,
  appimageTools,
  makeDesktopItem,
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
      export LD_PRELOAD="${sunbird}/lib/libphoenix.so''${LD_PRELOAD:+:$LD_PRELOAD}"
    fi

    here="$(dirname "$(readlink -f "$0")")"
    for bin in "$here/usr/bin/DiscordDevelopment" "$here/usr/bin/discord-phoenix"; do
      if [ -x "$bin" ]; then
        exec "$bin" "$@"
      fi
    done
    echo "discord-phoenix: executable not found under $here/usr/bin" >&2
    exit 1
  '';
  desktopItem = makeDesktopItem {
    name = "com.discord.libdiscord";
    desktopName = "Discord Phoenix";
    genericName = "Internet Messenger";
    comment = "All-in-one voice and text chat for gamers that's free, secure, and works on both your desktop and phone.";
    exec = "${pname} %u";
    icon = "discord";
    startupWMClass = "com.discord.libdiscord";
    categories = [
      "Network"
      "InstantMessaging"
    ];
    startupNotify = true;
  };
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
    if [ -f ${contents}/usr/share/applications/com.discord.libdiscord.desktop ]; then
      install -Dm644 ${contents}/usr/share/applications/com.discord.libdiscord.desktop \
        "$out/share/applications/com.discord.libdiscord.desktop"
      substituteInPlace "$out/share/applications/com.discord.libdiscord.desktop" \
        --replace-quiet "Exec=/usr/bin/DiscordDevelopment" "Exec=${pname}" \
        --replace-quiet "Exec=DiscordDevelopment" "Exec=${pname}" \
        --replace-quiet "Exec=/usr/bin/${pname}" "Exec=${pname}"
    else
      install -Dm644 ${desktopItem}/share/applications/com.discord.libdiscord.desktop \
        "$out/share/applications/com.discord.libdiscord.desktop"
    fi
    if [ -d ${contents}/usr/share/icons ]; then
      cp -r ${contents}/usr/share/icons "$out/share/icons"
    fi
  '';

  meta = {
    description = "Development build of Discord's native desktop client with Sunbird";
    homepage = "https://discord.com/";
    license = lib.licenses.unfree;
    mainProgram = pname;
    platforms = [ "x86_64-linux" ];
  };
}
