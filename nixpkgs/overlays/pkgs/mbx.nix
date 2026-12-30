{ lib, stdenv, rustPlatform, fetchFromGitHub, pkg-config, git, cacert, aws-lc, openssl, zstd, coreutils }:

rustPlatform.buildRustPackage rec {
  pname = "mbx";
  version = "2.7.1";

  src = fetchFromGitHub {
    owner = "jdx";
    repo = "mr-boxington";
    tag = "v${version}";
    hash = "sha256-MZziR5lL3pm3oSU89hiqjXrwVuQAwue20yElhpjXHF0=";
  };

  cargoHash = "sha256-5SKwz5H8//V6pB21rU73PTH2aU6lfciFABOI82DC0R0=";
  postPatch = lib.optionalString stdenv.hostPlatform.isLinux ''
    substituteInPlace crates/mbx/src/target_lease_tests.rs \
      --replace-fail '"/bin/sleep", "/usr/bin/sleep"' '"${lib.getExe' coreutils "sleep"}"'
  '';
  # The driver dry-run test needs a stable linker environment. mbx rejects
  # purity filtering because it depends on the build directory. Only adjust
  # the test executable's environment, leaving Cargo and rustc unchanged.
  env."CARGO_TARGET_${stdenv.hostPlatform.rust.cargoEnvVarTarget}_RUNNER" =
    "${lib.getExe' coreutils "env"} -u NIX_ENFORCE_PURITY";
  nativeBuildInputs = [ pkg-config ];
  # nixpkgs' cargo setup hook now forces system libraries: zstd-sys probes
  # pkg-config instead of falling back, openssl-sys refuses to vendor, and
  # aws-lc-sys requires a system AWS-LC. Supply each crate's library.
  buildInputs = [ aws-lc openssl zstd ];
  nativeCheckInputs = [ git ];
  cargoBuildFlags = [ "-p" "mbx" ];
  # Keep local Intel Mac builds practical while retaining release optimization.
  env.CARGO_PROFILE_RELEASE_LTO = "thin";
  env.CARGO_PROFILE_RELEASE_CODEGEN_UNITS = "16";
  cargoCheckType = "debug";
  cargoTestFlags = [ "-p" "mbx" "--lib" ];
  # S3 client tests load native TLS roots even without making network requests.
  preCheck = ''
    export SSL_CERT_FILE=${cacert}/etc/ssl/certs/ca-bundle.crt
  '';
  # Nix's rustc does not bundle rust-lld in its sysroot. Runtime toolchains
  # come from Rustup; this test specifically assumes a Rustup-style sysroot.
  checkFlags = [
    "--skip=managed_linker::tests::rust_lld_repairs_a_dangling_cached_shim"
    # Spawning the test's shell through the PTY fails in the Nix build sandbox.
    "--skip=cli::pretty::tests::pty_child_inherits_the_seeded_environment_not_the_registry"
  ];

  meta = {
    description = "Shared, self-pruning build cache for Rust projects";
    homepage = "https://github.com/jdx/mr-boxington";
    license = lib.licenses.mit;
    mainProgram = "mbx";
    platforms = lib.platforms.unix;
  };
}
