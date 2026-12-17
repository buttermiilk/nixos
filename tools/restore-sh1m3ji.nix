{
  age,
  backupSecretsFile,
  coreutils,
  defaultSecretsFile,
  findutils,
  gnutar,
  jq,
  lib,
  manifest,
  rclone,
  restic,
  sh1m3ji-portable,
  sops,
  util-linux,
  writeShellApplication,
}:

writeShellApplication {
  name = "restore-sh1m3ji";
  meta.description = "Restore the encrypted sh1m3ji snapshot from a live ISO";
  runtimeInputs = [
    age
    coreutils
    findutils
    gnutar
    jq
    rclone
    restic
    sh1m3ji-portable
    sops
    util-linux
  ];
  runtimeEnv = {
    SH1M3JI_DEFAULT_SECRETS_FILE = "${defaultSecretsFile}";
    SH1M3JI_BACKUP_SECRETS_FILE = "${backupSecretsFile}";
    SH1M3JI_RESTIC_REPOSITORY = manifest.repository;
    SH1M3JI_RESTIC_HOSTNAME = manifest.hostname;
    SH1M3JI_RCLONE_PROGRAM = lib.getExe rclone;
  };
  text = builtins.readFile ./restore-sh1m3ji.sh;
}
