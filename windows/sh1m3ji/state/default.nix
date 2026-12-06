# Windows desired state, derived from the NixOS host and the checked WinUtil tweaks.
# Build-Iso.ps1 runs without Nix, so the result is committed as desired-state.json;
# `nix run .#update-windows-state` refreshes it and the windows-desired-state check
# fails while it is stale.
{ pkgs, host }:
let
  inherit (pkgs) lib;
  config = host.config;
  home = config.home-manager.users.rin;

  # Windows time zone names for the IANA zones this host uses.
  windowsZones = {
    "Asia/Bangkok" = "SE Asia Standard Time";
  };
  timeZone =
    windowsZones.${config.time.timeZone}
      or (throw "windows/sh1m3ji/state: add the Windows name for ${config.time.timeZone}");
  # en_US.UTF-8 -> en-US
  culture = builtins.replaceStrings [ "_" ] [ "-" ] (
    builtins.head (lib.splitString "." config.i18n.defaultLocale)
  );

  # Fcitx5 with Unikey (Telex) on NixOS -> Windows 11's built-in Vietnamese Telex IME.
  unikey = lib.any (
    addon: lib.hasPrefix "fcitx5-unikey" (addon.pname or "")
  ) config.i18n.inputMethod.fcitx5.addons;
  languages = [
    {
      tag = culture;
      inputs = [ "0409:00000409" ]; # US keyboard, as Fcitx's default layout
    }
  ]
  ++ lib.optional unikey {
    tag = "vi"; # Windows stores vi-VN as "vi"; declaring it that way keeps the comparison exact
    inputs = [ "042A:{C2CB2CF0-AF47-413E-9780-8BC3A3C16068}{5FB02EC5-0A77-4684-B4FA-DEF8A2195628}" ];
  };

  # The first monospace font, in its Nerd Font "Mono" build: Windows Terminal needs single-width icons.
  terminalFont = "${builtins.head config.fonts.fontconfig.defaultFonts.monospace} Mono";
  terminalSettings = [
    "%LOCALAPPDATA%\\Packages\\Microsoft.WindowsTerminal_8wekyb3d8bbwe\\LocalState\\settings.json"
    "%LOCALAPPDATA%\\Microsoft\\Windows Terminal\\settings.json"
  ];

  shared = {
    inherit timeZone culture languages;
    dark = lib.hasSuffix "-dark" (lib.toLower home.gtk.theme.name);
    jsonFiles = map (path: {
      inherit path;
      pointer = [
        "profiles"
        "defaults"
        "font"
        "face"
      ];
      value = terminalFont;
    }) terminalSettings;
  };

  # Same pin as Build-Iso.ps1.
  winutil = pkgs.fetchurl {
    url = "https://github.com/ChrisTitusTech/winutil/releases/download/26.11.13/winutil.ps1";
    hash = "sha256-6dBaWdVktPu2H8+hpZRQSg+B6NJ8eHEZ5yqZtX3b5m0=";
  };
in
pkgs.runCommand "windows-desired-state.json" { nativeBuildInputs = [ pkgs.python3 ]; } ''
  python3 -I ${./generate.py} \
    --shared ${pkgs.writeText "windows-shared.json" (builtins.toJSON shared)} \
    --winutil ${winutil} \
    --tweaks ${../winutil-tweaks.md} \
    --preferences ${../winutil-preferences.json} \
    --overrides ${./overrides.json} \
    --output "$out"
''
