{ pkgs }:

{
  maintenance = pkgs.mkShellNoCC {
    packages = with pkgs; [
      nix-prefetch-git
      dpkg
      git
      python3
    ];
  };

  rust-gui =
    let
      runtimeLibs = with pkgs; [
        alsa-lib
        libGL
        libx11
        libxcb
        libxcursor
        libxi
        libxkbcommon
        libxrandr
        vulkan-loader
        wayland
      ];
    in
    pkgs.mkShell {
      packages = with pkgs; [
        cargo
        rustc
        pkg-config
      ];
      buildInputs = runtimeLibs;
      shellHook = ''
        export LD_LIBRARY_PATH="/run/opengl-driver/lib:${pkgs.lib.makeLibraryPath runtimeLibs}''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
      '';
    };
}
