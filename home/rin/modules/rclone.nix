{
  config,
  lib,
  osConfig,
  pkgs,
  ...
}:

let
  r2AccessKeyId = osConfig.sops.secrets."rin/access-key-id".path;
  r2SecretAccessKey = osConfig.sops.secrets."rin/secret-access-key".path;
  r2Endpoint = osConfig.sops.secrets."rin/endpoint".path;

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
  programs.rclone = {
    enable = true;
    remotes = {
      gdrive = {
        config = {
          type = "drive";
          scope = "drive";
        };
        secrets = {
          client_id = osConfig.sops.secrets."rin/google-drive-client-id".path;
          client_secret = osConfig.sops.secrets."rin/google-drive-client-secret".path;
          token = osConfig.sops.secrets."rin/google-drive-token".path;
        };
      };
      r2-s3 = {
        config = {
          type = "s3";
          provider = "Cloudflare";
          acl = "private";
          no_check_bucket = true;
        };
        secrets = {
          access_key_id = r2AccessKeyId;
          secret_access_key = r2SecretAccessKey;
          endpoint = r2Endpoint;
        };
      };
    };
  };

  programs.awscli = {
    enable = true;
    package = pkgs.awscli2;
  };

  home.packages = [ awsR2 ];

  programs.zsh.initContent = lib.mkIf config.programs.zsh.enable (
    lib.mkAfter ''
      autoload -U +X bashcompinit && bashcompinit
      complete -C ${lib.getExe' pkgs.awscli2 "aws_completer"} aws-r2
    ''
  );
}
