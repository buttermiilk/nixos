{
  defaultSecretsFile,
  sh1m3ji-portable,
  writeShellApplication,
}:

writeShellApplication {
  name = "unlock-recovery-key";
  meta.description = "Find the passphrase-protected recovery age key on a mounted drive and unlock it";
  runtimeInputs = [ sh1m3ji-portable ];
  text = ''
    if [[ $# -ge 1 && ($1 == -h || $1 == --help) ]]; then
      echo "Usage: unlock-recovery-key OUTPUT [--search-root DIR]..."
      echo "Looks for 'Machine Backup Files/sh1m3ji-age-pq-recovery.txt[.age]' on mounted drives."
      exit 0
    fi
    if [[ $# -lt 1 ]]; then
      echo "Usage: unlock-recovery-key OUTPUT [--search-root DIR]..." >&2
      exit 2
    fi
    output=$1
    shift
    umask 077
    exec sh1m3ji-portable find-key --secrets-file ${defaultSecretsFile} --output "$output" "$@"
  '';
}
