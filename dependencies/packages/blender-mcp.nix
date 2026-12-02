{
  blender,
  fetchgit,
  lib,
  makeWrapper,
  python3Packages,
  stdenvNoCC,
  symlinkJoin,
}:

let
  source = (lib.importJSON ../upstream.json).blender-mcp;
  src = fetchgit {
    inherit (source) url rev hash;
    fetchSubmodules = false;
  };
  inherit (source) version;

  blender-mcp = python3Packages.buildPythonApplication {
    pname = "blender-mcp";
    inherit version;

    src = "${src}/mcp";
    pyproject = true;

    build-system = [ python3Packages.setuptools ];

    dependencies =
      with python3Packages;
      [
        docutils
        mcp_1
        pyyaml
      ]
      ++ python3Packages.mcp_1.optional-dependencies.cli;

    pythonImportsCheck = [ "blmcp" ];

    meta = {
      description = "Official Blender Lab MCP server";
      homepage = "https://www.blender.org/lab/mcp-server/";
      license = lib.licenses.gpl3Plus;
      mainProgram = "blender-mcp";
      platforms = lib.platforms.all;
    };
  };

  blender-mcp-extension = stdenvNoCC.mkDerivation {
    pname = "blender-mcp-extension";
    inherit version;

    dontUnpack = true;

    installPhase = ''
      runHook preInstall

      mkdir -p "$out/system"
      cp -r ${src}/addon/blender_mcp_addon "$out/system/mcp"

      runHook postInstall
    '';

    meta = {
      description = "Official Blender Lab MCP system extension";
      homepage = "https://www.blender.org/lab/mcp-server/";
      license = lib.licenses.gpl3Plus;
      platforms = lib.platforms.all;
    };
  };

  blender-with-mcp = symlinkJoin {
    name = "blender-with-mcp-${blender.version}";
    paths = [ blender ];
    nativeBuildInputs = [ makeWrapper ];

    postBuild = ''
      wrapProgram "$out/bin/blender" \
        --set BLENDER_SYSTEM_EXTENSIONS "${blender-mcp-extension}" \
        --add-flags "--addons bl_ext.system.mcp"
    '';

    passthru = {
      blenderMcpExtension = blender-mcp-extension;
      unwrapped = blender;
    };

    meta = blender.meta // {
      description = "${blender.meta.description} with the Blender Lab MCP extension";
      mainProgram = "blender";
    };
  };
in
{
  inherit
    blender-mcp
    blender-mcp-extension
    blender-with-mcp
    ;
}
