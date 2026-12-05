{ inputs }:

let
  mirrors = builtins.fromJSON (builtins.readFile ./mirrors.json);
  hasLanzaboote = mirrors ? lanzaboote;
  # Module source only; the binaries come from the CI-built mirror pin.
  lanzabooteSource = builtins.fetchTree (
    {
      type = "github";
    }
    // builtins.removeAttrs (builtins.fromJSON (builtins.readFile ./upstream.json)).lanzaboote [
      "version"
    ]
  );
in
{
  # External recipes are built with the host's pkgs; their helper flakes are unused.
  overlay =
    final: _prev:
    let
      blenderMcp = final.callPackage ./packages/blender-mcp.nix { };
    in
    {
      inherit (blenderMcp)
        blender-mcp
        blender-mcp-extension
        blender-with-mcp
        ;
      google-antigravity-cli = final.callPackage "${inputs.antigravity}/pkgs/cli.nix" { };
      discord-lean = final.callPackage "${inputs.nixcord}/pkgs/discord" { withTTS = false; };
      pulsar-mouse-linux = final.callPackage "${inputs.pulsar-mouse-linux}/package.nix" {
        src = inputs.pulsar-mouse-linux;
      };

      concord-client = final.callPackage ./packages/concord.nix { };
      sunbird = final.callPackage ./packages/sunbird.nix { };
      discord-phoenix = final.callPackage ./packages/discord-phoenix.nix { };
      bongocat-osu = final.callPackage ./packages/bongocat-osu.nix { };
      taiko-editor = final.callPackage ./packages/taiko-editor.nix { };
      monitask = final.callPackage ./packages/monitask.nix { };
      tosu = final.callPackage ./packages/tosu.nix { };
      neuro-cursor = final.callPackage ./packages/neuro-cursor.nix { };
      osu-winello-icon = ./assets/osu-winello.png;
    }
    // (if hasLanzaboote then { lzbt = final.callPackage ./packages/lanzaboote.nix { }; } else { });

  packages =
    pkgs:
    {
      osu-winello-icon = pkgs.runCommand "osu-winello-icon" { } ''
        cp ${./assets/osu-winello.png} "$out"
      '';
      inherit (pkgs)
        google-antigravity-cli
        discord-lean
        pulsar-mouse-linux
        blender-mcp
        blender-mcp-extension
        blender-with-mcp
        concord-client
        sunbird
        discord-phoenix
        bongocat-osu
        taiko-editor
        monitask
        tosu
        neuro-cursor
        ;
    }
    // (if hasLanzaboote then { inherit (pkgs) lzbt; } else { });

  # Hardware choices belong to each host; the catalog supplies named modules.
  hardwareModules = {
    intel = inputs.nixos-hardware.nixosModules.common-cpu-intel;
    laptop = inputs.nixos-hardware.nixosModules.common-pc-laptop;
    ssd = inputs.nixos-hardware.nixosModules.common-pc-laptop-ssd;
  };

  nixosModules = [
    inputs.disko.nixosModules.disko
    inputs.sops-nix.nixosModules.sops
    inputs.artcraft.nixosModules.default
    inputs.home-manager.nixosModules.home-manager
    "${lanzabooteSource}/nix/modules/lanzaboote.nix"
  ];
  homeModules = [
    inputs.zen-browser.homeModules.beta
    inputs.nixcord.homeModules.nixcord
  ];
  diskoPackage = system: inputs.disko.packages.${system}.disko;
}
