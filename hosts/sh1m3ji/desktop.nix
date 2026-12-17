{ pkgs, ... }:

let
  vxwm = pkgs.vxwm.overrideAttrs (_: {
    postPatch = ''
      cp ${./vxwm/config.h} config.h
      cp ${./vxwm/modules.h} modules.h
    '';
  });
in
{
  i18n.inputMethod = {
    enable = true;
    type = "fcitx5";
    fcitx5 = {
      addons = with pkgs; [
        fcitx5-gtk
        fcitx5-lotus
      ];
      settings.inputMethod = {
        GroupOrder."0" = "Default";
        "Groups/0" = {
          Name = "Default";
          "Default Layout" = "us";
          DefaultIM = "lotus";
        };
        "Groups/0/Items/0".Name = "keyboard-us";
        "Groups/0/Items/1".Name = "lotus";
      };
    };
  };

  # fcitx5-lotus non-preedit typing uses a uinput proxy daemon.
  hardware.uinput.enable = true;
  users.users.uinput_proxy = {
    isSystemUser = true;
    group = "input";
  };
  systemd.packages = [ pkgs.fcitx5-lotus ];
  systemd.services."fcitx5-lotus-server@rin" = {
    wantedBy = [ "multi-user.target" ];
    overrideStrategy = "asDropin";
  };

  services.xserver = {
    enable = true;
    extraConfig = ''
      Section "OutputClass"
        Identifier "Intel modesetting TearFree"
        MatchDriver "i915"
        Driver "modesetting"
        Option "TearFree" "true"
      EndSection
    '';
    windowManager.session = [
      {
        name = "vxwm";
        start = ''
          restart_flag="''${XDG_RUNTIME_DIR:-/tmp}/vxwm-restart-$UID"
          rm -f "$restart_flag"
          (
            while true; do
              ${vxwm}/bin/vxwm
              if [ -f "$restart_flag" ]; then
                rm -f "$restart_flag"
                continue
              fi
              break
            done
          ) &
          waitPID=$!
        '';
      }
    ];
    displayManager.startx = {
      enable = true;
      generateScript = true;
      extraCommands = ''
        # Complete the keyring startup begun by PAM at the console login.
        /run/wrappers/bin/gnome-keyring-daemon --start --components=secrets

        # Session startup for vxwm.
        [ -r "$HOME/.Xresources" ] && ${pkgs.xrdb}/bin/xrdb -merge "$HOME/.Xresources"
        [ -r "$HOME/.config/wallpapers/linux.jpg" ] && ${pkgs.feh}/bin/feh --bg-center "$HOME/.config/wallpapers/linux.jpg"
        fcitx5 -d &
        vxwm-status &
      '';
    };
    inputClassSections = [
      ''
        Identifier "Pebble M350s pointer speed"
        MatchProduct "Pebble M350s Mouse"
        MatchIsPointer "on"
        MatchDriver "libinput"
        # Match the MCHOSE's 1600 DPI against the Pebble's 1000 DPI.
        Option "TransformationMatrix" "1.6 0 0 0 1.6 0 0 0 1"
      ''
    ];
  };
  environment.systemPackages = [ vxwm ];
  services.libinput.enable = true;

  # fcitx5-lotus ships 99-lotus.rules (uinput ACL for uinput_proxy);
  # pulsar-mouse-linux ships 50-pulsar-mouse-linux.rules with TAG+="uaccess".
  services.udev.packages = [
    pkgs.fcitx5-lotus
    pkgs.sh1m3ji.pulsar-mouse-linux
  ];

  services.physlock = {
    enable = true;
    allowAnyUser = true;
    muteKernelMessages = true;
  };

  programs.artcraft = {
    enable = true;
    apps = [
      "photocraft"
      "effectcraft"
    ];
  };

  services.flatpak.enable = true;
  services.gnome.gnome-keyring.enable = true;
  xdg.portal = {
    enable = true;
    extraPortals = [ pkgs.xdg-desktop-portal-gtk ];
    config.common = {
      default = "gtk";
      "org.freedesktop.impl.portal.Secret" = "gnome-keyring";
    };
  };

  programs.thunar.enable = true;
  services.gvfs.enable = true;
  services.tumbler.enable = true;
  programs.dconf.enable = true;
}
