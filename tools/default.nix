{
  pkgs,
  manifest,
  windowsState,
  secretsDir ? ../secrets,
}:

let
  defaultSecretsFile = secretsDir + "/secrets.yaml";
  backupSecretsFile = secretsDir + "/backup.yaml";
  sh1m3ji-portable = pkgs.callPackage ./sh1m3ji-portable.nix { };
in
{
  inherit sh1m3ji-portable;
  authorize-google-drive = pkgs.callPackage ./authorize-google-drive.nix { };
  create-migration-key-archive = pkgs.callPackage ./create-migration-key-archive.nix { };
  restore-sh1m3ji = pkgs.callPackage ./restore-sh1m3ji.nix {
    inherit
      defaultSecretsFile
      backupSecretsFile
      manifest
      sh1m3ji-portable
      ;
  };
  unlock-recovery-key = pkgs.callPackage ./unlock-recovery-key.nix {
    inherit defaultSecretsFile sh1m3ji-portable;
  };
  update-windows-state = pkgs.writeShellApplication {
    name = "update-windows-state";
    meta.description = "Write the Nix-derived Windows desired state into the repository";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      [ -f flake.nix ] && [ -d windows/sh1m3ji/state ] || { echo "run from the repository root" >&2; exit 1; }
      install -m644 ${windowsState} windows/sh1m3ji/state/desired-state.json
      echo "updated windows/sh1m3ji/state/desired-state.json"
    '';
  };
}
