{
  lib,
  stdenv,
  stdenvNoCC,
  fetchurl,
  autoPatchelfHook,
  makeBinaryWrapper,
  binutils-unwrapped,
  sbsigntool,
}:

# Binaries built by CI (builders/lanzaboote.nix) and mirrored on R2.
let
  source = (lib.importJSON ../mirrors.json).lanzaboote;
  upstream = (lib.importJSON ../upstream.json).lanzaboote;
in
assert lib.assertMsg (source.rev == upstream.rev) ''
  lanzaboote: the mirrored binaries come from ${source.rev}, but the module is pinned to
  ${upstream.rev}. Wait for CI to publish a matching build before deploying.
'';
stdenvNoCC.mkDerivation {
  pname = "lzbt";
  inherit (source) version;
  src = fetchurl { inherit (source) url hash; };
  sourceRoot = ".";
  nativeBuildInputs = [
    autoPatchelfHook
    makeBinaryWrapper
  ];
  buildInputs = [ stdenv.cc.cc.lib ];
  dontBuild = true;
  dontStrip = true;

  # Same wrapper as upstream's lzbt package.
  installPhase = ''
    runHook preInstall
    install -Dm755 bin/lzbt-systemd "$out/bin/lzbt-systemd"
    install -Dm644 share/lanzaboote/lanzaboote_stub.efi "$out/share/lanzaboote/lanzaboote_stub.efi"
    mkdir -p "$out/share/doc"
    cp -r share/doc/lanzaboote "$out/share/doc/"
    makeWrapper "$out/bin/lzbt-systemd" "$out/bin/lzbt" \
      --prefix PATH : ${
        lib.makeBinPath [
          binutils-unwrapped
          sbsigntool
        ]
      } \
      --set LANZABOOTE_STUB "$out/share/lanzaboote/lanzaboote_stub.efi"
    runHook postInstall
  '';

  meta = {
    description = "Lanzaboote Secure Boot installer and UEFI stub";
    homepage = "https://github.com/nix-community/lanzaboote";
    license = lib.licenses.gpl3Only;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    mainProgram = "lzbt";
    platforms = [ "x86_64-linux" ];
  };
}
