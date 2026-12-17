{ pkgs, ... }:

{
  programs.thunderbird = {
    enable = true;
    profiles.default = {
      isDefault = true;
      withExternalGnupg = true;
    };
  };

  home.packages =
    (with pkgs; [
      fastfetch
      chafa
      btop
      zip
      unzip
      ripgrep
      jq
      remmina
      ghidra
      mpv
    ])
    ++ (with pkgs.sh1m3ji; [
      blender-with-mcp
      blender-mcp
      discord-phoenix
      monitask
      pulsar-mouse-linux
    ]);

  xdg.mimeApps.defaultApplications = {
    "image/bmp" = [ "feh.desktop" ];
    "image/jpeg" = [ "feh.desktop" ];
    "image/png" = [ "feh.desktop" ];
    "image/tiff" = [ "feh.desktop" ];
    "image/webp" = [ "feh.desktop" ];
    "message/rfc822" = [ "thunderbird.desktop" ];
    "x-scheme-handler/mailto" = [ "thunderbird.desktop" ];
  };
}
