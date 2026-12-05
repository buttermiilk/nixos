{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.sh1m3ji.secureBoot;
  # /var/lib is rolled back on boot; the signing keys live on /persist.
  pkiBundle = "/persist/var/lib/sbctl";
in
{
  options.sh1m3ji.secureBoot.enable = lib.mkEnableOption ''
    signing the boot chain with Lanzaboote. Create the keys with
    `sudo sbctl create-keys` before enabling, or the bootloader install fails'';

  config = lib.mkMerge [
    {
      # sbctl and Lanzaboote read the same persisted key bundle.
      # chattr (e2fsprogs) lifts the kernel's immutable flag on efivars before enrolling.
      environment.systemPackages = [
        pkgs.sbctl
        pkgs.e2fsprogs
      ];
      environment.etc."sbctl/sbctl.conf".source = (pkgs.formats.yaml { }).generate "sbctl.conf" {
        keydir = "${pkiBundle}/keys";
        guid = "${pkiBundle}/GUID";
      };
    }
    (lib.mkIf cfg.enable {
      assertions = [
        {
          assertion = pkgs ? lzbt;
          message = "Secure Boot needs the CI-built Lanzaboote mirror pin in dependencies/mirrors.json.";
        }
      ];
      boot.loader.systemd-boot.enable = lib.mkForce false;
      boot.lanzaboote = {
        enable = true;
        inherit pkiBundle;
        package = pkgs.lzbt;
        # systemd-boot's editor could otherwise change the kernel command line.
        settings.editor = false;
        # Lanzaboote does not inherit systemd-boot's boot counting.
        bootCounting.initialTries = 3;
      };
    })
  ];
}
