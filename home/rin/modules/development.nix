{ pkgs, ... }:

{
  home.packages = with pkgs; [
    # Toolchains & runtimes
    cargo
    rustc
    go
    python3
    nodejs_24
    pnpm
    bun
    php
    phpPackages.composer
    cmake
    ninja
    gnumake
    gcc
    gdb
    pkg-config

    # AI & platform CLIs
    flyctl
    gh
    claude-code
    antigravity-cli

    # General & agent-friendly CLI utilities
    bat
    bc
    curl
    delta
    dnsutils
    fd
    ffmpeg
    file
    gnutar
    imagemagick
    lsof
    p7zip
    psmisc
    sqlite
    strace
    tree
    xdotool
    yq-go
    zstd

    # PDF / document tools
    poppler-utils
    python3Packages.pymupdf
    qpdf
    ghostscript

    # Language servers, linters & formatters
    nixd
    nixfmt
    clang-tools
    rust-analyzer
    gopls
    basedpyright
    ruff
    vtsls
    astro-language-server
    tailwindcss-language-server
    vscode-langservers-extracted
    intelephense
    dockerfile-language-server
    docker-compose-language-service
    yaml-language-server
    marksman
    bash-language-server
    shellcheck
    taplo
  ];
}
