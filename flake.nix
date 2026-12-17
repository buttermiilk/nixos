{
  description = "sh1m3ji — rin's NixOS configuration";

  nixConfig = {
    extra-substituters = [ "https://nix-community.cachix.org" ];
    extra-trusted-public-keys = [
      "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
    ];
  };

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";

    nixos-hardware = {
      url = "github:NixOS/nixos-hardware";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    home-manager = {
      url = "github:nix-community/home-manager/release-26.11";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Keep Lanzaboote's own nixpkgs lock so nix-community.cachix.org serves
    # prebuilt lzbt + UEFI stub binaries instead of compiling Rust locally.
    lanzaboote.url = "github:nix-community/lanzaboote/v1.2.0";

    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    zen-browser = {
      url = "github:0xc000022070/zen-browser-flake/beta";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.home-manager.follows = "home-manager";
    };

    pulsar-mouse-linux = {
      url = "github:packerlschupfer/pulsar-mouse-linux";
      flake = false;
    };

    artcraft = {
      url = "github:ipeglin/artcraft-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    inputs@{ nixpkgs, ... }:
    let
      system = "x86_64-linux";
      inherit (nixpkgs) lib;
      dependencies = import ./dependencies { inherit inputs; };
      sh1m3ji = lib.nixosSystem {
        inherit system;
        specialArgs = { inherit dependencies; };
        modules = [
          ./hosts/sh1m3ji
          ./hosts/sh1m3ji/integrations.nix
        ];
      };
      pkgs = sh1m3ji.pkgs;
      manifest = import ./hosts/sh1m3ji/backup-manifest.nix;
      windowsState = import ./windows/sh1m3ji/state {
        inherit pkgs;
        timeZone = sh1m3ji.config.time.timeZone;
        locale = sh1m3ji.config.i18n.defaultLocale;
        useVietnamese = lib.any (
          addon:
          lib.hasPrefix "fcitx5-lotus" (addon.pname or "")
          || lib.hasPrefix "fcitx5-unikey" (addon.pname or "")
        ) sh1m3ji.config.i18n.inputMethod.fcitx5.addons;
        terminalFont = "${builtins.head sh1m3ji.config.fonts.fontconfig.defaultFonts.monospace} Mono";
        darkMode = sh1m3ji.config.home-manager.users.rin.gtk.colorScheme == "dark";
      };
      tools = import ./tools {
        inherit pkgs manifest windowsState;
      };
      mkApp = package: {
        type = "app";
        program = lib.getExe package;
        meta.description = package.meta.description or package.name;
      };
    in
    {
      nixosConfigurations.sh1m3ji = sh1m3ji;
      overlays.default = dependencies.overlay;
      formatter.${system} = pkgs.nixfmt-tree;
      packages.${system} =
        dependencies.packages pkgs
        // tools
        // {
          disko = dependencies.diskoPackage system;
        };
      apps.${system} = builtins.mapAttrs (_: mkApp) tools;
      devShells.${system} = import ./devshells { inherit pkgs; };
      checks.${system} = import ./checks {
        inherit pkgs manifest windowsState;
        host = sh1m3ji;
      };
    };
}
