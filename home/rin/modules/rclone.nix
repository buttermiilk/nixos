{
  config,
  lib,
  osConfig,
  pkgs,
  ...
}:

let
  googleDriveToken = osConfig.sops.secrets."rin/google-drive-token".path;
  googleDriveClientId = osConfig.sops.secrets."rin/google-drive-client-id".path;
  googleDriveClientSecret = osConfig.sops.secrets."rin/google-drive-client-secret".path;
  r2AccessKeyId = osConfig.sops.secrets."rin/access-key-id".path;
  r2SecretAccessKey = osConfig.sops.secrets."rin/secret-access-key".path;
  r2Endpoint = osConfig.sops.secrets."rin/endpoint".path;
  r2Bucket = osConfig.sops.secrets."rin/bucket".path;
  rcloneConfig = "${config.xdg.configHome}/rclone/rclone.conf";

  renderRcloneConfig = pkgs.writeShellApplication {
    name = "render-rclone-config";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gnugrep
      pkgs.jq
    ];
    runtimeEnv = {
      SH1M3JI_GOOGLE_DRIVE_TOKEN = googleDriveToken;
      SH1M3JI_GOOGLE_DRIVE_CLIENT_ID = googleDriveClientId;
      SH1M3JI_GOOGLE_DRIVE_CLIENT_SECRET = googleDriveClientSecret;
      SH1M3JI_R2_ACCESS_KEY_ID = r2AccessKeyId;
      SH1M3JI_R2_SECRET_ACCESS_KEY = r2SecretAccessKey;
      SH1M3JI_R2_ENDPOINT = r2Endpoint;
      SH1M3JI_R2_BUCKET = r2Bucket;
      SH1M3JI_RCLONE_CONFIG = rcloneConfig;
    };
    text = builtins.readFile ./rclone/render-rclone-config.sh;
  };

  awsR2 = pkgs.writeShellApplication {
    name = "aws-r2";
    runtimeInputs = [
      pkgs.awscli2
      pkgs.coreutils
    ];
    runtimeEnv = {
      SH1M3JI_R2_ACCESS_KEY_ID = r2AccessKeyId;
      SH1M3JI_R2_SECRET_ACCESS_KEY = r2SecretAccessKey;
      SH1M3JI_R2_ENDPOINT = r2Endpoint;
    };
    text = builtins.readFile ./rclone/aws-r2.sh;
  };
in
{
  programs.awscli = {
    enable = true;
    package = pkgs.awscli2;
  };

  home.packages = [
    pkgs.rclone
    awsR2
  ];

  programs.zsh.initContent = lib.mkIf config.programs.zsh.enable (
    lib.mkAfter ''
      autoload -U +X bashcompinit && bashcompinit
      complete -C ${lib.getExe' pkgs.awscli2 "aws_completer"} aws-r2
    ''
  );

  home.activation.renderRcloneConfig = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    $DRY_RUN_CMD ${lib.getExe renderRcloneConfig}
  '';

  systemd.user.services.rclone-config = {
    Unit.Description = "Render rclone configuration from SOPS";
    Service = {
      Type = "oneshot";
      ExecStart = lib.getExe renderRcloneConfig;
    };
  };
}
