{
  age,
  coreutils,
  gnused,
  gnutar,
  writeShellApplication,
}:

writeShellApplication {
  name = "create-migration-key-archive";
  meta.description = "Create an age-encrypted archive of local SSH, GPG, and service credentials";
  runtimeInputs = [
    age
    coreutils
    gnused
    gnutar
  ];
  text = builtins.readFile ./create-migration-key-archive.sh;
}
