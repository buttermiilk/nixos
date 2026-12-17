{
  config,
  lib,
  pkgs,
  ...
}:

let
  osuWinello = pkgs.writeShellApplication {
    name = "osu-winello";
    runtimeInputs = [
      pkgs.gamemode
      pkgs.procps
      pkgs.steam-run
      pkgs.sh1m3ji.tosu
    ];
    text = builtins.readFile ./gaming/osu-winello.sh;
  };

  osuIcon = ./gaming/osu-winello.png;

  osuDesktop = pkgs.makeDesktopItem {
    name = "osu-stable";
    desktopName = "osu! stable";
    comment = "Rhythm is just a click away";
    exec = "osu-winello %U";
    icon = osuIcon;
    terminal = false;
    startupNotify = true;
    categories = [ "Game" ];
  };

  osuTourneyDesktop = pkgs.makeDesktopItem {
    name = "osu-tourney";
    desktopName = "osu! tourney";
    comment = "osu! stable tournament client";
    exec = "osu-winello --tourney";
    icon = osuIcon;
    terminal = false;
    startupNotify = true;
    categories = [ "Game" ];
  };

  installSober = pkgs.writeShellApplication {
    name = "install-sober";
    runtimeInputs = [ pkgs.flatpak ];
    text = builtins.readFile ./gaming/install-sober.sh;
  };
in
{
  home.packages =
    (with pkgs; [
      prismlauncher
      vinegar
      steam-run
      zenity
      osuWinello
      osuDesktop
      osuTourneyDesktop
    ])
    ++ (with pkgs.sh1m3ji; [
      bongocat-osu
      taiko-editor
    ]);

  xdg.mimeApps.defaultApplications = {
    "x-scheme-handler/osu" = [ "osuwinello-url-handler.desktop" ];
    "application/x-osu-beatmap-archive" = [ "osuwinello-file-extensions-handler.desktop" ];
    "application/x-osu-skin-archive" = [ "osuwinello-file-extensions-handler.desktop" ];
    "application/x-osu-replay" = [ "osuwinello-file-extensions-handler.desktop" ];
  };

  xdg.configFile."bongocat-osu/config.json".text = builtins.toJSON {
    mode = 2;

    decoration.rgb = [
      0
      255
      0
    ];
    taiko = {
      leftCentre = [ 81 ];
      rightCentre = [ 87 ];
      rightRim = [ 221 ];
      leftRim = [ 220 ];
    };
  };

  xdg.configFile."tosu/tosu.env".text = lib.generators.toKeyValue { } {
    DEBUG_LOG = false;

    ENABLE_AUTOUPDATE = false;
    OPEN_DASHBOARD_ON_STARTUP = false;
    SHOW_MP_COMMANDS = false;
    CALCULATE_PP = true;
    READ_MANIA_SCROLL_SPEED = true;
    ENABLE_KEY_OVERLAY = true;
    ENABLE_INGAME_OVERLAY = false;
    POLL_RATE = 150;
    PRECISE_DATA_POLL_RATE = 10;
    INGAME_OVERLAY_KEYBIND = "Control + Shift + Space";
    INGAME_OVERLAY_MAX_FPS = 60;
    SERVER_IP = "127.0.0.1";
    SERVER_PORT = 24050;
    ALLOWED_IPS = "127.0.0.1,localhost,absolute";
    STATIC_FOLDER_PATH = "${config.xdg.dataHome}/tosu/static";
  };

  systemd.user.services.install-sober = {
    Unit = {
      Description = "Ensure Sober is installed from Flathub for this user";
      StartLimitIntervalSec = 0;
    };
    Service = {
      Type = "oneshot";
      ExecStart = lib.getExe installSober;
      RemainAfterExit = true;
      Restart = "on-failure";
      RestartSec = "60s";
      TimeoutStartSec = "30min";
    };
    Install.WantedBy = [ "default.target" ];
  };
}
