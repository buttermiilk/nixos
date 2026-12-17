{
  config,
  lib,
  pkgs,
  ...
}:

let
  vxwmStatus = pkgs.writeShellApplication {
    name = "vxwm-status";
    runtimeInputs = with pkgs; [
      coreutils
      gawk
      iproute2
      pulseaudio
      xsetroot
    ];
    text = lib.removePrefix "#!/usr/bin/env bash\n" (builtins.readFile ./desktop/vxwm-status.sh);
  };

  vxwmRestart = pkgs.writeShellApplication {
    name = "vxwm-restart";
    runtimeInputs = with pkgs; [
      coreutils
      procps
    ];
    text = ''
      touch "''${XDG_RUNTIME_DIR:-/tmp}/vxwm-restart-$UID"
      pkill -x vxwm
    '';
  };

  inhibitClicker = pkgs.writeShellApplication {
    name = "inhibit-clicker";
    runtimeInputs = with pkgs; [
      coreutils
      gawk
      libnotify
      systemd
      util-linux
      xdotool
    ];
    text = lib.removePrefix "#!/usr/bin/env bash\n" (builtins.readFile ./desktop/inhibit-clicker.sh);
  };

  mkPowerMode =
    name: mode:
    pkgs.writeShellApplication {
      inherit name;
      runtimeInputs = with pkgs; [
        brightnessctl
        coreutils
        libnotify
        procps
        util-linux
      ];
      text =
        "POWER_MODE_TARGET=${mode}\n"
        + lib.removePrefix "#!/usr/bin/env bash\n" (builtins.readFile ./desktop/eco-mode.sh);
    };
  ecoMode = mkPowerMode "eco-mode" "eco";
  performanceMode = mkPowerMode "performance-mode" "performance";

  powermenu = pkgs.writeShellApplication {
    name = "powermenu";
    runtimeInputs = with pkgs; [
      procps
      rofi
      systemd
    ];
    text = lib.removePrefix "#!/usr/bin/env bash\n" (builtins.readFile ./desktop/powermenu.sh);
  };
in
{
  home.packages = with pkgs; [
    feh
    rofi
    flameshot
    libnotify
    brightnessctl
    pulseaudio
    pavucontrol
    xclip
    vxwmStatus
    vxwmRestart
    inhibitClicker
    ecoMode
    performanceMode
    powermenu
    google-chrome
  ];

  services.dunst = {
    enable = true;
    settings = {
      global = {
        width = 340;
        height = "(0, 200)";
        origin = "top-right";
        offset = "(18, 44)";
        notification_limit = 4;
        gap_size = 10;
        padding = 14;
        horizontal_padding = 16;
        text_icon_padding = 14;
        frame_width = 1;
        frame_color = "#6f8fa8";
        separator_height = 0;
        corner_radius = 0;
        font = "Adwaita Sans 10.5";
        line_height = 4;
        format = "<b>%s</b>\\n<span foreground='#b8c2cc'>%b</span>";
        alignment = "left";
        vertical_alignment = "center";
        icon_theme = "Papirus-Dark";
        enable_recursive_icon_lookup = true;
        min_icon_size = 28;
        max_icon_size = 36;
        icon_position = "left";
        progress_bar = true;
        progress_bar_height = 6;
        progress_bar_frame_width = 0;
        highlight = "#6f8fa8";
        timeout = 5;
      };
      urgency_low = {
        background = "#1f1f1f";
        foreground = "#d8dee9";
        frame_color = "#373b41";
      };
      urgency_normal = {
        background = "#1f1f1f";
        foreground = "#eceff4";
        frame_color = "#6f8fa8";
      };
      urgency_critical = {
        background = "#2a1d1f";
        foreground = "#ffffff";
        frame_color = "#a54242";
      };
    };
  };

  services.redshift = {
    enable = true;
    provider = "manual";
    latitude = 13.7563;
    longitude = 100.5018;
  };

  xdg.configFile = {
    "fastfetch".source = ../dotfiles/fastfetch;
    "rofi".source = ../dotfiles/rofi;
    "wallpapers".source = ../dotfiles/wallpapers;
  };

  systemd.user.tmpfiles.rules = [
    "L+ %h/.local/share/fonts - - - - %h/Documents/Media/fonts"
  ];

  fonts.fontconfig.enable = true;

  home.pointerCursor = {
    enable = true;
    package = pkgs.sh1m3ji.neuro-cursor;
    name = "Neuro-sama";
    size = 32;
    gtk.enable = true;
    x11.enable = true;
  };

  xresources.properties."Xft.dpi" = 96;

  gtk = {
    enable = true;
    colorScheme = "dark";
    theme = {
      name = "Adwaita-dark";
      package = pkgs.gnome-themes-extra;
    };
    font = {
      name = "Adwaita Sans";
      size = 11;
    };
    iconTheme = {
      name = "Papirus-Dark";
      package = pkgs.papirus-icon-theme;
    };
  };

  # broadcast GTK settings to running X11 apps
  services.xsettingsd = {
    enable = true;
    settings = {
      "Net/ThemeName" = config.gtk.theme.name;
      "Net/IconThemeName" = config.gtk.iconTheme.name;
      "Gtk/FontName" = "${config.gtk.font.name} ${toString config.gtk.font.size}";
      "Gtk/CursorThemeName" = config.home.pointerCursor.name;
      "Gtk/CursorThemeSize" = config.home.pointerCursor.size;
    };
  };

  qt = {
    enable = true;
    platformTheme.name = "gtk3";
    style.name = "adwaita-dark";
  };

  programs.kitty = {
    enable = true;
    shellIntegration.enableZshIntegration = true;
    font = {
      name = "monospace";
      size = 13;
    };
    settings = {
      tab_bar_style = "hidden";
    };
    keybindings = {
      # Send Alt+Backspace (\e\x7f) for backward-kill-word in zsh/readline/prompts
      # without colliding with Zellij's Ctrl+h or apps' Ctrl+w.
      "ctrl+backspace" = "send_text all \\x1b\\x7f";
    };
  };
}
