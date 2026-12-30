# Why Slipway works this way

Each rule below names the failure it prevents and a public source for the fact behind it. Numbers in brackets point to the source list at the end.

## One server, one private network, one command

All public traffic enters through Cloudflare on ports 80 and 443. The Hetzner firewall opens those two ports to Cloudflare's published ranges only [1]. Hetzner firewalls are stateful and drop inbound traffic that matches no rule [2].

The provider firewall is the boundary, not UFW. Docker writes its own iptables rules for published ports, and that traffic never reaches UFW's chains [3].

SSH travels over Tailscale only. Port 22 never opens to the internet, not even on day one. The server joins the tailnet on first boot with a single-use key that expires after one hour. The provider default is 90 days [4]. A device that joins with a tag has key expiry turned off, so the server stays on the tailnet [5].

The server runs Tailscale SSH. Tailscale authenticates the client by its tailnet identity, and the SSH client uses the `none` method [54]. So no SSH private key exists for CI to hold or to leak. A login needs both a network grant to port 22 and an `ssh` rule in the policy [54]. A rule from a tagged device can use `accept` only [55].

Kamal works with it. Kamal sets no list of auth methods [58], and net-ssh tries `none` first by default [59]. Kamal 2.13.0 logged in to a local OpenSSH server that accepts `none` only, with no key, no agent and an empty home folder. The drill uses the OpenSSH client, which also tries `none`.

## The edge filters requests before the origin

Every public request goes through Cloudflare first. The `cloudflare-dns` module adds three controls to the zone.

1. WAF managed rules. By default, the zone runs the Cloudflare Free Managed Ruleset, which is available on all Cloudflare plans [34]. Set `waf_managed_ruleset = "full"` to run the Cloudflare Managed Ruleset. That ruleset needs the Pro plan or higher, and it has broader coverage [34]. Cloudflare says that a zone with the Cloudflare Managed Ruleset does not need the free one [34]. So Slipway runs one of the two.
2. One rate-limit rule. It counts requests per visitor IP in each Cloudflare data center and blocks an IP that goes above the threshold. You set the path prefixes, the threshold, the period and the block time in `rate_limit`. The Free plan allows one rule, path fields only, a 10-second period and a 10-second block [35]. Pro allows periods up to 1 minute and blocks up to 1 hour [35]. The rule uses `starts_with()`, because the regex operator `matches` needs the Business plan or higher [36]. Set the threshold above the per-IP limit of the app. Then the app answers first, with 429 and `Retry-After`, and the edge stops only floods.
3. Zone-level Authenticated Origin Pulls (AOP). Cloudflare presents a client certificate that you upload when it connects to the origin [37]. Every plan has it [37]. It stays off until you set `origin_pull_certificate`. The next section tells why.

The API token of the traffic account needs Zone WAF Write for the rulesets [38] and SSL and Certificates Write for AOP [37].

A zone can deploy each managed ruleset once [34]. If the zone already has a ruleset for the managed WAF phase, for example one made in the dashboard, the first apply can fail. Then import that ruleset first: `tofu import 'module.dns.cloudflare_ruleset.waf_managed' 'zones/<zone_id>/<ruleset_id>'`.

### The origin cannot check the pull certificate

AOP protects the origin only when the origin refuses a connection that has no valid client certificate. Cloudflare states that AOP in Cloudflare alone does not enforce this check [37]. kamal-proxy ends TLS on the server, and it has no setting to request or verify a client certificate [39]. Thus Slipway keeps AOP off by default. A setting that looks like protection and does nothing is worse than no setting.

Today the origin lock is the Hetzner firewall. It opens ports 80 and 443 to the Cloudflare ranges only. Those ranges carry the traffic of every Cloudflare customer. A person can point a different Cloudflare zone at the server address and send requests through Cloudflare. Those requests skip the WAF and rate-limit rules of this zone. kamal-proxy routes by host name, so such a request also needs the host name of an app. We did not verify if a different zone can send that host name.

The global AOP certificate does not close this gap. Every Cloudflare account presents the same certificate, so it proves only that a request came through Cloudflare [37].

Two changes can close the gap. Each one is a separate change to the server module.

1. Cloudflare Tunnel. `cloudflared` on the server opens outbound connections only, so the firewall can close ports 80 and 443 [40]. This has fewer parts, and it removes the need for the Cloudflare IP list.
2. A TLS proxy in front of kamal-proxy that verifies client certificates, for example nginx with `ssl_verify_client on` [41]. Then set `origin_pull_certificate`. Kamal does not manage this proxy.

For either AOP path, use a CA that issues only your AOP certificate. Chain validation alone accepts any certificate from the same CA [37].

## A server is born from code

cloud-init builds the box on first boot.

- The SSH drop-in is named `00-slipway.conf`. sshd keeps the first value it reads for each keyword [6]. So a drop-in that sorts later, from the image or a package, cannot turn password login back on. cloud-init also sets `ssh_pwauth: false`, which turns off SSH password authentication [7].
- The `deploy` user has no sudo. The `docker` group grants root-level privileges [60], and Kamal needs nothing else. A person who needs root logs in as `root` over Tailscale SSH in `check` mode. That mode asks the person to sign in again every 12 hours [54]. CI never gets that rule.
- Ubuntu installs security updates by default, but `Automatic-Reboot` defaults to false [8]. Kernel fixes load only after a reboot, so Slipway reboots at 04:30 when an update needs it. The backups start between 03:00 and 03:30, so a dump has an hour to finish.
- Docker and Tailscale come from their signed apt repositories. Ubuntu's automatic updates cover neither. Tailscale updates itself, because cloud-init runs `tailscale set --auto-update` [80]. Docker stays out on purpose, because a Docker upgrade restarts every container.
- Docker writes logs with the `json-file` driver. The shared collector reads `*-json.log` files, and only that driver writes them. The driver has no size limit by default [78], so Slipway keeps 3 files of 10 MB per container.
- The image is Ubuntu 24.04 and nothing else, because cloud-init names the apt repositories of that release.

cloud-init runs once. The provider replaces a server when its `user_data` or its `ssh_keys` change [75]. That would delete every database on the disk. So OpenTofu ignores both on an existing server. A change to cloud-init or a new operator key reaches new servers only. On an existing server, a person makes the change by hand.

The auth key sits in `user_data`, in server metadata and in OpenTofu state. That is why it is single-use and short-lived, and why OpenTofu state encryption is on [9].

## Every release is one image with one name

The deploy workflow builds the image once and tags it with the full commit SHA. It runs that exact image against an empty Postgres, with only `DATABASE_URL` and `PORT` set. The image must answer 200 on `/up` and report the SHA on `/version.json`. Then the workflow pushes the image. Release engineering at Google argues for the same property: each release is a known, reproducible artifact [10].

With `attest: true`, a later run of the same commit reuses the image. The workflow asks the registry API for the tag. A 200 means that the image exists. A 404 starts a build. Any other answer stops the run, because a wrong guess could put a new digest under a live tag. The provenance of an existing image must verify before the image runs, or the run stops. Then the run reads the labels of that exact digest. The label `org.opencontainers.image.revision` must be the commit, and `service` must be the app. Another commit or another app means that someone moved the tag, so the run stops and neither runs nor replaces the image. Kamal refuses an image without a `service` label, so the run builds such an image again. With `attest: false`, nothing proves who pushed an image, so every run builds the commit again and the tag gets a new digest.

Every third-party action is pinned to a full commit SHA. In March 2025, attackers moved the tags of `tj-actions/changed-files`, and repos that used tags leaked CI secrets (CVE-2025-30066) [11]. GitHub recommends full-length SHA pins [12]. Dependabot moves the pins forward on purpose, after a cooldown.

## Every image has a signed provenance and an SBOM

After the push, the deploy workflow reads the digest of the local image. The registry must name the same digest for the tag. Syft writes an SPDX SBOM of that digest. Then `actions/attest` signs two attestations for the digest: SLSA build provenance and the SBOM [42]. Before `kamal deploy`, `gh attestation verify` checks the provenance and the SBOM of the same digest. A failed check stops the deploy. A run that stopped between the two attestations left an image without an SBOM. The next run of that commit then writes and attests one for the same digest. It does not build again, because the tag may be live.

Slipway uses GitHub artifact attestations, not cosign keyless. Both sign with a short-lived Sigstore certificate from the OIDC token of the job. GitHub attestations need fewer parts.

- One pinned action makes both attestations. No signing tool is installed.
- `gh` is already on the runner, and it does the verification.
- GitHub stores the attestations, so nothing extra goes to the registry.
- In a private repo, GitHub signs with its own Sigstore instance, which has no public transparency log [43]. Cosign keyless sends each signing event to the public Rekor log [44]. That would publish the names of private repos.

GitHub Free, Pro and Team support attestations in public repos only. A private repo needs GitHub Enterprise Cloud [45]. A private service repo on a different plan must set `attest: false`. Then the deploy shows a warning, runs without provenance and never reuses an image.

A reusable workflow signs as itself, not as the caller. `gh` then requires a check of the signer workflow [46]. The verify step reads the Slipway repo, workflow file and commit from `job.workflow_repository`, `job.workflow_file_path` and `job.workflow_sha` [47]. It passes them as `--signer-workflow` and `--signer-digest`. The check of a reused image leaves out `--signer-digest`, because an older Slipway commit can have signed it. It also refuses attestations from self-hosted runners. GitHub rates attestations alone at SLSA Build Level 2. A reusable workflow gives the build isolation that Level 3 asks for [43].

Kamal pulls by tag, not by digest. Just before `kamal deploy`, the workflow reads the tag again. It stops if the tag names a different digest. Deploys and rollbacks of one app share one concurrency group in every environment, so two Slipway runs never push the same tag at once. A push from another workflow, after that check and before the pull on the server, can still change the image. Only a token with `packages: write` on the app repo can do that push.

Syft is pinned by version and SHA-256, the same as the CI linters. It is the tool that `anchore/sbom-action` downloads, without the artifact and release uploads of that action. A new Syft release moves in only after the 7-day cooldown that Dependabot uses for every other pin.

These limits apply.

- A deploy that waits for CI runs on `workflow_run`. For that event, GitHub sets the commit of the run to the last commit on the default branch [48]. The provenance names that commit. The image is built from the commit that CI tested, which the image label `org.opencontainers.image.revision` records. The two commits differ only when a newer commit arrived before the deploy started. Thus the verify step does not check the source commit. A reuse checks the label instead. The attestation proves that this workflow built the digest. The build sets the label from the commit that it checked out, `--label` wins over the Dockerfile, and the run stops before the push when the built image says otherwise.
- The rollback workflow does not verify. It starts an image that is already on the server.
- `backup-image.yml` attests the backup image in the same way. `scripts/pin-slipway.sh` verifies its provenance, signer workflow and source commit when `gh` is installed.

To check an app image by hand, run `gh attestation verify oci://ghcr.io/<owner>/<app>@<digest> --repo <owner>/<app repo> --signer-repo <owner>/slipway`. Add `--predicate-type https://spdx.dev/Document/v2.3` to check the SBOM.

## CI holds no long-lived secrets

GitHub stores only identifiers. The job trades its GitHub OIDC token [13] for an ephemeral Tailscale node [14] and for the app's secrets in Infisical [15]. Kamal has no Infisical adapter in `kamal secrets` [16], so the Infisical action exports the secrets as job env vars and `.kamal/secrets` reads them by name.

Each workflow reads the Infisical URL from its input `infisical_url`, then from the caller's variable `INFISICAL_API_URL`, then uses Infisical Cloud. It passes the URL to the action's `domain` input [15]. A job joins the tailnet before it reads secrets, so a self-hosted Infisical can listen on the tailnet only.

### Trust rules use immutable IDs

Since 15 July 2026, a new repo gets an OIDC subject with the owner ID and the repo ID, for example `repo:octocat@123456/my-repo@456789:ref:refs/heads/main` [49]. Renames and transfers after that date also use the new form [49]. A rule that names only `OWNER/REPO` fails for those repos. Infisical rejects it with a 403 [51].

Every Slipway rule uses the immutable form. A name can move to a new owner after a delete or a rename. An ID cannot. The tailnet module accepts only `OWNER@ID/REPO@ID`, with no wildcard, and builds the subject from it. Its tests reject a wildcard owner, a wildcard repo, a name without its ID and a smuggled `:pull_request` suffix.

GitHub documents the immutable form for branch subjects only [50]. Slipway assumes the same prefix for `pull_request` and `environment` subjects. That is in the list of items not yet verified.

Each identity also pins the claim `job_workflow_ref`, which names the reusable workflow of the job [50]. Infisical matches claims with glob patterns [51]. So a workflow that the service repo writes itself cannot use the app's identities. Only a Slipway reusable workflow can.

- Infisical, deploy identity: `deploy.yml` and `rollback.yml` only. Infisical reads a claim value as a list with commas, and one match is enough [83]. The drill workflow cannot log in as this identity.
- Infisical, drill identity: `restore-drill.yml` only.
- Infisical and Tailscale, infra identities: `infra.yml` only. A person makes the two Tailscale ones, and the admin console takes the claim under custom claims [14].
- Tailscale, app identity: any Slipway workflow, because the deploy, the rollback and the drill all join the tailnet with it. The tailnet module sets it with `custom_claim_rules` [57].

The slug of an Infisical project does not have to equal the app name. The workflows pass `INFISICAL_PROJECT` and `INFISICAL_DRILL_PROJECT` to the Infisical action as they are. A new project without a chosen slug gets its name plus 4 random characters [84]. A slug that you choose needs at least 5 characters when you create the project [84]. So copy the slug from the project settings, and never assume that it is the app name.

### One repo per app

Each app lives in its own GitHub repo, and the private infra repo holds the platform. Every trust rule names one repo by its immutable IDs. In a monorepo, every app's identities would trust the same repo subject. A change to any workflow in that repo could then use the credentials of every app. That would put every app behind the same trust. So Slipway supports one repo per app only.

### Each app has its own credentials

One shared identity would let any service repo read every other app's secrets and the platform's admin tokens. Slipway gives each trust boundary its own credentials.

- Infisical. Each app has a deploy identity and a drill identity, and each has the role Viewer on its own project only. The infra repo has a plan identity and an apply identity, each on its own project. A project per boundary works on every plan. Folder-level access can do the same inside one project, but it needs the Pro plan, and a folder grant does not reach its subfolders [52]. Infisical Free allows 5 identities, and human users count [53]. Slipway needs 2 per app and 2 for the infra repo, so Free holds you plus one app. A self-hosted Infisical has no identity limit. See [self-hosted-infisical.md](self-hosted-infisical.md).
- Tailscale. Each app has its own federated identity, trusted for its own repo on `main` [57]. It can mint keys for `tag:ci-<app>` only. The policy lets that tag reach port 22 and log in as `deploy` on the app's own servers only. Each server has its own tag for this. The provider checks the policy `tests` and `sshTests` at plan time.
- Tag ownership. An auth key can carry the tags of its credential, or tags that those tags own [56]. The infra identity carries `tag:slipway-infra`, which owns the server and CI tags. No device carries `tag:slipway-infra`, and no device tag owns another tag. So a server or a CI node can never claim another server's tag.
- R2. Each app has its own bucket. Its token has Object Read & Write on that bucket only [61]. Object tokens cannot edit bucket configuration [61], so they cannot remove the bucket lock. Only the infra apply token has Workers R2 Storage Write, which can [61]. No service repo can read it.
- age. Each app has its own key pair. The drill identity of one app cannot decrypt the dumps of another.
- Postgres. Each app has its own database and 3 roles on the shared server. No role of one app can log in to the database of another. See [One Postgres per server](#one-postgres-per-server).

The `deploy` user is in the `docker` group, which grants root-level privileges [60]. Kamal needs that group. So per-app Unix users on one server would not separate apps. The boundary is the server: an app's CI reaches only its own servers. Apps that must not reach each other need separate servers.

A workflow on `main` that can use the app's identity can still mint a reusable or long-lived key for `tag:ci-<app>`. Tailscale has no setting that forces CI keys to be ephemeral. The key reaches only what that tag reaches.

### Secrets reach only the step that needs them

Kamal and its gems come from `kamal/Gemfile.lock`, which records a SHA-256 checksum for each gem [64]. The workflow installs them with the `frozen` setting, so Bundler installs the lockfile exactly or fails [64]. Bundler 4 rejects the old `--frozen` flag and points to this setting. The install runs before the app secrets arrive. It is not the first step with a credential. The deploy has logged in to GHCR with the job's `GITHUB_TOKEN` by then, and the rollback has joined the tailnet.

The Infisical action can export to the job env only. Its file mode writes `KEY='value'` lines without escaping and does not mask the values in the log. So the workflow records the job env names before the secrets arrive. Right after Kamal, a step blanks every name that the action added. No later step or post step sees them. A secret with the name of a variable that the job had before is not blanked, so do not give a secret such a name. The infra workflow does the same after the plan, the drift check or the apply.

A reusable workflow can check out its own source with `job.workflow_repository` and `job.workflow_sha` [47]. Slipway checks out only `kamal/` and `scripts/` of the exact commit that runs. It does so after the build, so the app's build context never holds them.

### Plans of pull requests are read-only

A pull request job gets a subject that ends in `:pull_request` [50]. `tofu plan` runs the code of the pull request, and that code can run programs, for example through a `data "external"` block. So a plan must never hold a credential that can write.

- Plan and drift use the plan identities. They hold read-only provider tokens and an Object Read only token for the state bucket. They run with `-lock=false`, because they cannot write the lock file.
- The plan identities trust any ref of the infra repo, after the repo ID. They can read state, and the state passphrase decrypts it. State holds the server auth keys, which are single-use and dead after one hour, and the origin pull key when it is set.
- Apply runs only on `main`, after a push or a manual run. It runs in the GitHub environment `infra-apply`. The environment admits `main` only, and it can require a reviewer. In a private repo, the branch rule needs GitHub Pro, Team or Enterprise, and a required reviewer needs Enterprise [63]. Its job has the subject `...:environment:infra-apply` [50], which is the only subject that the apply identities trust.

## A destructive plan needs a named run

A server holds the databases of every app on it. One wrong line in `servers`, or a stale branch, could delete that disk in a normal apply. Three things stand in the way.

### The plan guard

`scripts/plan-guard.sh` runs between the plan and the apply, and the apply uses the same plan file. The guard reads the plan as JSON and knows a short list of allowed actions. It refuses every other one, an action that it does not know too.

| Resource | Allowed in every apply | Allowed in a named run only | Never allowed |
|---|---|---|---|
| server | create with a new tailnet key, update | unlock, resize or turn backups off, replace, delete | forget, unlock and resize in one step, replace or delete while locked, change `public_net`, `iso` or `rescue`, get another name than its address |
| backup bucket, its lock, its lifecycle rule | create, update, forget | | delete, replace, weaken the lock, change the lifecycle rules under a new resource name, two resources for the lock or the lifecycle rules of one bucket |
| volume | create, update | | delete, replace, forget |
| everything else | create, update, delete, replace | | forget |

A named run is a manual run on the default branch with one of `unlock_server`, `resize_server`, `replace_server` or `destroy_server`. A run names one server for one step. So a typo or a stale branch cannot turn an unlock into a delete. Every new server needs a new tailnet key in the same plan, because it cannot join with a used one.

The guard proves that the named server is the one that changes:

- The plan must hold exactly one change of the named kind for that name. A typo fails, and the message lists the servers in the plan.
- The old server must have the same name as its address. A `moved` block can put another server at an address, so a move and a protected step never go together. An import and a protected step never go together either.
- A server must have the name in its address, after a create, a replacement and an update. hcloud renames a server in place, and a named run finds a server by its name. The `user_data` of a new server must be unknown until apply, which shows that cloud-init waits for a value that does not exist yet. A module test checks that this value is the tailnet key.
- It refuses every change to a `deposed` server, volume or bucket. That is an object that an interrupted replacement left behind. It has the same address as the live one, so a name cannot tell them apart.
- It refuses a guarded value that is unknown until apply.
- It prints what a named run does, with the Hetzner ID of the server, in the log and in the job summary. A second run of a replacement can delete the server that the first run made. Only the ID shows that, so a person must read it.

Rules of a lock are compared by account, jurisdiction and bucket, not by resource name. The provider sends the create of a lock as the same request as an update [81]. So a lock under a new resource name replaces the rules on the bucket. The guard allows it only when it keeps every old rule at least as strict. Lifecycle rules under a new resource name must stay the same. In place, they may change. Two resources for the same bucket are refused, even with equal rules and when the plan changes neither, because the last write wins.

The guard sees one plan at a time. If one plan forgets a lock and a later plan makes a weaker one, no plan shows both. The module refuses a lock under 35 days, and a reviewer must catch the rest.

The plan JSON holds sensitive values in plain text. It goes to the guard through a pipe, never to a file or the log. The guard prints addresses, actions, attribute names and server IDs only. The workflow takes the guard from the Slipway commit that runs [47], so the guard always matches the workflow. A pull request that moves the pin of the workflow moves the guard too. Review it as such.

### A pull request plan only warns

A pull request cannot name a server, and a manual apply needs the change on `main` first. A strict guard would block that merge for ever. So on a pull request, the guard passes a change that one named run can apply. It shows a warning and writes the input into the job summary. It still fails a change that no single run can apply, and a replacement that the named run would refuse, for example because the new server gets another name.

This has a cost. After the merge, the apply of that push fails on purpose, and `main` is ahead of the live state until the manual run. Every plan covers the whole environment, so every other infra apply fails until then, and the nightly drift check fails too. So change one server at a time. A reviewer must read the warning, because a green check does not mean that the change is harmless.

### Delete protection

Each server has Hetzner's delete and rebuild protection on by default. It also guards against a delete outside OpenTofu, until someone turns it off there. The provider sends a delete as it is [75], and the Hetzner API has the error `protected` for a protected resource [76]. So a delete of a locked server would stop halfway through the apply. The guard refuses to replace or delete a server until the plan shows both protections off.

A resize needs no unlock. The provider cuts the power, changes the type and lets the disk grow [75]. It has no step that powers the server on again, so check that the server runs. The provider also cuts the power to change `public_net`, and it resets the server to change `iso` or `rescue` [75]. No input allows those three. Hetzner cannot shrink a disk again [76].

### Backups are forgotten, never deleted

The bucket, its lock and its lifecycle rule carry `lifecycle { destroy = false }`, new in OpenTofu 1.12. When an app leaves `apps`, OpenTofu forgets all three [77]. The dumps stay in Cloudflare, the lock still holds and the lifecycle rule still expires them. `prevent_destroy` cannot do this. It makes every plan without the app fail.

A `tofu destroy` of the whole environment forgets them too. It then ends with an error, unless you pass `-suppress-forget-errors`.

An app with `ci_enabled: false` stays in `apps`. It loses its Tailscale identity and its access in the tailnet policy. It keeps its DNS record and its managed bucket.

## Concurrency never drops a deploy

By default, a new run in a concurrency group cancels the pending run [62]. Then a deploy could cancel a pending rollback, and a pull request plan could cancel a pending apply. With `queue: max`, up to 100 runs wait in order [62]. Deploys and rollbacks use it, and so do apply and drift. A plan is read-only, so a newer plan of the same pull request cancels an older one. GitHub does not allow `queue: max` with `cancel-in-progress: true` [62].

actionlint 1.7.12 does not know the `queue` key yet. CI ignores that one message.

## Kamal moves traffic only after the new container is ready

kamal-proxy calls `GET /up` on the new container once per second and moves traffic only after a 2xx [82]. If `/up` gives no 2xx before `deploy_timeout`, the deploy fails and traffic stays on the old container [18]. The app must still answer exactly 200. The smoke test before the deploy and the poll of the public URL after it accept only a 200, so an app that answers 204 never gets past the smoke test.

So `/up` is a readiness check. It returns 200 only after the schema is current and the database answers. In production, `.kamal/hooks/pre-deploy` runs the migrations as `<db>_owner` in a container of its own, before the new app container starts [74]. The app container holds only the `<db>_app` URL. That role has no DDL rights, so the app must not migrate at start on the server. The smoke test in CI runs no hook and gives the image one superuser URL to an empty database. An image whose `/up` needs the schema may apply pending migrations at start there. When nothing is pending, its start must run no DDL. `/up` checks no cache and no third-party API. A readiness check that depends on a shared service can pull every instance out of routing at once [19].

Kamal 2.13.0 requires kamal-proxy 0.10.5 and refuses accessory ports without a bind address [20]. Slipway publishes no public accessory port. Only the self-hosted Infisical server binds `127.0.0.1:8080` on loopback. Run `kamal proxy reboot` once per server after the upgrade.

Before `kamal deploy`, `.github/workflows/deploy.yml` inspects `kamal config` and stops if an accessory publishes a port outside loopback (`127.0.0.0/8` or `::1`), uses the network `host`, or has an option that can carry a second Docker flag. It checks the key, `service`, `port`, `network`, `options`, `volumes`, the server side of `files`, `directories`, and the names of labels and of clear variables in either `env` form. Known gaps: the check does not read `image`, `registry`, `cmd`, `host`, `hosts`, `role`, `roles`, `tag`, `tags` or `proxy` of an accessory, the local side, `mode` and `owner` of a file, the values of labels and variables, or the top-level `logging`. A space in `image` or in the name of a `logging` option can still carry a Docker flag. So can `cmd` after an option that lacks its value. It does not check the `options` of a server role. `.github/workflows/rollback.yml` has no such check. Review a change to `config/deploy.yml` as you review code.

Automatic Let's Encrypt in Kamal works for one server only [17]. Slipway serves a Cloudflare Origin CA certificate instead, and the zone runs in Full (strict) mode, which checks it [21].

### Apps on one zone share one TLS key

The platform setup makes one certificate for the zone and copies its key into the Infisical project of every app. This is a limit. A leak from one app exposes the origin TLS of all of them, and a new key means a change in every app.

The other option is one certificate per app host. Cloudflare lets you list the host names of a certificate, and it adds the zone apex and a first-level wildcard by default [88]. Leave only the host of the app in the list. Each app already reads its own `CLOUDFLARE_ORIGIN_CERT` and `CLOUDFLARE_ORIGIN_KEY`, so no file changes. The cost is one more certificate per app to make and to track. Cloudflare sends no notice before an Origin CA certificate expires [88]. This does not separate two apps on one server, because the CI of each app is root there.

## A deploy is done when the public URL shows the new SHA

Kamal's exit code proves that the server took the container. Visitors reach the app through Cloudflare, DNS and TLS, which Kamal never checks. The last step polls the public `/version.json` until it reports the new SHA, for up to five minutes. Both `/version.json` and `/up` must answer 200, because `curl -f` also accepts a redirect.

Before the build, the deploy checks that its commit is on the default branch. A tag or a fork branch with the same name cannot slip in through `workflow_run`. Then it reads the live SHA from the same URL. If production runs a newer commit, the deploy skips. If the live SHA cannot be read, the deploy stops. A guess there could put an older commit over a newer one. Only the first deploy of an app, its first deploy onto a replaced server, or the deploy at the end of a restore goes on without a live SHA. It needs `first_deploy: true`.

## Many apps share one server

Each app has its own Kamal `service` name and its own `proxy.host`. The `app` input of the deploy must equal `service`, because Kamal compares the image label with it. `image` must be `<owner>/<app>` on `ghcr.io`, because Kamal deploys the image that its config names, not the one that the workflow built. The workflow checks both twice. Before the build it reads the YAML without running its ERB, and refuses what ERB, a merge or a second key could change. Right before the deploy it asks `kamal config`, which sees what Kamal will use. That check decides. The pre-deploy hook takes the image of the migration from `kamal config` too. Accessories get the name `<service>-<accessory>` on the `kamal` network [22]. Each app keeps its own backup accessory, `<app>-backup`. The database and the collector are shared, as the next section tells.

## One Postgres per server

Each server runs one Postgres 18, `platform-db`, and one OpenTelemetry collector, `platform-otel`. Every app on that server uses both. Before this change, each app had its own Postgres and its own collector, about 2 GB of memory limits per app.

`platform-otel` also ships `/var/log/auth.log` from the read-only `/hostfs` mount (`file_log/auth`, `start_at: end`) to the logs backend. It sends lines of login, sudo and account programs only. It removes the command, variables and folders of a sudo or pkexec call, a user name that sshd calls invalid and all text after it except the source address and port, and the user name of a failed console login, because a person can type a secret there. Then the lines pass the same redaction processor as container logs. That lets your backend alert on unexpected server logins, with known limits: Tailscale SSH sessions appear as `login` or `su` lines without the tailnet user name, refused Tailscale SSH attempts leave no line there, user names and IP addresses leave the server for the logs backend, it is unverified that the Hetzner Ubuntu image writes `/var/log/auth.log`, and root on the server can stop the collector or edit the file. See [alerts.md](alerts.md).

### What runs where

| Piece | Owner | Where it is defined | Who boots it |
|---|---|---|---|
| `platform-db`, `platform-otel` | platform owner | `templates/platform/`, copied to `platform/` in the infra repo, with one destination file per server | the operator, with `kamal accessory boot all -d <server>` |
| the app database and its 3 roles | platform owner | `scripts/app-database.sh`, with the URLs from the app's Infisical project | the operator, once per app and after each password change |
| `<app>-backup` | app owner | the app's `config/deploy.yml` | the operator, once per app |
| the app container | app owner | the app's `config/deploy.yml` | the deploy workflow |

The platform service is a Kamal service with accessories only. It has no app role, so nothing deploys it by accident. Its secrets are in the Infisical project `slipway-platform`, which only people read. A workflow could boot it too, but that workflow would need its own Infisical identity and a CI tag that logs in to every server. The identity would be a sixth on Infisical Free, and the tag would be root on the whole fleet. A boot happens once per server and at each Postgres minor upgrade, so a person runs it.

### Each app reaches its own database only

`scripts/app-database.sh` makes these objects for an app. `<db>` is the app name with dashes changed to underscores. An app name must not end in `-app`, `-owner` or `-backup`. The group role of the app `shop-app` would be `shop_app`, the login role of the app `shop`. The script and the rollback workflow refuse such a name. The script also stops before any change when one of the four role names exists with another purpose.

| Object | Can do | Cannot do |
|---|---|---|
| database `<db>` | owned by `<db>_owner`, connection limit 30 | accept `PUBLIC` connections |
| `<db>_owner` | own the schema, run migrations | log in to another database, bypass row-level security of tables that force it |
| `<db>_app` | `SELECT`, `INSERT`, `UPDATE`, `DELETE` | create or alter a table, bypass row-level security, own anything |
| `<db>_backup` | `SELECT` on every table and sequence, bypass row-level security for `pg_dump` [68] | write a row, read `pg_authid`, reach another database |
| group role `<db>` | nothing. It cannot log in, and its members neither inherit nor set it | |

Two rules keep an app in its own database. Each one alone is enough.

1. `pg_hba.conf` has one line for apps: `hostssl samerole all samenet scram-sha-256`. `samerole` admits a role only to the database that has the name of a role that it is a member of [69]. The roles of app A are members of the group `a`, not of the group `b`. Superusers do not count as members for `samerole` [69]. A role counts as a member of itself, so `samerole` would let `postgres` log in to the database `postgres`. A line above it refuses every network login as `postgres`. The first line that matches decides, and a connection that matches no line is refused [69].
2. `REVOKE CONNECT` from `PUBLIC` on every database, the app databases, `postgres` and `template1` included. Each role gets `CONNECT` on its own database only.

`hostssl` matches only TLS connections [69], so a connection without TLS matches no line and is refused. `platform-db` makes a self-signed certificate on its first boot. Apps connect with `sslmode=require`, which encrypts but checks no certificate. The client and the server are on one Docker network on one host. An attacker who can intercept there is root on the host already. TLS still keeps the traffic out of a packet capture on that network. The private key never leaves the server.

`tests/backup-restore.sh` checks each of these rules on a real Postgres with two apps. It checks that each role of one app is refused on the other app's database and on `postgres`. It checks that a connection without TLS is refused. It checks that the superuser cannot log in over the network. We removed each of the two rules in turn, and the test still passed. With both removed, it failed.

### How a new app gets its database

Slipway runs `scripts/app-database.sh` from a machine on the tailnet, under `infisical run` for the app's project. The script reads the three URLs of the app, checks them, and sends idempotent SQL to `docker exec -u postgres platform-db psql`. A second run changes only the passwords, the two timeouts and the connection limit, so the same command rotates the passwords.

Every app shares one Postgres, so a stuck query or a forgotten transaction of one app holds locks and connections that the others need. The script sets `statement_timeout` and `idle_in_transaction_session_timeout` on `<db>_app`. The flags `--statement-timeout` and `--idle-in-transaction-timeout` change them, and `0` turns one off. They are defaults of the role, 60 seconds and 5 minutes. A session can set its own, so they guard against a mistake and not against a hostile app. The owner and backup roles have no timeout, because a migration or a `pg_dump` can run for a long time.

We compared three ways.

- The `postgresql` provider in OpenTofu. It can keep passwords out of state with `password_wo` [70]. But the runner must reach Postgres over the network, so Postgres must listen on the tailnet. The provider must log in as a superuser to plan, so the read-only plan identity would need a superuser login. The server and its Postgres must exist before the same apply can make the roles. And the passwords must come from somewhere the apply identity can read, which puts every app's database password in one project.
- A reusable workflow. It would need an identity that can read every app's Infisical project, or a CI tag that is root on every server. Both break the rule that no credential reaches more than one app.
- A script over the tailnet. The passwords stay in the app's own project. They travel on stdin, through SSH, into the container's socket. They are in no command line, no OpenTofu state and no CI log. Postgres needs no superuser login over the network. The cost is a person who runs it, once per app.

We picked the script. The SQL sets `log_statement` and `log_min_duration_statement` off for its session, so a slow `CREATE ROLE` cannot write a password to the log.

### What is lost, and what stays

A shared cluster gives up some isolation that one Postgres per app had.

- Noisy neighbor. One app's heavy query, lock storm or write burst takes CPU, disk and shared buffers from every other app on the server. The connection limit of each database caps only connections. The collector's `docker_stats` shows which container uses the CPU, but inside Postgres all apps are one container.
- One superuser and one blast radius. A Postgres vulnerability, a bad setting or a full disk hits every app on the server at once. A restart or a minor upgrade of `platform-db` stops every app's database together.
- One major version. All apps on a server move to the next Postgres major together, with the backup image.

These stay per app: the database and its 3 roles, the backup container, the R2 bucket and token, and the age key. The CI tag and the Infisical identities stay per app too.

The isolation between Postgres containers was weaker than it looked. The `deploy` user is in the `docker` group, which is root on the host [60]. Any app's CI can already `docker exec` into any container on its server, one Postgres per app included. Separate Postgres containers isolated load more than they isolated trust. The trust boundary is still the server. Apps that must not reach each other need separate servers.

### How many apps fit on one server

A Docker memory limit is a cap. When the caps add up to less than the RAM, no container can force the kernel to kill another. So we size a server by the sum of its caps.

| Item | Before (one Postgres per app) | Now (one Postgres per server) |
|---|---|---|
| Host: kernel, Docker, Tailscale, kamal-proxy, page cache floor | 2,048 MiB | 2,048 MiB |
| `platform-db`, `platform-otel` | none | 4,096 + 512 = 4,608 MiB |
| Each app | web 512 + db 1,024 + backup 256 + collector 256 = 2,048 MiB | web 512 + backup 128 = 640 MiB |
| Apps on 16 GB (16,384 MiB) | (16,384 - 2,048) / 2,048 = 7 | (16,384 - 2,048 - 4,608) / 640 = 15.2, so 15 |

At 15 apps, Postgres must also fit their connections. 15 apps with a pool of 10 each, plus a backup and a migration connection each, use about 180 of the 200 connections.

The backup container needs 128 MiB. We measured the resident memory of all its processes, summed every 100 ms. A 414 MB database with 300 tables peaked at 84 MiB for `backup.sh`. It peaked at 114 MiB for `drill.sh`, which runs `rclone`, `age` and `pg_restore` in the same container. A 94 MB database with 1,500 tables peaked at 84 and 108 MiB. The sum counts shared pages more than once, so the real use is lower. Both runs passed under a 96 MiB limit. Under 64 MiB, the drill failed once. 128 MiB is a third above the smallest limit that passed every run. The dump file sits on disk, and the kernel reclaims its page cache. So the 221 MB dump of the large database passed under 128 MiB too. `tests/backup-restore.sh` runs every backup and drill under the limit in `templates/service/config/deploy.yml`.

Smaller servers hold fewer apps. Change the Postgres settings in `platform/config/deploy.yml` together with its memory limit.

| Server | RAM | `platform-db` limit, `shared_buffers`, `max_connections` | `platform-otel` | Host | Apps at 640 MiB |
|---|---|---|---|---|---|
| CPX22 | 4 GB | 1 GB, 256MB, 60 | 256 MB | 1 GB | (4,096 - 1,024 - 1,024 - 256) / 640 = 2 |
| CPX32 | 8 GB | 2 GB, 512MB, 100 | 512 MB | 1.5 GB | (8,192 - 1,536 - 2,048 - 512) / 640 = 6 |
| CPX42 | 16 GB | 4 GB, 1GB, 200 | 512 MB | 2 GB | 15 |

These counts leave no room for the monthly drill. With room for it, the counts are 1, 5 and 14. See [The drill copy is isolated](#the-drill-copy-is-isolated).

They leave out a deploy too. A deploy needs 512 MiB more for a short time, twice in a row:

1. The pre-deploy hook runs the migration in a container of its own with a cap of 512 MiB. The old app container still runs.
2. The migration container ends. Then the new app container, 512 MiB, runs next to the old one until the old one has drained and stopped.

| Server | Free with the apps in the table | Free with one app less |
|---|---|---|
| CPX22 | 512 MiB | 1,152 MiB |
| CPX32 | 256 MiB | 896 MiB |
| CPX42 | 128 MiB | 768 MiB |

So with the full count, one deploy fits on a CPX22 only. With one app less, one deploy fits on all three. A deploy during a drill needs 512 + 528 = 1,040 MiB, which fits on the CPX22 only. Two apps that deploy at once need 1,024 MiB, and nothing stops them, because each repo has its own concurrency group. If you raise `memory` or `migrate_memory`, count the higher one.

These numbers are caps, not measured use. Above the RAM, a deploy can still pass. But then the kernel can kill a container when enough of them come near their caps at once. We did not measure this on a real server.

### What it costs

Prices were checked on 20 December 2026, before VAT.

- Hetzner listed every CX and CAX type as not available, CX33 and CX43 included [71]. The CPX22 costs EUR 19.49 a month in NBG1 and EUR 16.49 in HEL1 [72]. The CPX42 costs EUR 69.49 in NBG1 and EUR 58.99 in HEL1 [72]. A public IPv4 address adds EUR 0.50 a month, and backups add 20% of the server price [72]. At 15 apps on a CPX42 in HEL1, the server costs about EUR 3.93 per app.
- R2 Standard storage is free for the first 10 GB-month each month. After that it costs $0.0185 per GB-month for pay-as-you-go subscriptions that start on or after 1 January 2027. Subscriptions that started earlier keep $0.015 until 15 March 2027, then move to $0.0185 [73].
- Infisical Free has 5 identities, and human users count [53]. Slipway needs 2 for the infra repo and 2 per app, so Free holds you and one app. Pro bills every identity at $20 a month on annual billing, or $23 on monthly billing [53]. Run a self-hosted Infisical before the second app: [self-hosted-infisical.md](self-hosted-infisical.md).

- Healthchecks.io is free for 20 checks per account [85][86]. Each app needs 2. The platform needs 1 for drift, if you use it, and 2 for a self-hosted Infisical. So 8 apps use 2 x 8 + 3 = 19 checks, and app 9 would need 21. Without the drift check, 9 apps use all 20. Then you have two options. The Business plan has 100 checks for $20 a month, or $16 on annual billing [85]. Or host Healthchecks yourself, because its code is open source [87]. Do not split the checks over several free accounts. Healthchecks.io calls that abuse [85].

A Healthchecks.io check alerts only through its integrations. The API assigns none by default [86]. A check without one turns red and tells nobody. If you create checks through the API, set `channels` to `*` or to the integrations that you want.

## Schema changes ship in two releases

During a deploy, the old and new containers run side by side on the same database. Release one adds the new shape and writes both. Release two removes the old shape once no code reads it. This is Parallel Change [23]. Stripe moved large tables with the same steps [24].

A rollback restores code only. `kamal rollback` starts an older image that is still on the server [25]. So the rollback workflow refuses to cross a migration that can break the old code. `scripts/rollback-guard.sh` does the check, and it fails closed.

1. It refuses when the migrations folder is empty or missing. A wrong path gives an empty diff, and an empty diff looks safe.
2. It reads every commit between the target and HEAD, not only the two ends. A contract that ran and was then squashed away still counts. Renames count as a delete and an add.
3. It looks for destructive statements in every added, changed or removed migration, with or without a marker. It matches `DROP`, `RENAME`, `TRUNCATE`, a column type change, and the same helpers of Rails and Alembic. It also matches a new rule that can reject what the old code writes, such as `SET NOT NULL`, a constraint, a unique index, or a `CHECK`, `REFERENCES` or `UNIQUE` on a new column. `scripts/rollback-rules.pl` finds those, on tables that already exist only. The old code does not know a table that the same migration creates. If the file changes the search path, no table counts as new. A down section with a `DROP` still refuses. Case is ignored, and a statement may span lines.
4. It reads the live schema version from the database through the backup container, as the read-only role `<db>_backup` on the shared Postgres. The live commit cannot prove the schema: a failed deploy can migrate the database and still leave the old container live.
5. A risky migration whose number is above the live version never ran, so it does not block. One at or below the live version blocks, and nothing overrides that.
6. When the guard cannot tell, it refuses and says why. An operator who checked by hand can set `confirm_unapplied_migrations`.

The guard is a best-effort reader of common migration forms, not a SQL parser. It can miss a rule and it can refuse a harmless file. The owner decides. These are its known limits.

- It does not read SQL that a `DO` block or a function builds from parts, for example `format` with the table and the rule as arguments.
- It does not see a column of a domain type that carries a rule, for example `CREATE DOMAIN nonempty AS text NOT NULL`, then `ADD c nonempty`.
- It allows a foreign key from a new table, because most new tables have one. Such a key can block a delete of the parent row or a change of the referenced key, depending on its actions. `ON DELETE CASCADE` deletes the child rows instead. Then roll forward, or drop the constraint by hand.

The number of a migration is the leading number of its file or folder name. golang-migrate, goose, Rails, dbmate, sqlx and Prisma use such names. A tool with random IDs, such as Alembic, always needs the confirmation.

## A backup counts only after a restore

In January 2017, GitLab lost production data, and then found that its backups had failed for a long time. pg_dump ran an older major than the server, and the failure emails bounced [26]. Slipway has one rule for each of those failures.

1. The backup image is built from the same Postgres image as the database. It logs in as the app's `<db>_backup` role, which can only read, and only in the app's own database.
2. Each run pings Healthchecks.io at start and at success. A missed ping raises an alert, even when mail is broken [27].
3. A monthly drill restores the newest dump into a throwaway Postgres with `pg_restore --exit-on-error` [28] and compares it with the receipt taken at backup time. The throwaway Postgres is never `platform-db`, so a drill cannot touch the live data of any app. The drill and [restore.md](restore.md) use the same flag, and neither uses `--single-transaction`. Only the [empty-server restore of Infisical](self-hosted-infisical.md#restore-infisical-on-an-empty-server) still does. A single-transaction restore holds a lock on every table and index until it commits. In our test at the default lock table size, it restored none of 3,000 tables, and `--exit-on-error` restored all of them. Both restore into a new database, so a restore that stops leaves nothing to clean up but that database.

Dumps are encrypted with age to a public key [29]. The private key lives in Infisical and reaches the drill on stdin only. R2 has no object versioning [30], so a bucket lock blocks delete and overwrite. The lock lasts at least 35 days, so every dump outlives the next monthly drill. A lock wins over lifecycle rules, so the 42-day expiry never removes a locked dump [31].

Every backup container on a server has the same crontab and the same Postgres. So `backup.sh` first waits a fixed time that it derives from the app name, up to `BACKUP_JITTER_SECONDS` (default 1800, at most 7200). The dumps start between 03:00 and 03:30 UTC, and each app starts at the same minute every night. `BACKUP_JITTER_SECONDS=0` turns the delay off for a run by hand.

### The drill demands an exact match

A drill that passes on weak evidence is worse than no drill. So the drill fails on each of these.

- Any difference from the receipt, row counts too. `backup.sh` exports a snapshot, runs `pg_dump --snapshot` with it [65], and takes the receipt in the same transaction. Writes during the dump change neither, so an exact match is fair.
- A dump older than 26 hours. The drill reads the time when R2 stored the object, with `--use-server-modtime` [66]. The uploader can pick the object name and rclone's own time metadata, but not that time.
- A dump whose name does not match its upload time. Bucket locks do not block new objects [31], so a key holder could plant a dump with a far-future name. The newest dump by upload time must also have a name within 6 hours before that time.
- A receipt with an empty migration. An empty migrations table proves nothing about the schema.

A key holder can still upload a well-formed dump with a current name. The drill then proves that dump. Per-app buckets and tokens limit this to the app whose key leaked.

### What a passing drill proves

It proves these facts about the newest dump:

- R2 stored it within the age limit of the drill, and the age key in Infisical decrypts it. The limit is 26 hours unless the caller sets `max_dump_age_hours`.
- `pg_restore` puts it into an empty Postgres without an error.
- The highest value of the migrations column and the row count of each table match the receipt. For some tools the highest value is not the newest migration. `templates/service/config/deploy.yml` says for which.

It does not prove these:

- That the real restore works in every step. The drill restores as the superuser `postgres` with `--no-owner --no-privileges`. [restore.md](restore.md) restores with `--no-owner --role=<db>_owner` and keeps the grants of the dump. So a statement that only a superuser may run, or a grant to a role that does not exist, passes the drill and can stop the real restore.
- That the values in the rows are right. The receipt holds counts, not contents.
- That an older dump restores, or that the app runs on the restored database.

The real restore goes into a new database first, so such an error stops it before the live database changes. To test that path, do steps 1 to 8 of [restore.md](restore.md#procedure). Step 5 must create the `_restore` database in that test. If Postgres says that it exists already, stop. It can be the live database of another app, because `shop-restore` is a valid app name and its database is `shop_restore`. At the end, ask the owner, then drop only the database that step 5 of this test created.

### A green check and a red job can both be true

The drill pings Healthchecks.io as soon as the receipt matches. The workflow removes the scratch Postgres after that. If the cleanup fails, the check is green and the job is red.

A check stays green from its last ping until the next one is late. So green alone says nothing about this run. A drill that fails before its ping leaves the check green from the run before.

- For the backup, trust this run only: the time of the last ping in Healthchecks.io is the time of this job, and the job log has the line `Drill passed for <app>/<key>`. Then the newest dump restored and matched.
- Trust the red job for the server: a copy of production can still be there. Read the log and remove what it names. The next drill of the app tries again.

A drill counts as done only when the job is green too. Healthchecks.io does not alert on a failed cleanup, so watch the failed runs in GitHub.

### The drill copy is isolated

The restored database is a full copy of production. The drill starts it on a new Docker network with `--internal`, which has no route to any other network [67]. Only the app's backup container joins it. The Postgres password is new for each run, and the job masks it.

If the runner dies, nothing runs the cleanup. So Postgres runs under `timeout`, which stops it after 45 minutes, and `--rm` then deletes the container and its volume. The next drill of the same repo, app and environment removes any network or container that a dead run left. A concurrency group runs one such job at a time, so a leftover with that label belongs to no live run. A drill that restored but could not clean up fails, because a copy of production is still on the server. No drill removes the objects of another app or environment.

The scratch Postgres shares the server with the live apps. So it has a cap of 512 MB of memory and 1 CPU by default. The inputs `scratch_memory` and `scratch_cpus` change the caps. The container that claims the server takes 16 MiB more, so a drill needs 528 MiB. The app counts in [How many apps fit on one server](#how-many-apps-fit-on-one-server) leave 512 MiB on a CPX22, 256 MiB on a CPX32 and 128 MiB on a CPX42. That is too little on all three. So run one app less, or lower `scratch_memory` to what is left after the claim: `496m`, `240m` or `112m`. No test runs a real restore under a cap below 512 MB. Only one drill runs on a server at a time. Each drill first starts a small container with the fixed name `slipway-drill-claim`. Docker gives a name to one container only, so this is a lock across repos. A drill waits up to 20 minutes for it, then it fails. The claim ends by itself after an hour, longer than a drill job can run, so a dead runner blocks the others for an hour at most.

The image marks itself unhealthy when no backup succeeded for 26 hours. `kamal accessory details` shows that. Healthchecks.io stays the alarm.

## Agents stop before changes

The skills in `skills/` read and report. Each lists its tools in `allowed-tools`, which the Agent Skills specification marks as experimental [32]. No skill pre-approves `curl`, because a pre-approved `curl` can also delete and upload. Each skill allows GET requests only, and the owner approves each call. They separate what the config declares, what was observed now and what is unknown. They stop and ask before a deploy, a payment or a data delete [33].

## Pins have one source of truth

Dependabot moves one copy of each pin, after a 7-day cooldown. Its Docker update ignores new Postgres majors, because Slipway keeps pg_dump on the major of the database. Postgres itself asks for less: pg_dump refuses a newer server, but it can dump an older one [65]. `scripts/check-pins.sh` fails CI when another copy of the Postgres digest, the Syft version or the OpenTofu version differs. It also fails when an action has no full SHA pin with a version comment. Two files that pin one action to different SHAs also fail it.

The infra workflow runs `tofu init -lockfile=readonly` [79]. The infra repo commits `.terraform.lock.hcl`, and init fails when the file is missing or names another provider version. So a new provider reaches the write credentials only after a merge. A pull request can change the file too, but its plan holds read-only credentials.

Dependabot does not read Kamal files. The collector, Infisical and Redis images in `templates/platform/` and `templates/infisical/` move by hand, with the same 7-day rule. Their Postgres digest must still match the backup image, and `scripts/check-pins.sh` checks that.

The backup image ships the license text of age, rclone and supercronic in `/usr/share/doc/`.

## Sources

1. Cloudflare, IP ranges. https://www.cloudflare.com/ips/
2. Hetzner Docs, Cloud Firewalls FAQ. https://docs.hetzner.com/cloud/firewalls/faq/
3. Docker Docs, Packet filtering and firewalls. https://docs.docker.com/engine/network/packet-filtering-firewalls/
4. Tailscale provider, tailscale_tailnet_key. https://registry.terraform.io/providers/tailscale/tailscale/latest/docs/resources/tailnet_key
5. Tailscale Docs, Tags. https://tailscale.com/docs/features/tags
6. OpenBSD manual, sshd_config(5). https://man.openbsd.org/sshd_config
7. cloud-init Docs, Module reference, Set Passwords (`ssh_pwauth`). https://docs.cloud-init.io/en/latest/reference/modules.html
8. Ubuntu Server docs, Automatic updates. https://ubuntu.com/server/docs/how-to/software/automatic-updates/
9. OpenTofu Docs, State and plan encryption. https://opentofu.org/docs/language/state/encryption/
10. Google SRE book, Release Engineering. https://sre.google/sre-book/release-engineering/
11. CISA, Supply chain compromise of tj-actions/changed-files (CVE-2025-30066). https://www.cisa.gov/news-events/alerts/2025/03/18/supply-chain-compromise-third-party-tj-actionschanged-files-cve-2025-30066-and-reviewdogaction
12. GitHub Docs, Secure use reference. https://docs.github.com/en/actions/reference/security/secure-use
13. GitHub Changelog, Secure cloud deployments with OpenID Connect. https://github.blog/changelog/2021-10-27-github-actions-secure-cloud-deployments-with-openid-connect/
14. Tailscale Docs, Workload identity federation. https://tailscale.com/docs/features/workload-identity-federation
15. Infisical, secrets-action. https://github.com/Infisical/secrets-action
16. Kamal Docs, kamal secrets. https://kamal-deploy.org/docs/commands/secrets/
17. Kamal Docs, Proxy configuration. https://kamal-deploy.org/docs/configuration/proxy/
18. basecamp/kamal-proxy, README. https://github.com/basecamp/kamal-proxy
19. Amazon Builders' Library, Implementing health checks. https://aws.amazon.com/builders-library/implementing-health-checks/
20. basecamp/kamal, release v2.13.0. https://github.com/basecamp/kamal/releases/tag/v2.13.0
21. Cloudflare Docs, Full (strict) SSL mode. https://developers.cloudflare.com/ssl/origin-configuration/ssl-modes/full-strict/
22. Kamal Docs, Accessories. https://kamal-deploy.org/docs/configuration/accessories/
23. Martin Fowler, Parallel Change. https://martinfowler.com/bliki/ParallelChange.html
24. Stripe, Online migrations at scale. https://stripe.com/blog/online-migrations
25. Kamal Docs, kamal rollback. https://kamal-deploy.org/docs/commands/rollback/
26. GitLab, Postmortem of database outage of January 31. https://about.gitlab.com/blog/postmortem-of-database-outage-of-january-31/
27. Healthchecks.io Docs, Pinging API. https://healthchecks.io/docs/http_api/
28. PostgreSQL Docs, pg_restore. https://www.postgresql.org/docs/current/app-pgrestore.html
29. age, file encryption. https://github.com/FiloSottile/age
30. Cloudflare Docs, R2 S3 API compatibility. https://developers.cloudflare.com/r2/api/s3/api/
31. Cloudflare Docs, R2 bucket locks. https://developers.cloudflare.com/r2/buckets/bucket-locks/
32. Agent Skills, Specification. https://agentskills.io/specification
33. Anthropic, Building effective agents. https://www.anthropic.com/engineering/building-effective-agents
34. Cloudflare Docs, WAF Managed Rules. https://developers.cloudflare.com/waf/managed-rules/
35. Cloudflare Docs, Rate limiting rules. https://developers.cloudflare.com/waf/rate-limiting-rules/
36. Cloudflare Docs, Rules language operators. https://developers.cloudflare.com/ruleset-engine/rules-language/operators/
37. Cloudflare Docs, Authenticated Origin Pulls and zone-level setup. https://developers.cloudflare.com/ssl/origin-configuration/authenticated-origin-pull/
38. Cloudflare Docs, WAF Managed Rules configuration using Terraform. https://developers.cloudflare.com/terraform/additional-configurations/waf-managed-rulesets/
39. basecamp/kamal-proxy, source. https://github.com/basecamp/kamal-proxy
40. Cloudflare Docs, Cloudflare Tunnel. https://developers.cloudflare.com/cloudflare-one/networks/connectors/cloudflare-tunnel/
41. Cloudflare Docs, Zone-level Authenticated Origin Pulls. https://developers.cloudflare.com/ssl/origin-configuration/authenticated-origin-pull/set-up/zone-level/
42. actions/attest, README. https://github.com/actions/attest
43. GitHub Docs, Artifact attestations. https://docs.github.com/en/actions/concepts/security/artifact-attestations
44. Sigstore Docs, Signing overview. https://docs.sigstore.dev/cosign/signing/overview/
45. GitHub Docs, Use artifact attestations. https://docs.github.com/en/actions/how-tos/secure-your-work/use-artifact-attestations/use-artifact-attestations
46. GitHub CLI manual, gh attestation verify. https://cli.github.com/manual/gh_attestation_verify
47. GitHub Docs, Contexts reference, job context. https://docs.github.com/en/actions/reference/workflows-and-actions/contexts
48. GitHub Docs, Events that trigger workflows, workflow_run. https://docs.github.com/en/actions/reference/workflows-and-actions/events-that-trigger-workflows
49. GitHub Changelog, Immutable subject claims for GitHub Actions OIDC tokens, 2026-04-23. https://github.blog/changelog/2026-04-23-immutable-subject-claims-for-github-actions-oidc-tokens
50. GitHub Docs, OpenID Connect reference. https://docs.github.com/en/actions/reference/security/oidc
51. Infisical Docs, OIDC auth for GitHub. https://infisical.com/docs/documentation/platform/identities/oidc-auth/github
52. Infisical Docs, Folder-level access controls. https://infisical.com/docs/documentation/platform/access-controls/folder-rbac
53. Infisical, Pricing. https://infisical.com/pricing
54. Tailscale Docs, Tailscale SSH. https://tailscale.com/kb/1193/tailscale-ssh
55. Tailscale Docs, Policy file syntax. https://tailscale.com/kb/1337/policy-syntax
56. Tailscale Docs, Trust credentials. https://tailscale.com/kb/1623/trust-credentials
57. Tailscale provider v0.30.0, tailscale_federated_identity. https://github.com/tailscale/terraform-provider-tailscale/blob/v0.30.0/docs/resources/federated_identity.md
58. Kamal Docs, SSH configuration. https://kamal-deploy.org/docs/configuration/ssh/
59. net-ssh v8.3.0, default authentication methods. https://github.com/net-ssh/net-ssh/blob/v8.3.0/lib/net/ssh/config.rb
60. Docker Docs, Linux post-installation steps. https://docs.docker.com/engine/install/linux-postinstall/
61. Cloudflare Docs, R2 API tokens. https://developers.cloudflare.com/r2/api/tokens/
62. GitHub Docs, Control the concurrency of workflows and jobs. https://docs.github.com/en/actions/how-tos/write-workflows/choose-when-workflows-run/control-workflow-concurrency
63. GitHub Docs, Deployments and environments. https://docs.github.com/en/actions/reference/workflows-and-actions/deployments-and-environments
64. RubyGems Guides, bundle config (`frozen`, lockfile checksums). https://guides.rubygems.org/command-reference/bundle-config/
65. PostgreSQL Docs, pg_dump (`--snapshot`). https://www.postgresql.org/docs/current/app-pgdump.html
66. rclone Docs, `--use-server-modtime`. https://rclone.org/docs/#use-server-modtime
67. Docker Docs, docker network create (`--internal`). https://docs.docker.com/reference/cli/docker/network/create/
68. PostgreSQL Docs, pg_dump (row security: "If the user does not have sufficient privileges to bypass row security, then an error is thrown"). https://www.postgresql.org/docs/18/app-pgdump.html
69. PostgreSQL Docs, The pg_hba.conf file (`samerole`, `samenet`, `hostssl`, `reject`, first match). https://www.postgresql.org/docs/18/auth-pg-hba-conf.html
70. cyrilgdn/postgresql provider, postgresql_role (`password_wo`). https://registry.terraform.io/providers/cyrilgdn/postgresql/latest/docs/resources/postgresql_role
71. Hetzner, Cost-Optimized cloud servers. https://www.hetzner.com/cloud/cost-optimized/
72. Hetzner, cloud price data and Regular Performance cloud servers. https://www.hetzner.com/_resources/app/data/bench/cloud_data.json and https://www.hetzner.com/cloud/regular-performance/ and https://docs.hetzner.com/cloud/billing/faq/
73. Cloudflare Docs, R2 pricing. https://developers.cloudflare.com/r2/pricing/
74. basecamp/kamal v2.13.0, `kamal deploy` pulls the image, then runs the pre-deploy hook, then boots the app. https://github.com/basecamp/kamal/blob/v2.13.0/lib/kamal/cli/main.rb
75. hetznercloud/hcloud provider v1.72.0, hcloud_server (`ssh_keys`, `keep_disk`, delete and change of type). https://github.com/hetznercloud/terraform-provider-hcloud/blob/v1.72.0/internal/server/resource.go and https://github.com/hetznercloud/terraform-provider-hcloud/blob/v1.72.0/docs/resources/server.md
76. Hetzner Cloud API, change the type of a server, and error codes. https://docs.hetzner.cloud/
77. OpenTofu Docs, Resource behavior (`destroy`, `prevent_destroy`). https://opentofu.org/docs/language/resources/behavior/
78. Docker Docs, JSON File logging driver. https://docs.docker.com/engine/logging/drivers/json-file/
79. OpenTofu Docs, tofu init (`-lockfile`). https://opentofu.org/docs/cli/commands/init/
80. Tailscale Docs, Update Tailscale. https://tailscale.com/kb/1067/update
81. cloudflare/cloudflare provider v5.30.0, r2_bucket_lock and r2_bucket_lifecycle (create and update). https://github.com/cloudflare/terraform-provider-cloudflare/blob/v5.30.0/internal/services/r2_bucket_lock/resource.go and https://github.com/cloudflare/terraform-provider-cloudflare/blob/v5.30.0/internal/services/r2_bucket_lifecycle/resource.go
82. basecamp/kamal-proxy v0.10.5, health check (any status from 200 to 299 passes). https://github.com/basecamp/kamal-proxy/blob/v0.10.5/internal/server/health_check.go
83. Infisical v0.167.26, bound claims (a list with commas, glob match on each entry). https://github.com/Infisical/infisical/blob/v0.167.26/backend/src/services/identity/identity-auth-policy-values.ts and https://github.com/Infisical/infisical/blob/v0.167.26/backend/src/services/identity-oidc-auth/identity-oidc-auth-service.ts
84. Infisical v0.167.26, project slugs (5 to 64 characters on create, or the name plus 4 random characters). https://github.com/Infisical/infisical/blob/v0.167.26/backend/src/server/routes/v1/project-router.ts and https://github.com/Infisical/infisical/blob/v0.167.26/backend/src/domains/platform/projects/ce/models/project.ts
85. Healthchecks.io, Plans and pricing. https://healthchecks.io/pricing/ (read 27 December 2026)
86. Healthchecks.io Docs, Management API v3 (check limit, `channels`). https://healthchecks.io/docs/api/ (read 27 December 2026)
87. Healthchecks.io, Frequently asked questions (self-hosting). https://healthchecks.io/faq/ (read 27 December 2026)
88. Cloudflare Docs, Cloudflare origin CA. https://developers.cloudflare.com/ssl/origin-configuration/origin-ca/ (read 27 December 2026)
