# Windows desired state, derived from explicit host values and the checked WinUtil tweaks.
# Build-Iso.ps1 runs without Nix, so the result is committed as desired-state.json;
# `nix run .#update-windows-state` refreshes it and the windows-desired-state check
# fails while it is stale.
{
  pkgs,
  timeZone,
  locale,
  useVietnamese,
  terminalFont,
  darkMode,
}:
let
  inherit (pkgs) lib;

  # Windows time zone names for the IANA zones this host uses.
  windowsZones = {
    "Asia/Bangkok" = "SE Asia Standard Time";
  };
  windowsTimeZone =
    windowsZones.${timeZone} or (throw "windows/sh1m3ji/state: add the Windows name for ${timeZone}");
  # en_US.UTF-8 -> en-US
  culture = builtins.replaceStrings [ "_" ] [ "-" ] (builtins.head (lib.splitString "." locale));

  # Vietnamese Telex on NixOS -> Windows 11's built-in Vietnamese Telex IME.
  languages = [
    {
      tag = culture;
      inputs = [ "0409:00000409" ]; # US keyboard, as Fcitx's default layout
    }
  ]
  ++ lib.optional useVietnamese {
    tag = "vi"; # Windows stores vi-VN as "vi"; declaring it that way keeps the comparison exact
    inputs = [ "042A:{C2CB2CF0-AF47-413E-9780-8BC3A3C16068}{5FB02EC5-0A77-4684-B4FA-DEF8A2195628}" ];
  };

  terminalSettings = [
    "%LOCALAPPDATA%\\Packages\\Microsoft.WindowsTerminal_8wekyb3d8bbwe\\LocalState\\settings.json"
    "%LOCALAPPDATA%\\Microsoft\\Windows Terminal\\settings.json"
  ];

  shared = {
    timeZone = windowsTimeZone;
    inherit culture languages;
    dark = darkMode;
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
