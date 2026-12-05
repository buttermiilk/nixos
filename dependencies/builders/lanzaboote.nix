# CI only. The host uses packages/lanzaboote.nix, which downloads these binaries.
{
  lib,
  pkgs,
  runCommand,
}:

let
  pin = (lib.importJSON ../upstream.json).lanzaboote;
  source = builtins.fetchTree {
    type = "github";
    inherit (pin)
      owner
      repo
      rev
      narHash
      ;
  };
  # Build with the crane and Rust toolchain revisions upstream locked for this release.
  upstreamLock = lib.importJSON "${source}/flake.lock";
  locked =
    name:
    builtins.fetchTree {
      inherit (upstreamLock.nodes.${name}.locked)
        type
        owner
        repo
        rev
        narHash
        ;
    };
  upstream = import "${source}/nix/packages/default.nix" {
    inherit pkgs;
    crane = import (locked "crane") { inherit pkgs; };
    rust-overlay = locked "rust-overlay";
  };
in
runCommand "lanzaboote-ci-${pin.version}"
  {
    passthru = { inherit source; };
  }
  ''
    mkdir -p "$out/bin" "$out/share/lanzaboote" "$out/share/doc/lanzaboote"
    cp ${upstream.lzbt}/bin/lzbt-systemd "$out/bin/"
    cp ${upstream.stub}/bin/lanzaboote_stub.efi "$out/share/lanzaboote/"
    cp ${source}/LICENSE ${source}/README.md "$out/share/doc/lanzaboote/"
  ''
