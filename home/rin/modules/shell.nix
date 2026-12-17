{
  lib,
  osConfig,
  pkgs,
  ...
}:

let
  githubPatPath = osConfig.sops.secrets."rin/github-pat".path;
  githubCredentialHelper = pkgs.writeShellApplication {
    name = "git-credential-github-sops";
    runtimeEnv.GITHUB_PAT_FILE = githubPatPath;
    text = builtins.readFile ./shell/git-credential-github-sops.sh;
  };
in
{
  services.ssh-agent.enable = true;
  programs.gpg.enable = true;

  services.gpg-agent = {
    enable = true;
    enableZshIntegration = true;
    pinentry.package = pkgs.pinentry-qt;
  };

  programs.zsh = {
    enable = true;
    profileExtra = ''
      if [[ -z "$DISPLAY" && "''${XDG_VTNR:-0}" == 1 ]]; then
        exec startx
      fi
    '';
    autosuggestion.enable = true;
    syntaxHighlighting.enable = true;
    historySubstringSearch.enable = true;
    plugins = [
      {
        name = "powerlevel10k";
        src = pkgs.zsh-powerlevel10k;
        file = "share/zsh/themes/powerlevel10k/powerlevel10k.zsh-theme";
      }
    ];
    shellAliases = {
      ls = "ls --color=auto";
      grep = "grep --color=auto";
      ll = "ls -l";
      "cd.." = "cd ..";
      stab = "shutdown now";
    };
    oh-my-zsh = {
      enable = true;
      theme = "";
      plugins = [
        "git"
        "sudo"
        "extract"
        "colored-man-pages"
        "z"
      ];
      extraConfig = ''
        DISABLE_AUTO_TITLE="true"
        ENABLE_CORRECTION="true"
        COMPLETION_WAITING_DOTS="true"
      '';
    };
    initContent = lib.mkMerge [
      (lib.mkOrder 200 ''
        if [[ -z "$ZELLIJ" && -t 0 && -t 1 ]]; then
          zellij attach -c
          exit
        fi
      '')

      (lib.mkOrder 890 ''
        if [[ -r "$HOME/.p10k.zsh" ]]; then
          source "$HOME/.p10k.zsh"
        else
          source ${pkgs.zsh-powerlevel10k}/share/zsh/themes/powerlevel10k/config/p10k-classic.zsh
        fi
      '')
      (lib.mkOrder 1000 ''
        autoload -Uz add-zsh-hook
        _sh1m3ji_set_title() {
          local title="$1"
          if [[ -n "$ZELLIJ" ]]; then
            zellij action rename-tab "$title" >/dev/null 2>&1 &!
          fi
          printf '\033]0;%s\007' "$title"
        }
        _sh1m3ji_title_preexec() {
          local words=(''${=1}) word cmd=""
          for word in "''${words[@]}"; do
            [[ "$word" == *=* || "$word" == sudo || "$word" == env || "$word" == command || "$word" == exec ]] && continue
            cmd="''${word##*/}"
            break
          done
          [[ -n "$cmd" ]] && _sh1m3ji_set_title "$cmd"
        }
        _sh1m3ji_title_precmd() {
          local dir="''${PWD/#$HOME/~}"
          [[ "$dir" != "~" && "$dir" != "/" ]] && dir="''${dir##*/}"
          _sh1m3ji_set_title "$dir"
        }
        add-zsh-hook preexec _sh1m3ji_title_preexec
        add-zsh-hook precmd _sh1m3ji_title_precmd

        clear
        echo "Hey there!"
        echo "I'm Yomikawa in a terminal. Work your heart out!"
        echo ""
      '')
    ];
  };

  programs.git = {
    enable = true;
    ignores = [
      "*~"
      "*.swp"
      "*.swo"
      ".DS_Store"
      ".direnv/"
      "result"
      "result-*"
      "AGENTS.md"
      ".agents/"
      "CLAUDE.md"
      ".claude/"
      ".codex/"
    ];

    settings = {
      user = {
        name = "miilk";
        email = "53138512+buttermiilk@users.noreply.github.com";
        signingKey = "6EEA8F49B00E0EEA3A3164DEA9B7F275D0F64688";
      };

      commit.gpgSign = true;
      tag.gpgSign = true;
      gpg.format = "openpgp";

      init.defaultBranch = "main";

      credential."https://github.com" = {
        username = "buttermiilk";
        helper = lib.getExe githubCredentialHelper;
      };
    };
  };

  programs.ssh = {
    enable = true;
    enableDefaultConfig = false;

    settings."company" = {
      HostName = "82.38.134.105";
      User = "rin";
      Port = 22;
      IdentityFile = osConfig.sops.secrets."rin/ssh/company".path;
      IdentitiesOnly = true;
      AddKeysToAgent = "yes";
    };
  };

  programs.zellij = {
    enable = true;
    enableZshIntegration = false;
    settings = {
      show_startup_tips = false;
      show_release_notes = false;
    };
  };

  home.sessionVariables = {
    EDITOR = "nvim";
    TERMINAL = "kitty";
  };
}
