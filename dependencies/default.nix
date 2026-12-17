{ inputs }:

{
  # Local and recipe-only packages live under pkgs.sh1m3ji so they never shadow
  # nixpkgs attributes or pollute the global package set.
  overlay = final: _prev: {
    sh1m3ji = final.lib.makeScope final.newScope (
      self:
      let
        blenderMcp = self.callPackage ./packages/blender-mcp.nix { };
      in
      {
        inherit (blenderMcp)
          blender-mcp
          blender-mcp-extension
          blender-with-mcp
          ;
        pulsar-mouse-linux = self.callPackage "${inputs.pulsar-mouse-linux}/package.nix" {
          src = inputs.pulsar-mouse-linux;
        };
        sunbird = self.callPackage ./packages/sunbird.nix { };
        discord-phoenix = self.callPackage ./packages/discord-phoenix.nix { };
        bongocat-osu = self.callPackage ./packages/bongocat-osu.nix { };
        taiko-editor = self.callPackage ./packages/taiko-editor.nix { };
        monitask = self.callPackage ./packages/monitask.nix { };
        tosu = self.callPackage ./packages/tosu.nix { };
        neuro-cursor = self.callPackage ./packages/neuro-cursor.nix { };
      }
    );
  };

  packages = pkgs: {
    inherit (pkgs.sh1m3ji)
      pulsar-mouse-linux
      blender-mcp
      blender-mcp-extension
      blender-with-mcp
      sunbird
      discord-phoenix
      bongocat-osu
      taiko-editor
      monitask
      tosu
      neuro-cursor
      ;
  };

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
    inputs.lanzaboote.nixosModules.lanzaboote
  ];
  homeModules = [
    inputs.zen-browser.homeModules.beta
  ];
  diskoPackage = system: inputs.disko.packages.${system}.disko;
}
