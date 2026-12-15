{
  awscli2,
  defaultSecretsFile,
  manifest,
  python3,
  runCommand,
  upstreamFile,
  writeShellApplication,
}:

let
  renderedScript =
    runCommand "quickrestore.ps1"
      {
        nativeBuildInputs = [ python3 ];
      }
      ''
        python3 -I ${./quickrestore/render.py} \
          --template ${./quickrestore/Quick-Restore-Osu.ps1} \
          --upstream ${upstreamFile} \
          --secrets ${defaultSecretsFile} \
          --repository ${manifest.repository} \
          --linux-host ${manifest.hostname} \
          --output "$out"
      '';
in
(writeShellApplication {
  name = "publish-quickrestore";
  meta.description = "Render and publish the Windows osu! quick-restore script to Cloudflare R2";
  runtimeInputs = [
    awscli2
    python3
  ];
  runtimeEnv = {
    SH1M3JI_QUICKRESTORE_SCRIPT = "${renderedScript}";
  };
  text = ''
    exec python3 -I ${./quickrestore/publish.py} "$@"
  '';
}).overrideAttrs
  (_: {
    passthru.script = renderedScript;
  })
