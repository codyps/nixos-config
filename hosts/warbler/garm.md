# GitHub Actions runners

Warbler runs GARM 0.2.1 with the Incus provider 0.1.5. The controller is built
from pinned upstream source with the local `nixpkgs/garm-auth.patch`: App
installation tokens and a request limiter are shared between repositories, and
each scale-set worker reuses its Actions client across polling and runner work.
Repository reconciliation also retains its client between five-minute checks.
All clients for a repository and credential share registration and Actions tokens;
credential rotation selects a new cache. Request queues preserve waiter order.
App REST traffic is limited to five secondary-limit points per second, registration
exchanges are spaced by at least 750 ms (up to 400 secondary-limit points/minute,
700 combined with App traffic), and rate-limit responses defer requests
according to `Retry-After` or the primary rate-limit reset. The patch also removes
an upstream debug dump of authenticated requests. Each runner is a
disposable KVM VM. GitHub scale sets allow zero idle VMs without a public webhook.
The Incus `garm` project is configured for three runner VMs in total, with each
repository scale set allowed to use all three slots. Each VM has 4 vCPUs,
8 GiB RAM and a 40 GiB disk. Excess work queues; these are capacity limits,
not reservations.

Incus uses a directory pool on the existing Btrfs filesystem under `/var/lib/incus`; it does not
repartition disks. `/var/lib` already persists on Warbler's encrypted `/persist`.
The host's existing AI container is independent of this project.

## Scale-set recovery

The local `nixpkgs/garm-scaling.patch` protects scale-to-zero workers when
SQLite is busy. A failed Incus allocation can leave a runner with no VM.
If the provider finishes cleanup and SQLite rejects the final write,
the manager retries that write on the next five-second tick. A record
in teardown stops counting toward capacity after a minute. This grace
period lets normal deletions release their Incus quota first. The project
limit remains three VMs.

The listener saves assigned demand before advancing the GitHub cursor.
The worker reloads the scale set and its instances from SQLite on changes
and at least once per minute while scaling is enabled and tools are ready.
This repairs missed and out-of-order notifications without polling GitHub
for every repository. The controller shares one database-wide job cleanup
per five-second interval. Pool managers skip unchanged status writes after
a successful save.

For a job stuck in the queued state, compare the scale set, controller and
provider views. Find the repository's numeric ID in the first command.

```sh
sudo sys garm scaleset list
sudo sys garm scaleset show ID
sudo sys garm runner list
sudo incus list --project garm
sudo journalctl -u garm --since '30 minutes ago' -g 'new job assigned|scale set demand changed|database is locked|saving deletion result|job started'
```

Look for assigned demand with no matching VM, an old deleting row, or a
full Incus project. Check for GitHub authorization or rate errors if the
listener never records the assignment. During a rollout, let active VMs
finish before restarting the controller. Verify that a single queued job
can start from zero and that its runner disappears after completion.
There is no need to edit SQLite, remove a live runner, or keep a spare VM.

## Administration

After activating the configuration:

```sh
sudo sys garm bootstrap
sudo sys garm provider list
sudo sys garm controller show
```

`bootstrap` creates a local administrator with a generated password, saved in
`/var/lib/garm/admin-password` with mode 0600. `sudo sys garm` authenticates locally
and delegates to the upstream CLI without putting the password in process arguments.
It maintains the `warbler` CLI profile, preserving other named profiles.
The upstream `garm-cli` is also installed for interactive use.

The admin API/UI listens only on `127.0.0.1:9997`. To access it from a workstation:

```sh
ssh -L 9997:127.0.0.1:9997 cody@warbler
```

Open `http://127.0.0.1:9997`, username `admin`. Retrieve the password privately on
the host; do not paste it into chat or commit it. Local keys in `keys.json` encrypt
GitHub credentials in the database. Back up that file together with the SQLite
database using a consistent SQLite backup, and protect the backup as secret data.
Never delete/regenerate the database key while retaining the database.

## GitHub App and repositories

The private App `codyps-warbler-garm` is installed on all `codyps` repositories.
`garm-repo-sync.timer` runs `sudo sys garm sync-repos` every 15 minutes: it lists
the installation's unarchived repositories and registers any missing GARM
repository and `warbler-linux` scale set (min 0/max 3, settings in `garm.nix`).
It never deletes; repositories no longer granted to the App are logged as
warnings for manual removal. Run it on demand with `sudo sys garm sync-repos` and
inspect it with `journalctl -u garm-repo-sync`. Existing scale sets are not
modified, so changing `syncScaleSet` affects only newly created ones.
Authentication, throttling, and server errors stop a sync rather than repeating
the same failure for every remaining repository. Completed registrations are
reused by the next run. A large installation takes several minutes to initialize
all listeners after a controller restart; this pacing prevents a GitHub API burst.

The original manual registrations:

- App ID: `5099875`; installation ID: `165554289`.
- GARM credential: `codyps-app`; scale set: `warbler-linux` (ID `1`).
- GARM repository ID: `e73b49df-0546-4662-965e-e75ade5ca8a1`.
- `zpl-comparison` repository ID: `a6b37378-d884-40d1-99d9-eeb2871f6076`;
  its separate `warbler-linux` scale set has GARM ID `2`. Both scale sets use
  min 0/max 3, so either repository can use the full capacity when the other is idle.
  Both repositories share the Incus project's three-VM total limit. Concurrent
  demand can hit this quota; capacity is not reserved for either repository.
- The App key is SOPS-encrypted in `garm-app-key.enc.json` and decrypted to
  root-only `/run/secrets/garm-app-key`. GARM also encrypts its imported copy in
  its database. Key rotation requires updating both copies.

App configuration:

- Homepage: `https://github.com/cloudbase/garm`.
- Disable the webhook; do not configure OAuth callbacks.
- Repository permissions: Administration read/write, Metadata read-only.
- Install on all repositories (shared with the macOS `actions-vm-scaler`).
- Generate an App private key. Keep the PEM outside the checkout and Nix store.
  If persisted in this repository, encrypt it with SOPS for Warbler first.

For recovery on a new controller, import the key from its root-only runtime file
(these records already exist on Warbler):

```sh
sudo sys garm github credentials add --name codyps-app --endpoint github.com \
  --description "Warbler runners for codyps/zpl" \
  --auth-type app --app-id 5099875 --app-installation-id 165554289 \
  --private-key-path /run/secrets/garm-app-key
sudo sys garm repo add --owner codyps --name zpl --credentials codyps-app \
  --random-webhook-secret
sudo sys garm repo add --owner codyps --name zpl-comparison --credentials codyps-app \
  --random-webhook-secret
sudo sys garm repo list
```

Create a scale set for each repository ID returned above:

```sh
sudo sys garm scaleset add --repo REPOSITORY_ID --provider-name incus \
  --image images:ubuntu/24.04/cloud --flavor runner --name warbler-linux \
  --min-idle-runners 0 --max-runners 3 --enabled
sudo sys garm scaleset list
```

Scale set limits are stored in GARM's database. To update the existing scale sets:

```sh
sudo sys garm scaleset update 1 --min-idle-runners 0 --max-runners 3
sudo sys garm scaleset update 2 --min-idle-runners 0 --max-runners 3
```

Select this scale set with `runs-on: warbler-linux` in a workflow. Personal-account
repositories need separate GARM repository registrations and scale sets (GitHub
App installations do not create an account-wide runner group); `sync-repos`
creates them automatically.

The base cloud image is not a GitHub-hosted runner image: toolchains and Docker
must be explicitly installed or baked into a custom Incus image when needed.
Pin a tested image fingerprint before relying on reproducible image contents.

## Isolation and checks

`garm0` is a private NAT bridge. Guests can reach public IPv4 destinations, DNS,
DHCP, the authenticated GARM metadata/callback/agent endpoints, and the build
cache HTTPS endpoint described below. nftables drops
guest traffic to private, link-local and tailnet ranges and all other host ports.
Incus NIC filtering and port isolation block spoofing and direct guest-to-guest
traffic. Guests have no host filesystem or daemon socket mounts. The controller
is trusted: its Incus admin socket access is equivalent to host administration.

The guest proxy on `10.77.0.1:9998` exposes only runner endpoints; `/api/v1/first-run`,
the admin API and UI return 404 there. Public GitHub jobs and private deployment
secrets should not share a trust policy merely because guests are disposable.

After a job completes, `sudo incus list --project garm` should return to empty.
Inspect controller and proxy logs with `journalctl -u garm -u nginx`.

Upstream references:

- https://github.com/cloudbase/garm/blob/v0.2.1/doc/scale-sets.md
- https://github.com/cloudbase/garm/blob/v0.2.1/doc/credentials.md
- https://github.com/cloudbase/garm-provider-incus/tree/v0.1.5

## Persistent build caches

`garm-cache.nix` provides an 80 GiB Bazel action cache for zpl-comparison and a
separate 20 GiB sccache backend for zpl. Both use bazel-remote's disk storage and
LRU eviction. `/var/lib/garm-bazel-cache` and `/var/lib/garm-rust-cache` persist
across VM deletion and reboot (DynamicUser resolves these through
`/var/lib/private`). There is no cloud backend or guest filesystem mount.

Use `sudo sys garm-cache-status` for size/file counts and
`sudo sys garm-cache-check` for live TLS, round-trip and authorization tests.
Logs are in `journalctl -u garm-bazel-cache -u garm-rust-cache -u nginx`.

Nginx exposes cache objects on `https://10.77.0.1:9443`, which is permitted only
through the runner bridge firewall. Other host ports remain blocked. Backend
listeners and status endpoints remain on loopback. Each repository has separate
storage and credentials: URL prefixes alone do not isolate Bazel CAS data.

The Rust backend accepts opaque sccache values through its HTTP action-cache
API, with protobuf validation disabled only for that separate backend. Nginx
maps sccache's sharded keys to flat action-cache keys. Static WebDAV collection
metadata lets OpenDAL discover virtual parent directories without creating host
filesystem directories; only those empty metadata responses are unauthenticated.
Actual object reads and writes always require credentials.

`garm-cache-auth.service` generates random read/write credentials and a private
TLS CA under `/var/lib/garm-cache-auth`. ZPL credentials live in its `zpl/`
subdirectory; comparison credentials live at the top level. Raw credentials and
private keys never enter Git or the Nix store. Each repository has its own
`WARBLER_CACHE_READ` secret containing `reader:PASSWORD`. Its
`WARBLER_CACHE_WRITE` secret contains `writer:PASSWORD` exclusively in GitHub
environment `warbler-cache-main`, whose selected deployment branch policy allows
only the branch `main`, not tags or PR merge refs. Do not move write secrets to
repository scope or loosen that policy. Other builds use `warbler-cache-read`;
forks without secrets run uncached. Nginx rejects reader writes regardless of
client flags.

Both repositories pin the public CA at `.github/warbler-cache.crt`. Bazel uses a
scoped credential helper; sccache receives credentials through masked environment
variables. Passwords are absent from command arguments and bazelrc logs. ZPL's
Clippy/test jobs disable incremental compilation as required by sccache and
publish cache statistics; linking and unsupported calls still run normally.

The CA expires after ten years. A daily `garm-cache-renew` timer renews the
server leaf for 90 days when fewer than 30 days remain, then reloads nginx.
Inspect dates with `openssl x509 -in FILE -noout -enddate` (`server.crt` is the
CA; `tls.crt` is the leaf). CA rotation requires updating both repositories'
public CA file. Cache preflight failures retry three times and fall back to
uncached builds rather than blocking compilation; authorization boundary failures
(reader unexpectedly able to write) remain fatal.
Credential rotation requires synchronizing the corresponding GitHub secret.
Back up the auth directory as secrets, or regenerate and resynchronize; cached
build outputs are disposable and need not be backed up.

Bazelisk and repository-download archives still use GitHub caching. Cargo/npm
downloads and a prebuilt tool image are separate from these compiler/action
caches; this does not make every Actions cache host-local.
