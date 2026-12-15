{
  lib,
  stdenv,
  fetchgit,
  rustPlatform,
  clang,
}:

let
  source = (lib.importJSON ../upstream.json).sunbird;
  src = fetchgit {
    inherit (source) url rev hash;
    fetchSubmodules = false;
  };
  sunhookRev = "76bcec8a0327cc9bc8bd3015106879b45590a902";
  sunhookHash = "sha256-h/p1DNJd2gfhzq351GmE03WPmHyIEtfkspYdRi4NB8g=";
  sunhookSrc = fetchgit {
    url = "https://github.com/sunbird-tools/sunhook.git";
    rev = sunhookRev;
    hash = sunhookHash;
    fetchSubmodules = false;
  };
in
rustPlatform.buildRustPackage {
  pname = "sunbird";
  inherit (source) version;
  inherit src;

  # sunhook-sys compiles its C/asm hooks with clang on Linux.
  nativeBuildInputs = [ clang ];

  cargoLock = {
    lockFile = "${src}/Cargo.lock";
    outputHashes = {
      "sunhook-sys-0.1.0" = sunhookHash;
    };
  };

  cargoBuildFlags = [
    "-p"
    "phoenix-loader"
  ];
  # Loader's only unit test is Android path logic; skip the duplicate LTO link.
  doCheck = false;

  patches = [ ./sunbird-scroll-scale.patch ];

  # crates/runtime/build.rs reads SUNBIRD_VERSION when .git is absent.
  SUNBIRD_VERSION = source.version;

  # Keep rusqlite's private bundled SQLite instead of dynamically linking
  # libsqlite3 into Discord's global LD_PRELOAD symbol namespace, and expose
  # sunhook's sibling shadowhook C sources expected by sunhook-sys/build.rs.
  preBuild = ''
    unset LIBSQLITE3_SYS_USE_PKG_CONFIG
    ln -s ${sunhookSrc}/shadowhook "$NIX_BUILD_TOP/shadowhook"
  '';

  installPhase = ''
    runHook preInstall
    install -Dm755 "target/${stdenv.hostPlatform.rust.rustcTarget}/release/libphoenix.so" \
      "$out/lib/libphoenix.so"
    runHook postInstall
  '';

  meta = {
    description = "Access-gate patcher and QuickJS plugin runtime for Discord Phoenix";
    homepage = "https://sunbird.tools/";
    license = lib.licenses.eupl12;
    platforms = [ "x86_64-linux" ];
  };
}
