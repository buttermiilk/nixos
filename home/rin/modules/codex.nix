{
  config,
  lib,
  osConfig,
  pkgs,
  ...
}:

{
  programs.codex = {
    enable = true;
    mutableSettings = true;

    settings = {
      model = "gpt-6.1-sol";
      model_reasoning_effort = "high";

      approvals_reviewer = "auto_review";

      projects."${config.home.homeDirectory}/nixConfig".trust_level = "trusted";

      notice.hide_rate_limit_model_nudge = true;

      tui.model_availability_nux = {
        "gpt-6.1-sol" = 4;
        "gpt-6-astra" = 4;
      };

      model_providers.modelapi = {
        name = "ModelAPI";
        base_url = "https://modelapi.vn/v1";
        wire_api = "responses";
        auth = {
          command = lib.getExe' pkgs.coreutils "cat";
          args = [
            osConfig.sops.secrets."rin/modelapi-key".path
          ];
        };
      };

      mcp_servers.blender = {
        command = lib.getExe pkgs.sh1m3ji.blender-mcp;
        default_tools_approval_mode = "prompt";
        startup_timeout_sec = 20;
        tool_timeout_sec = 120;
      };
    };

    profiles = {
      modelapi = {
        model_provider = "modelapi";
      };
      chatgpt = {
        model_provider = "openai";
      };
    };
  };
}
