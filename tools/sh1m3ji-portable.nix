{
  age,
  python3,
  rclone,
  restic,
  sops,
  writeShellApplication,
}:

# The same script runs on Windows with the Python from the app catalog.
writeShellApplication {
  name = "sh1m3ji-portable";
  meta.description = "Find the recovery key and move portable state between NixOS and Windows snapshots";
  runtimeInputs = [
    age
    python3
    rclone
    restic
    sops
  ];
  text = ''
    exec python3 -I ${./portable/sh1m3ji_portable.py} "$@"
  '';
}
