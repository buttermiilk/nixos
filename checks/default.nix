{
  pkgs,
  manifest,
  host,
  windowsState,
  quickrestoreScript,
}:

{
  sh1m3ji = host.config.system.build.toplevel;
  dependency-updater =
    pkgs.runCommand "dependency-updater-check"
      {
        nativeBuildInputs = [ pkgs.python3 ];
      }
      ''
        python ${./dependency-updater.py} ${../dependencies/update.py}
        touch "$out"
      '';
  backup-manifest = import ./backup-manifest.nix {
    inherit pkgs manifest;
    inherit (pkgs) lib;
    backup = host.config.home-manager.users.rin.services.restic.backups.gdrive;
  };
  lanzaboote-publisher =
    pkgs.runCommand "lanzaboote-publisher-check" { nativeBuildInputs = [ pkgs.python3 ]; }
      ''
        python ${./lanzaboote-publisher.py} ${../dependencies/publish-lanzaboote.py}
        touch "$out"
      '';
  # The committed Windows desired state matches what Nix derives from the host.
  windows-desired-state = pkgs.runCommand "windows-desired-state-check" { } ''
    if ! diff -u ${../windows/sh1m3ji/state/desired-state.json} ${windowsState}; then
      echo "windows/sh1m3ji/state/desired-state.json is stale: run nix run .#update-windows-state" >&2
      exit 1
    fi
    touch "$out"
  '';
  windows-state = pkgs.runCommand "windows-state-check" { nativeBuildInputs = [ pkgs.python3 ]; } ''
    python ${./windows-state.py} ${../windows/sh1m3ji/state}
    touch "$out"
  '';
  # Windows backs up to the same repository as NixOS.
  windows-backup-settings =
    let
      settings = builtins.fromJSON (builtins.readFile ../windows/sh1m3ji/backup-settings.json);
    in
    assert settings.repository == manifest.repository;
    pkgs.runCommand "windows-backup-settings-check" { } "touch $out";
  portable-state =
    pkgs.runCommand "portable-state-check"
      {
        nativeBuildInputs = [
          pkgs.age
          pkgs.python3
          pkgs.rclone
          pkgs.restic
        ];
      }
      ''
        python ${./portable-state.py} ${../tools/portable/sh1m3ji_portable.py}
        touch "$out"
      '';
  power-modes =
    pkgs.runCommand "power-modes-check"
      {
        nativeBuildInputs = [
          (pkgs.lib.getBin pkgs.bashNonInteractive)
          pkgs.coreutils
          pkgs.python3
          pkgs.util-linux
        ];
      }
      ''
        python ${./power-modes.py} \
          ${../hosts/sh1m3ji/power-limit.sh} \
          ${../home/rin/modules/desktop/eco-mode.sh}
        touch "$out"
      '';
  quickrestore =
    pkgs.runCommand "quickrestore-check"
      {
        nativeBuildInputs = [ pkgs.python3 ];
      }
      ''
        python ${./quickrestore.py} \
          ${../tools/quickrestore} \
          ${../dependencies/upstream.json} \
          ${../secrets/secrets.yaml} \
          ${quickrestoreScript}
        touch "$out"
      '';
}
# Exercise the CI-built Lanzaboote download before its pin is committed.
// pkgs.lib.optionalAttrs (pkgs ? lzbt) {
  lanzaboote-package = pkgs.runCommand "lanzaboote-package-check" { } ''
    ${pkgs.lib.getExe pkgs.lzbt} --help >/dev/null
    test -s ${pkgs.lzbt}/share/lanzaboote/lanzaboote_stub.efi
    touch "$out"
  '';
}
