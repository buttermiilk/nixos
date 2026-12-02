{
  config,
  pkgs,
  ...
}:

{
  imports = [
    ./audio.nix
    ./desktop.nix
    ./fonts.nix
    ./secrets.nix
    ./hardware-configuration.nix
    ./disko.nix
    ./rollback.nix
    ./power.nix
  ];

  boot.loader.systemd-boot = {
    enable = true;
    configurationLimit = 5;
    bootCounting.enable = true;
  };
  boot.loader.efi.canTouchEfiVariables = true;
  services.bootvine.enable = true;

  boot.initrd.systemd.emergencyAccess = true;

  boot.kernelParams = [ "systemd.machine_id=firmware" ];

  networking.hostName = "sh1m3ji";
  networking.networkmanager.enable = true;

  hardware.enableRedistributableFirmware = true;

  networking.getaddrinfo.precedence."::ffff:0:0/96" = 100;

  nixpkgs.config.allowUnfree = true;

  time.timeZone = "Asia/Bangkok";
  i18n.defaultLocale = "en_US.UTF-8";

  services.cloudflare-warp.enable = true;

  hardware.intelgpu.vaapiDriver = "intel-media-driver";

  zramSwap = {
    enable = true;
    memoryPercent = 50;
  };

  services.fstrim.enable = true;
  hardware.bluetooth = {
    enable = true;
    powerOnBoot = true;
  };
  services.udev.extraRules = ''
    KERNEL=="hidraw*", SUBSYSTEM=="hidraw", ATTRS{idVendor}=="19f5", ATTRS{idProduct}=="6120|6f10", MODE="0660", GROUP="users", TAG+="uaccess"
  '';

  programs.fuse.enable = true;
  programs.zsh.enable = true;

  # Runtime libraries for downloaded Linux binaries. NixOS already provides
  # the nix-ld base libraries, including curl and systemd.
  programs.nix-ld = {
    enable = true;
    libraries = with pkgs; [
      alsa-lib
      at-spi2-core
      cairo
      cups
      dbus
      expat
      glib
      gtk3
      libgbm
      libx11
      libxcb
      libxcomposite
      libxdamage
      libxext
      libxfixes
      libxkbcommon
      libxrandr
      nspr
      nss
      pango
      vulkan-loader
    ];
  };

  users.mutableUsers = false;
  users.users.rin = {
    isNormalUser = true;
    uid = 1000;
    shell = pkgs.zsh;
    extraGroups = [
      "wheel"
      "networkmanager"
      "kvm"
      "video"
      "gamemode"
    ];
    hashedPasswordFile = config.sops.secrets."rin/password".path;
  };

  environment.systemPackages = with pkgs; [
    libsmbios
    lm_sensors
    vim
    git
    wget
    sops
    age
    gnupg
    cryptsetup
  ];

  nix.settings.experimental-features = [
    "nix-command"
    "flakes"
  ];

  nix.gc = {
    automatic = true;
    dates = "weekly";
    options = "--delete-older-than 14d";
  };
  nix.buildLogRetention = "14d";
  nix.optimise.automatic = true;

  system.stateVersion = "26.11";
}
