# Shared CA trust

NixOS, nix-darwin, Home Manager, and the development shell use the policy in
`lib/ca-trust.nix`. The system adapters are `nixos-modules/ca-trust.nix` and
`nix-darwin/modules/ca-trust.nix`; Home Manager uses `home-manager/ca-trust.nix`.

The generated bundles exclude from TLS trust the eMudhra and AAA roots covered
by the pinned NixOS mitigation, including when an older package set is used on
Intel macOS. The blacklist lives in `lib/ca-blacklist.nix`. OpenSSL bundles may
retain a root with explicit rejection flags; certificate presence alone does
not establish TLS trust.
NSS 3.131.1 and newer already omit the three emSign roots, so those package
sets explicitly block only the remaining AAA root. Older pins retain all four
exclusions. This avoids passing missing certificate labels to `buildcatrust`,
which treats them as a build error. The CA trust checks exercise both the
current package set and the older Intel Darwin pin's root data.
Integrated Home Manager users share the host's generated bundle, including
`security.pki.certificates` and `security.pki.certificateFiles`. Standalone
homes and development shells use a filtered bundle from their own package set.
System-integrated clients use
`/run/current-system/etc/ssl/certs/ca-certificates.crt`, so new TLS contexts in
existing shells follow the active configuration without retaining an old store
path. Explicit `programs.caTrust.bundle` overrides retain their selected source.

The environment selects this bundle for OpenSSL/Python, Nix, curl, Git,
Requests, pip, npm, AWS clients, and gRPC clients that honor their standard
CA-file variables. `SSL_CERT_DIR` points to an immutable empty directory to
avoid adding an unrelated OpenSSL fallback store. Node uses
`NODE_OPTIONS=--use-openssl-ca` so Vite+ and downloaded Node runtimes replace
their embedded roots. `NODE_EXTRA_CA_CERTS` also points to the same filtered
bundle for clients such as native Claude Code's updater that require it
explicitly. Keep both settings: `NODE_EXTRA_CA_CERTS` alone only adds trust.
Native Claude Code is the exception: its Bun runtime loads an empty root store
when `NODE_OPTIONS` carries `--use-openssl-ca` (or `--use-system-ca`) and then
fails every API request with `UNABLE_TO_GET_ISSUER_CERT_LOCALLY`. Home Manager
defines a `claude` shell function that starts it with `NODE_OPTIONS` unset.
`.zshenv` restores the flag in the shells Claude spawns (`CLAUDECODE` set).

For Erlang/Elixir, `ERL_AFLAGS` and `ERL_ZFLAGS` pass `-config` with a
generated file that sets the `public_key` application's `cacerts_path` to the
same bundle. The file avoids the Erlang string quoting that shell, launchd and
pam_env writers mangle into an ERTS syntax error. Releases and `-config` flags
of their own merge with it. This changes the default roots
returned by `public_key:cacerts_get/0` on OTP 27.2 and newer. Mix/Hex also receive
`HEX_CACERTS_PATH`. See the [Mix TLS documentation](https://mix.hexdocs.pm/Mix.html#module-ssl-certificates).
Hex must be at least 2.5.2: older releases can still trust their bundled roots
even with this variable set ([upstream advisory](https://github.com/hexpm/hex/security/advisories/GHSA-rw8q-hg7m-cxgr)).
Update existing user archives with `mix local.hex --force` in each relevant
Mix home/runtime. Applications that pass explicit `cacerts`/`cacertfile` TLS
options, use Certifi directly, or replace application configuration can bypass
the BEAM default. In particular, this does not configure Rebar3's separate store.

Java receives `JAVA_TOOL_OPTIONS` selecting a generated PKCS#12 truststore with
`javax.net.ssl.trustStore`, `trustStoreType`, and `trustStorePassword`. This
replaces the default JSSE roots for Java commands and embedded JVMs that inherit
the environment, including separately installed JDKs. The public `changeit`
password protects store integrity; the store contains only public certificates.
`programs.caTrust.javaTrustStore` exposes its immutable path to services that
need explicit configuration. See [Oracle's JAVA_TOOL_OPTIONS documentation](https://docs.oracle.com/en/java/javase/17/troubleshoot/environment-variables-and-system-properties.html).

The Java store includes custom CAs from the shared system bundle. Conversion
imports ordinary `CERTIFICATE` entries only: Nix emits these for server-trusted
CAs, whereas `TRUSTED CERTIFICATE` entries may carry rejection flags. An override
of `programs.caTrust.bundle` must use Nix-generated or compatible PEM with only
server-trusted CAs in its ordinary entries; trusted-only inputs are unsupported.
Applications that explicitly choose another truststore, replace trust managers,
clear `JAVA_TOOL_OPTIONS`, or override its properties need separate settings.
Preserve these three properties when adding other `JAVA_TOOL_OPTIONS` settings.

Managed coding services explicitly inherit `programs.caTrust.environment`.
Linux system and Home Manager user services and Darwin launchd user jobs receive
the CA-file variables, while Node CLI flags are kept in shells and managed coding
services because packaged Electron apps may reject those flags. Applications
with private CA stores or explicit application TLS settings
still need their own updates; this does not rewrite
installed application bundles or macOS Keychains.
An Electron app launched from a shell may need `env -u NODE_OPTIONS`.

Build and activate the host configuration, then start a fresh shell. Existing
applications and services retain their inherited environment until restarted.
The bundle is generated and rooted by the configuration, so no manual edits to
MacPorts files or Nix store files are needed. Local MacPorts edits made earlier
remain separate and may be overwritten by a MacPorts upgrade.

There is no global `pkgs.cacert` overlay. Only the generated system and client
bundles are filtered, preserving cached package builds and avoiding a large
downstream rebuild. Programs that explicitly select their own bundle and ignore
the configured environment do not inherit this policy.

Validation:

```sh
nix eval --impure --json --file scripts/test-ca-trust-modules.nix
nix build .#checks.x86_64-linux.ca-trust .#checks.x86_64-linux.ca-trust-legacy --no-link
nix build .#checks.x86_64-darwin.ca-trust --no-link
nix build .#checks.x86_64-darwin.java-ca-trust --no-link
nix build .#darwinConfigurations.u3.system --no-link
```

Add new module files to Git before building so Nix can include them in the
flake source.
