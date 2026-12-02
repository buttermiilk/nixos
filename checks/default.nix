{
  pkgs,
  manifest,
  host,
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
}
