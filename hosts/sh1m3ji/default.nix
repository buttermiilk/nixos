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
    ./secure-boot.nix
  ];

  boot.loader.systemd-boot = {
    enable = true;
    configurationLimit = 5;
    bootCounting.enable = true;
  };
  boot.loader.efi.canTouchEfiVariables = true;
  services.bootvine.enable = true;

  sh1m3ji.secureBoot.enable = true;

  # this opens a root shell with no password if early boot fails
  # a broken early boot would mean a live USB as the fallback instead of that shell, though
  # it must stay off with tpm unlock: that shell would sit behind an already-unlocked disk
  boot.initrd.systemd.emergencyAccess = false;

  boot.initrd.luks.devices.crypted.crypttabExtraOpts = [
    "tpm2-device=auto"
    "tpm2-measure-pcr=yes"
  ];

  boot.kernelParams = [ "systemd.machine_id=firmware" ];

  networking.hostName = "sh1m3ji";
  networking.networkmanager.enable = true;

  hardware.enableRedistributableFirmware = true;

  networking.getaddrinfo.precedence."::ffff:0:0/96" = 100;

  nixpkgs.config.allowUnfree = true;

  time.timeZone = "Asia/Bangkok";
  i18n.defaultLocale = "en_US.UTF-8";

  services.cloudflare-warp.enable = true;
  # WARP's mount namespace needs /etc/resolv.conf, created by resolvconf.
  # Without ordering it races that setup and fails with 226/NAMESPACE at boot.
  systemd.services.cloudflare-warp = {
    requires = [ "resolvconf.service" ];
    after = [
      "resolvconf.service"
      "network.target"
    ];
  };

  hardware.intelgpu.vaapiDriver = "intel-media-driver";

  zramSwap = {
    enable = true;
    memoryPercent = 50;
  };

  services.fstrim.enable = true;
  services.usbmuxd.enable = true;
  hardware.bluetooth = {
    enable = true;
    powerOnBoot = true;
  };
  services.udev.extraRules = ''
    KERNEL=="hidraw*", SUBSYSTEM=="hidraw", ATTRS{idVendor}=="19f5", ATTRS{idProduct}=="6120|6f10", MODE="0660", GROUP="users", TAG+="uaccess"
  '';
  # Tag Apple Recovery/DFU devices before systemd's 73-seat-late.rules so
  # libirecovery/idevicerestore can access them as the active desktop user.
  services.udev.packages = [
    (pkgs.writeTextDir "lib/udev/rules.d/70-apple-recovery.rules" ''
      SUBSYSTEM=="usb", ATTR{idVendor}=="05ac", ATTR{idProduct}=="1222|1227|1280|1281|1282|1283", TAG+="uaccess"
    '')
  ];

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
    libimobiledevice
    idevicerestore
    ifuse
  ];

  nix.settings = {
    experimental-features = [
      "nix-command"
      "flakes"
    ];
    extra-substituters = [ "https://nix-community.cachix.org" ];
    extra-trusted-public-keys = [
      "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
    ];
  };

  nix.gc = {
    automatic = true;
    dates = "weekly";
    options = "--delete-older-than 14d";
  };
  nix.buildLogRetention = "14d";
  nix.optimise.automatic = true;

  system.stateVersion = "26.11";
}
