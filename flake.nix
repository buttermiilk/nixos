{
  description = "sh1m3ji — rin's NixOS configuration";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";

    nixos-hardware = {
      url = "github:NixOS/nixos-hardware";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    antigravity = {
      url = "github:jacopone/antigravity-nix";
      flake = false;
    };

    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    home-manager = {
      url = "github:nix-community/home-manager/release-26.11";
      inputs.nixpkgs.follows = "nixpkgs";
    };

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

    nixcord = {
      url = "github:4evy/nixcord";
      inputs.nixpkgs.follows = "nixpkgs";

      inputs.nixpkgs-packages.follows = "nixpkgs";
      inputs.home-manager.follows = "home-manager";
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
      dependencies = import ./dependencies { inherit inputs; };
      sh1m3ji = nixpkgs.lib.nixosSystem {
        inherit system;
        specialArgs = { inherit dependencies; };
        modules = [
          ./hosts/sh1m3ji
          ./hosts/sh1m3ji/integrations.nix
        ];
      };
      pkgs = sh1m3ji.pkgs;
      manifest = import ./hosts/sh1m3ji/backup-manifest.nix;
      sh1m3ji-portable = pkgs.callPackage ./tools/sh1m3ji-portable.nix { };
      windowsState = import ./windows/sh1m3ji/state {
        inherit pkgs;
        host = sh1m3ji;
      };
      tools = {
        inherit sh1m3ji-portable;
        authorize-google-drive = pkgs.callPackage ./tools/authorize-google-drive.nix { };
        create-migration-key-archive = pkgs.callPackage ./tools/create-migration-key-archive.nix { };
        restore-sh1m3ji = pkgs.callPackage ./tools/restore-sh1m3ji.nix {
          defaultSecretsFile = ./secrets/secrets.yaml;
          backupSecretsFile = ./secrets/backup.yaml;
          inherit manifest sh1m3ji-portable;
        };
        unlock-recovery-key = pkgs.callPackage ./tools/unlock-recovery-key.nix {
          defaultSecretsFile = ./secrets/secrets.yaml;
          inherit sh1m3ji-portable;
        };
        publish-quickrestore = pkgs.callPackage ./tools/publish-quickrestore.nix {
          defaultSecretsFile = ./secrets/secrets.yaml;
          upstreamFile = ./dependencies/upstream.json;
          inherit manifest;
        };
        update-windows-state = pkgs.writeShellApplication {
          name = "update-windows-state";
          meta.description = "Write the Nix-derived Windows desired state into the repository";
          text = ''
            [ -f flake.nix ] && [ -d windows/sh1m3ji/state ] || { echo "run from the repository root" >&2; exit 1; }
            install -m644 ${windowsState} windows/sh1m3ji/state/desired-state.json
            echo "updated windows/sh1m3ji/state/desired-state.json"
          '';
        };
      };
      mkApp = package: {
        type = "app";
        program = nixpkgs.lib.getExe package;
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
          concord = pkgs.concord-client;
        };
      apps.${system} = builtins.mapAttrs (_: mkApp) tools;
      devShells.${system} = import ./devshells { inherit pkgs; };
      checks.${system} = import ./checks {
        inherit pkgs manifest windowsState;
        host = sh1m3ji;
        quickrestoreScript = tools.publish-quickrestore.script;
      };
    };
}
