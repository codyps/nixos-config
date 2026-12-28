# Primary AI environment

`containers.warbler-ai` is the primary AI environment, a persistent NixOS system
named `warbler-ai`. The legacy host `cody-ai` account and home remain for
recovery; the host's `codex-ai.service` is disabled. The container's root, home,
SSH host keys, and application state live under
`/var/lib/nixos-containers/warbler-ai`, covered
by Warbler's encrypted `/var/lib` persistence. Do not destroy this directory
when rebuilding. The host home is not mounted into the container.

The machine is named `warbler-ai` rather than `ai` because systemd-machined
publishes every registered machine name as an authoritative DNS domain. A
machine named `ai` shadows the real `.ai` TLD, so lookups such as `z.ai` and
`api.z.ai` return NXDOMAIN. The first switch from the old name stops
`container@ai` via a unit conflict and migrates `/var/lib/nixos-containers/ai`
to `/var/lib/nixos-containers/warbler-ai` before the renamed container starts.

## Network and login

The container has a private network namespace and a macvlan on wired `eno1`.
It requests its own LAN DHCP lease with a fixed, locally administered MAC and hostname
`warbler-ai`. Reserve that MAC on the router for a stable IP. This is a separate
LAN address, not a separate VLAN or a restriction on outbound LAN access.
Warbler's existing interface, DHCP identity, and SSH endpoint are unchanged.
Wi-Fi is not a fallback for this container.

From another LAN machine, connect using the DHCP address or mDNS:

```sh
ssh cody-ai@warbler-ai.local
```

The account accepts the existing public keys from `nixos/ssh-auth.nix`, has no
sudo access, and allows ordinary SSH/SFTP and forwarding within the container.
It has a separate SSH host identity. The shared Home Manager SSH config maps
`warbler-ai` to `cody-ai@warbler-ai.bed.einic.org:22`, overriding old local
aliases for that name. Point the desktop connection at `warbler-ai`. The separate
`warbler-ai-tailscale` alias uses `cody-ai@warbler.little-moth.ts.net:2223` for
clients connected to the tailnet. mDNS clients can also use `warbler-ai.local`.

Through Warbler's Tailscale address, use port **2223** (2222 remains reserved
for initrd SSH):

```sh
ssh -p 2223 cody-ai@warbler.little-moth.ts.net
```

The short name `warbler` can resolve to LAN addresses before its Tailscale
address, causing port 2223 connections to stall. To keep using
`ssh cody-ai@warbler -p 2223`, add this to your SSH client configuration
(on clients that include `~/.ssh/config.d/*`, use a file in that directory):

```sshconfig
Match originalhost warbler exec "test %p = 2223"
  HostName warbler.little-moth.ts.net

Host *
```

This selects the Tailscale hostname only for port 2223; ordinary host SSH
continues to use its existing address selection.

In t3, use that hostname, user `cody-ai`, and SSH port `2223`. This endpoint
presents the container's SSH host key, not Warbler's host key. The socket binds
only to `tailscale0`; port 2223 is not exposed on the LAN. A dedicated private
veth pair (`10.79.0.1/24` on the host, `10.79.0.2/24` in the guest) carries the proxy
traffic without changing the guest's LAN DHCP lease or default route. No
Tailscale subnet route or separate container Tailscale identity is required.

The SSH proxy stops with its socket when `tailscale0` disappears and starts
listening again when the interface returns. Restarting Tailscale can disconnect
proxied SSH sessions, but does not restart the AI container. This also avoids
retaining a listener bound to a removed interface across NixOS activations.

Warbler also advertises **`10.79.0.2/32`** as a Tailscale subnet route. Once
approved in the Tailscale admin console (or by an auto-approver), clients that
accept subnet routes can use `ssh cody-ai@10.79.0.2` on the normal port 22.
Only the container IP is advertised; the rest of `10.79.0.0/24` is not.
Tailscale's default subnet SNAT provides the return path, preserving the
container's LAN default route. The `10.78.0.0/24` range belongs to the Actions
VM scaler and must not be reused for this container.

The container trusts the private `ai-ssh` interface, so its firewall allows all
ports and protocols through the `10.79.0.2` subnet route. Services must listen on
that address or a wildcard address to be reachable. The LAN interface retains
its firewall and explicit port allowances.

Macvlan does not allow direct communication between the host and its own child
interface. Administer locally through the container manager instead:

```sh
ssh cody@warbler 'sudo nixos-container run warbler-ai -- ip -4 address show mv-eno1'
ssh -t cody@warbler 'sudo nixos-container root-login warbler-ai'
```

GitHub HTTPS operations default to this account's own `gh` login through
Nix-managed `/etc/gitconfig`. See [GitHub HTTPS authentication](ai-harnesses.md#github-https-authentication)
for defaults and repository overrides.
The same shared module also applies your Git identity at activation. See
[setup coverage and remaining logins](ai-harnesses.md#setup-coverage-and-remaining-logins)
for the automated setup, login checks, and unattended credential options.

## Services and compatibility

### Performance and memory analysis

The container includes `perf`, Valgrind (including Massif and
Callgrind), heaptrack, GDB, strace, sysstat (`pidstat`, `iostat`, `mpstat`), htop,
smem, GNU time, hyperfine, and FlameGraph tools. They are on the PATH for both
SSH sessions and agent/user-service tasks.
Their environment sets `SYSFS_PATH=/sys` so perf discovers events correctly
through nspawn's assembled sysfs mounts.

For example, run `perf stat -- ./program`,
`perf record -g --call-graph dwarf -- ./program`, `perf report`,
`heaptrack ./program`, `heaptrack_print heaptrack.program.*.gz`,
`valgrind --tool=massif ./program`, or `pidstat -r -u -p PID 1`.
Use `gdb -p PID` or `strace -p PID` to attach to a running `cody-ai` process.
Hardware counter availability depends on the host CPU; `perf stat -e task-clock
-- ./program` uses a software event.

The host sets `kernel.perf_event_paranoid=1` for per-process user/kernel profiling
and `kernel.yama.ptrace_scope=0` for attachment to same-user dumpable processes.
These settings apply to **all of Warbler**, including other local users. The
container allows the perf and debugger syscalls but grants no additional user
capabilities or sudo access. System-wide perf (`perf -a`), raw kernel tracing,
and inspecting other users' processes remain privileged operations.

After deploying this change, restart `container@warbler-ai.service` on Warbler
during an idle window: the nspawn syscall filter cannot be updated by guest
reload. This restart interrupts running container sessions and tasks.

The container runs its own systemd, D-Bus, and SSH server. Its `cody-ai` user
has lingering enabled, so the user manager starts at boot and survives logout.
SSH and agent tasks share the container filesystem and user-manager sockets.
User services inherit the coding tool PATH without requiring a login shell.

The container uses the same [AI user configuration](../../nixos-modules/ai-container/ai-user-config.nix) as the
host's `cody-ai` account: Cody's tmux config is linked into `~/.tmux.conf`, and
every container activation applies `codex-configure` to the mutable Codex
config, including existing files. See the [Codex defaults](../../config/codex.md)
for the settings and preservation behavior. No separate Home Manager switch is
needed; new tmux servers and Codex sessions pick up the settings.

`/bin/bash`, `/bin/kill`, `/usr/bin/env`, and selected `/usr/bin` command aliases
support conventional scripts. `nix-ld` supports standard Linux dynamic loaders.
This remains NixOS: software that requires apt, arbitrary FHS libraries, a
desktop, GPU access, or privileged installation may need additional packaging.

### USB/IP

The container shares Warbler's kernel and cannot load modules itself, so Warbler
loads `usbip-core`, `vhci-hcd`, and `usbip-host`. The guest has the matching
`usbip` and `usbipd` tools. As `cody-ai`, list, attach, and detach kernel USB/IP
devices using the remote server address or the local endpoint of a tunnel.
The new device mounts take effect on the first container restart after deployment.

```sh
usbip list -r SERVER
usbip attach -r SERVER -b BUSID
usbip port
usbip detach -p PORT
```

The guest can write the shared controller's attach and detach controls. Host
udev exposes the resulting virtual USB device nodes under the guest's
`/dev/bus/usb`. USBGuard automatically allows imports under the kernel's
`vhci_hcd` controller. The physical USB ports still use Warbler's existing
allowlist. Choose a USB/IP server you trust, since Warbler's kernel handles
its imported devices. Direct userspace USB/IP clients can connect to their
remote servers as before.

A camera's connection mode is a camera setting, not a kernel module. For
example, a Fujifilm X-T4 exposes PTP in `USB TETHER SHOOTING AUTO` or
`USB TETHER SHOOTING FIXED`; `USB CARD READER` exposes mass storage instead.

### Shell environments and history

`nix-shell`, `nix develop`, and flake commands are available to `cody-ai`.
Both `<nixpkgs>` (including `nix-shell -p`) and the `nixpkgs` flake registry entry
use the nixpkgs source pinned by this configuration; no channel setup is needed.

Interactive Bash sessions load Atuin with the shared history/search settings.
Ctrl-R opens Atuin search; the up arrow keeps normal Bash behavior. History stays
in the container user's home, with a socket-activated `atuin-daemon` user service.
Existing Bash history can be imported with `atuin import bash`; syncing requires
the user's own Atuin login.

Bash also loads direnv with [nix-direnv](https://github.com/nix-community/nix-direnv),
which caches Nix environments for faster reuse. In a project with a `flake.nix`,
add `use flake` to `.envrc`; for a legacy `shell.nix`, use `use nix`.
Run `direnv allow` after reviewing the file.
Agent tasks and other noninteractive commands can use `direnv exec . COMMAND`.
Open a new shell after activation to pick up the hooks.

### Agent services

Both `warbler-ai` and `crow-ai` import the [shared AI container module](../../nixos-modules/ai-container).
Guest tools, compatibility paths, account defaults, and Codex services belong
there so fixes apply to both hosts. Host networking stays under `hosts/`.

The ChatGPT Files pane streams remote Unix files through `/bin/cat`. The
[shared remote AI module](../../nixos-modules/remote-ai.nix) provides that
link through tmpfiles on `crow`, `crow-ai`, `warbler`, and `warbler-ai`.

Codex runs in the foreground as a **user** service. Systemd tracks the actual
app-server process; there is no detached-daemon PID-file watchdog or native
updater. This prevents updater failures from terminating healthy sessions.
The server uses the dedicated `~/.codex/packages/app-server-daemon/current`
package when installed, falling back to the standalone CLI for initial setup.

The guest `codex` wrapper sends default `app-server --listen unix://` launches
and daemon start/bootstrap requests to `systemctl --user start codex-ai.service`.
These requests return systemctl's exit status and use the service configuration.
Use `codex app-server proxy` for a client connection. Running the package binary
directly bypasses the wrapper. If another process owns the socket, systemd
backs off from two seconds to five minutes between retries. Check
`journalctl --user -u codex-ai` before intervening. Never remove a live socket.

`codex-ai-remote-control.timer` re-enables remote control through the running
server's private socket every minute. In Codex 0.163.0 the startup
`--remote-control` flag is ephemeral, and authentication-session invalidation
can disable remote control while the server remains alive (see the upstream
[session transition](https://github.com/openai/codex/blob/rust-v0.163.0/codex-rs/app-server-transport/src/transport/remote_control/controller.rs)). The check uses the
same ephemeral enable RPC as the native command, without restarting active
turns, starting a detached daemon, or changing account preferences. Failures
(including a signed-out account) appear in `journalctl --user -u
codex-ai-remote-control`; the next timer tick retries. This service intentionally
keeps remote control enabled; stop its timer before temporarily disabling it.

The `codex-ai-update.timer` checks hourly (with a short randomized delay), updates
both the CLI and daemon packages through the standalone installer, and requests
a reload when the selected server differs from the running executable. Installer
errors leave the server running. Explicit package pins are respected through the
installer's `auto-update-version` selection guard.

Reload sends **SIGHUP** to the app server. Codex stops admitting new turns and
waits for active turns to finish before exiting; systemd then starts the selected
package. Repeated SIGHUP requests do not force termination. Unlike the native
updater's bounded shutdown grace, this service uses `TimeoutStopSec=infinity`.
A stuck turn can therefore defer an update indefinitely. Clients reconnect after
the drain; this is not a connection-preserving hot swap. Explicit force-kills,
container termination, and host shutdown can still interrupt work.

Codex startup waits while less than 2 GiB is available on the filesystem
backing `~/.codex`. The check retries every 30 seconds and reports prolonged
pressure at most every five minutes, instead of repeatedly starting SQLite on a
full disk. Startup continues automatically when space returns. A running server
is not stopped by the check. Updates are deferred below 10 GiB and retried by
the hourly update timer.

`codex-ai-storage.timer` checks for 40 GiB of headroom every minute. A low-space
check fails visibly in `systemctl --user --failed` and the journal; a later
successful check clears that failure. Run `sys codex-storage-status` for a manual
check. These guards do not delete data, reserve space, send external alerts, or
limit bulk writes. Backups, build output, and Codex still share capacity: use a
separate filesystem or a reviewed quota layout to contain an unbounded writer.
See [disk space](storage.md) for inspection and recovery.

Routine NixOS switches do not restart this unit. New supervisor settings apply
at its next start. Run inside the container, without administrator access:

```sh
systemctl --user status codex-ai
journalctl --user -u codex-ai -n 100 --no-pager
systemctl --user list-timers codex-ai-update
sys update-codex    # Install packages, then request a drain if needed.
sys restart-codex   # Request a graceful drain and restart, without installing.
codex app-server daemon version
codex login --device-auth
codex remote-control pair
```

The `sys` commands return after requesting a drain, which may still be running.
Use systemd and these helpers for lifecycle changes, not native `daemon
bootstrap/restart/update`: the server is systemd-managed rather than pid-managed.
Native socket discovery, `daemon start/version`, proxying, and phone pairing
still use the common socket. Authentication and real phone pairing require the
user's account and are verified separately.

Install Hermes into the container's own home using its upstream installer:

```sh
sys install-hermes --skip-browser --skip-computer-use
hermes setup
hermes gateway setup
hermes gateway install
hermes gateway start
hermes gateway status
```

The helper downloads the [official Hermes installer](https://hermes-agent.nousresearch.com/docs/getting-started/installation)
as the unprivileged user.
The suggested flags skip browser/desktop components for an initial headless
setup. Model and messaging credentials are configured interactively. Add other
harnesses with their own user units under `~/.config/systemd/user`.

## Recovery archive

The host account's home archive is `~/migration-from-host-20261001/home`,
including independent Codex databases, sessions, credentials, and T3 state.
The original `/home/cody-ai` on the host is also retained. Keep archived databases
separate from the container's live databases when restoring individual files.

Host projects are available under `~/zpl`; container projects are under `~/p`
(`~/workspaces` points there).

## Boundaries

`/mnt/sata/work` gives `cody-ai` writable, persistent space on the host's
[encrypted SATA SSD](storage.md#ai-container-storage). It shares disk capacity
with the Actions VMs. The container requires the SATA mount at startup. The
configured bind mount takes effect when the container starts.

The container's `/tmp` is a writable bind mount of `/var/lib/warbler-ai/tmp`
on the host's encrypted SSD. Its host parent is root-only; it is separate from
both the host `/tmp` and the legacy host AI account. It shares the SSD's free
space rather than having a small RAM limit. Files survive container restarts;
the guest's standard tmpfiles policy removes aged entries after 10 days.

Scratch storage inherits `noatime`. On Btrfs, the directory has `chattr +C`,
so new files avoid data copy-on-write, data checksums, and compression. This
favors disposable build scratch over crash durability and integrity; metadata
protection and explicit application sync calls still work normally. No global
filesystem durability settings are changed. Executables are allowed for builds.
Changing this bind mount requires a container restart, ending its running
sessions; save needed files from an existing tmpfs before that restart.

This is a shared-kernel system container, not a VM. It has no host-home,
`/persist`, secrets, or host systemd/D-Bus bind mounts. Standard NixOS containers
share the read-only Nix store and the host Nix daemon; UID 1001 has the same
ordinary untrusted Nix access as the existing host AI account. Builds therefore
run under the host's Nix build policy. Container root is administratively
trusted; do not grant it to agents. All applications under the container AI
UID can access each other's credentials. Outbound networking is unrestricted.

## Build and activation

```sh
nix build .#checks.x86_64-linux.warbler-ai-container --no-link -L
nix build .#nixosConfigurations.warbler.config.system.build.toplevel --no-link
nix run .#warbler-nixos-rebuild-remote -- switch
```

The first two commands build and test without changing running services. The
last activates the entire checked-out host configuration: review other pending
host changes before using it. Warbler disables the old host service while retaining the account and home for
recovery.

Host switches reload the running container and activate its guest configuration
in place. Guest services may still restart when their configuration changes,
but the container itself and unaffected sessions keep running. Changes to the
container boundary, such as macvlans, veths, bind mounts, or nspawn settings,
require an explicit restart after the host switch:

```sh
ssh cody@warbler 'sudo systemctl restart container@warbler-ai'
```

The offline two-machine VM test verifies a separate DHCP lease, SSH, unrestricted
private-interface service access with LAN filtering, filesystem
separation, `/bin/bash`, lingering user systemd, real Codex command execution
with user-service access, legacy Nix shells, cached flake environments, Atuin
history, and state surviving container restart. It uses the
pinned Codex package as an installer fixture. It does not authenticate to
providers, install Hermes from the internet, prove LAN DHCP on physical hardware,
or establish desktop/phone pairing.

### Cargo caching

Plain `cargo` uses mbx through the upstream standalone shim at
`~/.local/share/mbx/bin/cargo`. NixOS installs the shim and its `mbx-target`
without a mutable setup step. SSH, Codex, user services, and direnv place it
before Rustup on PATH. Rustup still selects the underlying toolchain.
`mbx doctor` should report a passing setup check; `MBX_DISABLE=1 cargo ...`
bypasses caching. Existing agent processes pick up the new service PATH when
they next start.

Home Manager and both AI accounts share [the same configuration](../../config/mbx.toml),
shim source, and direnv handling. Automatic collection targets a 10 GiB action
store and 20 GiB combined store and managed targets. These are collection targets,
not hard quotas. See [disk space](storage.md) for inspection and recovery.
