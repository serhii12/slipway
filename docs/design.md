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
- Ubuntu installs security updates by default, but `Automatic-Reboot` defaults to false [8]. Kernel fixes load only after a reboot, so Slipway reboots at 04:00 when an update needs it.
- Docker and Tailscale come from their signed apt repositories.

The auth key sits in `user_data`, in server metadata and in OpenTofu state. That is why it is single-use and short-lived, and why OpenTofu state encryption is on [9].

## Every release is one image with one name

The deploy workflow builds the image once and tags it with the full commit SHA. It runs that exact image against an empty Postgres, with only `DATABASE_URL` and `PORT` set. The app must run every migration, answer 200 on `/up` and report the SHA on `/version.json`. Then the workflow pushes the image. Nothing rebuilds it later. Release engineering at Google argues for the same property: each release is a known, reproducible artifact [10].

Every third-party action is pinned to a full commit SHA. In March 2025, attackers moved the tags of `tj-actions/changed-files`, and repos that used tags leaked CI secrets (CVE-2025-30066) [11]. GitHub recommends full-length SHA pins [12]. Dependabot moves the pins forward on purpose, after a cooldown.

## Every image has a signed provenance and an SBOM

After the push, the deploy workflow reads the image digest from the registry. Syft writes an SPDX SBOM of that digest. Then `actions/attest` signs two attestations for the digest: SLSA build provenance and the SBOM [42]. Before `kamal deploy`, `gh attestation verify` checks the provenance of the same digest. A failed check stops the deploy.

Slipway uses GitHub artifact attestations, not cosign keyless. Both sign with a short-lived Sigstore certificate from the OIDC token of the job. GitHub attestations need fewer parts.

- One pinned action makes both attestations. No signing tool is installed.
- `gh` is already on the runner, and it does the verification.
- GitHub stores the attestations, so nothing extra goes to the registry.
- In a private repo, GitHub signs with its own Sigstore instance, which has no public transparency log [43]. Cosign keyless sends each signing event to the public Rekor log [44]. That would publish the names of private repos.

GitHub Free, Pro and Team support attestations in public repos only. A private repo needs GitHub Enterprise Cloud [45]. A private service repo on a different plan must set `attest: false`. Then the deploy shows a warning and runs without provenance.

A reusable workflow signs as itself, not as the caller. `gh` then requires a check of the signer workflow [46]. The verify step reads the Slipway repo, workflow file and commit from `job.workflow_repository`, `job.workflow_file_path` and `job.workflow_sha` [47]. It passes them as `--signer-workflow` and `--signer-digest`. It also refuses attestations from self-hosted runners. GitHub rates attestations alone at SLSA Build Level 2. A reusable workflow gives the build isolation that Level 3 asks for [43].

Kamal pulls by tag, not by digest. Just before `kamal deploy`, the workflow reads the tag again. It stops if the tag names a different digest. Deploys and rollbacks of one app share one concurrency group in every environment, so two Slipway runs never push the same tag at once. A push from another workflow, after that check and before the pull on the server, can still change the image. Only a token with `packages: write` on the app repo can do that push.

Syft is pinned by version and SHA-256, the same as the CI linters. It is the tool that `anchore/sbom-action` downloads, without the artifact and release uploads of that action. A new Syft release moves in only after the 7-day cooldown that Dependabot uses for every other pin.

These limits apply.

- A deploy that waits for CI runs on `workflow_run`. For that event, GitHub sets the commit of the run to the last commit on the default branch [48]. The provenance names that commit. The image is built from the commit that CI tested, which the image label `org.opencontainers.image.revision` records. The two commits differ only when a newer commit arrived before the deploy started. Thus the verify step does not check the source commit.
- The rollback workflow does not verify. It starts an image that is already on the server.
- `backup-image.yml` attests the backup image in the same way. `scripts/pin-slipway.sh` verifies its provenance, signer workflow and source commit when `gh` is installed.

To check an app image by hand, run `gh attestation verify oci://ghcr.io/<owner>/<app>@<digest> --repo <owner>/<app repo> --signer-repo <owner>/slipway`. Add `--predicate-type https://spdx.dev/Document/v2.3` to check the SBOM.

## CI holds no long-lived secrets

GitHub stores only identifiers. The job trades its GitHub OIDC token [13] for an ephemeral Tailscale node [14] and for the app's secrets in Infisical [15]. Kamal has no Infisical adapter in `kamal secrets` [16], so the Infisical action exports the secrets as job env vars and `.kamal/secrets` reads them by name.

### Trust rules use immutable IDs

Since 15 July 2026, a new repo gets an OIDC subject with the owner ID and the repo ID, for example `repo:octocat@123456/my-repo@456789:ref:refs/heads/main` [49]. Renames and transfers after that date also use the new form [49]. A rule that names only `OWNER/REPO` fails for those repos. Infisical rejects it with a 403 [51].

Every Slipway rule uses the immutable form. A name can move to a new owner after a delete or a rename. An ID cannot. The tailnet module accepts only `OWNER@ID/REPO@ID`, with no wildcard, and builds the subject from it. Its tests reject a wildcard owner, a wildcard repo, a name without its ID and a smuggled `:pull_request` suffix.

GitHub documents the immutable form for branch subjects only [50]. Slipway assumes the same prefix for `pull_request` and `environment` subjects. That is in the list of items not yet verified.

Each identity also pins the claim `job_workflow_ref`, which names the reusable workflow of the job [50]. Infisical matches claims with glob patterns [51], and the Tailscale provider has `custom_claim_rules` [57]. So a workflow that the service repo writes itself cannot use the app's identities. Only a Slipway reusable workflow can.

### Each app has its own credentials

One shared identity would let any service repo read every other app's secrets and the platform's admin tokens. Slipway gives each trust boundary its own credentials.

- Infisical. Each app has a deploy identity and a drill identity, and each has the role Viewer on its own project only. The infra repo has a plan identity and an apply identity, each on its own project. A project per boundary works on every plan. Folder-level access can do the same inside one project, but it needs the Pro plan, and a folder grant does not reach its subfolders [52]. Infisical Free allows 5 machine identities [53]. Slipway needs 2 per app and 2 for the infra repo.
- Tailscale. Each app has its own federated identity, trusted for its own repo on `main` [57]. It can mint keys for `tag:ci-<app>` only. The policy lets that tag reach port 22 and log in as `deploy` on the app's own servers only. Each server has its own tag for this. The provider checks the policy `tests` and `sshTests` at plan time.
- Tag ownership. An auth key can carry the tags of its credential, or tags that those tags own [56]. The infra identity carries `tag:slipway-infra`, which owns the server and CI tags. No device carries `tag:slipway-infra`, and no device tag owns another tag. So a server or a CI node can never claim another server's tag.
- R2. Each app has its own bucket. Its token has Object Read & Write on that bucket only [61]. Object tokens cannot edit bucket configuration [61], so they cannot remove the bucket lock. Only the infra apply token has Workers R2 Storage Write, which can [61]. No service repo can read it.
- age. Each app has its own key pair. The drill identity of one app cannot decrypt the dumps of another.

The `deploy` user is in the `docker` group, which grants root-level privileges [60]. Kamal needs that group. So per-app Unix users on one server would not separate apps. The boundary is the server: an app's CI reaches only its own servers. Apps that must not reach each other need separate servers.

A workflow on `main` that can use the app's identity can still mint a reusable or long-lived key for `tag:ci-<app>`. Tailscale has no setting that forces CI keys to be ephemeral. The key reaches only what that tag reaches.

### Secrets reach only the step that needs them

Kamal and its gems come from `kamal/Gemfile.lock`, which records a SHA-256 checksum for each gem [64]. The workflow installs them with the `frozen` setting, so Bundler installs the lockfile exactly or fails [64]. Bundler 4 rejects the old `--frozen` flag and points to this setting. The install runs before any secret exists.

The Infisical action can export to the job env only. Its file mode writes `KEY='value'` lines without escaping and does not mask the values in the log. So the workflow records the job env names before the secrets arrive. Right after Kamal, a step blanks every name that the action added. No later step or post step sees the secrets.

A reusable workflow can check out its own source with `job.workflow_repository` and `job.workflow_sha` [47]. Slipway checks out only `kamal/` and `scripts/` of the exact commit that runs. It does so after the build, so the app's build context never holds them.

### Plans of pull requests are read-only

A pull request job gets a subject that ends in `:pull_request` [50]. `tofu plan` runs the code of the pull request, and that code can run programs, for example through a `data "external"` block. So a plan must never hold a credential that can write.

- Plan and drift use the plan identities. They hold read-only provider tokens and an Object Read only token for the state bucket. They run with `-lock=false`, because they cannot write the lock file.
- The plan identities trust any ref of the infra repo, after the repo ID. They can read state, and the state passphrase decrypts it. State holds the server auth keys, which are single-use and dead after one hour, and the origin pull key when it is set.
- Apply runs only on `main`, after a push or a manual run. It runs in the GitHub environment `infra-apply`. The environment admits `main` only, and it can require a reviewer [63]. Its job has the subject `...:environment:infra-apply` [50], which is the only subject that the apply identities trust.

## Concurrency never drops a deploy

By default, a new run in a concurrency group cancels the pending run [62]. Then a deploy could cancel a pending rollback, and a pull request plan could cancel a pending apply. With `queue: max`, up to 100 runs wait in order [62]. Deploys and rollbacks use it, and so do apply and drift. A plan is read-only, so a newer plan of the same pull request cancels an older one. GitHub does not allow `queue: max` with `cancel-in-progress: true` [62].

actionlint 1.7.12 does not know the `queue` key yet. CI ignores that one message.

## Kamal moves traffic only after the new container is ready

kamal-proxy calls `GET /up` on the new container once per second and moves traffic only after a 200 [17]. If `/up` never turns 200 before `deploy_timeout`, the deploy fails and traffic stays on the old container [18].

So `/up` is a readiness check. It returns 200 only after migrations finish and the database answers. It checks no cache and no third-party API. A readiness check that depends on a shared service can pull every instance out of routing at once [19].

Kamal 2.13.0 requires kamal-proxy 0.10.5 and refuses accessory ports without a bind address [20]. Slipway publishes no accessory port. Run `kamal proxy reboot` once per server after the upgrade.

Automatic Let's Encrypt in Kamal works for one server only [17]. Slipway serves a Cloudflare Origin CA certificate instead, and the zone runs in Full (strict) mode, which checks it [21].

## A deploy is done when the public URL shows the new SHA

Kamal's exit code proves that the server took the container. Visitors reach the app through Cloudflare, DNS and TLS, which Kamal never checks. The last step polls the public `/version.json` until it reports the new SHA, for up to five minutes.

Before the build, the deploy checks that its commit is on the default branch. A tag or a fork branch with the same name cannot slip in through `workflow_run`. Then it reads the live SHA from the same URL. If production runs a newer commit, the deploy skips. If the live SHA cannot be read, the deploy stops. A guess there could put an older commit over a newer one. Only the first deploy of an app, with `first_deploy: true`, goes on without a live SHA.

## Many apps share one server

Each app has its own Kamal `service` name and its own `proxy.host`. Accessories get the name `<service>-<accessory>` on the `kamal` network [22], so two apps never share a container called `postgres`.

## Schema changes ship in two releases

During a deploy, the old and new containers run side by side on the same database. Release one adds the new shape and writes both. Release two removes the old shape once no code reads it. This is Parallel Change [23]. Stripe moved large tables with the same steps [24].

A rollback restores code only. `kamal rollback` starts an older image that is still on the server [25]. So the rollback workflow refuses to cross a migration that can break the old code. `scripts/rollback-guard.sh` does the check, and it fails closed.

1. It refuses when the migrations folder is empty or missing. A wrong path gives an empty diff, and an empty diff looks safe.
2. It reads every commit between the target and HEAD, not only the two ends. A contract that ran and was then squashed away still counts. Renames count as a delete and an add.
3. It looks for destructive statements in every added, changed or removed migration, with or without a marker. It matches `DROP`, `RENAME`, `TRUNCATE`, a column type change, and the same helpers of Rails and Alembic. Case is ignored, and a statement may span lines.
4. It reads the live schema version from the database through the backup container. The live commit cannot prove the schema: a failed deploy can migrate the database and still leave the old container live.
5. A risky migration whose number is above the live version never ran, so it does not block. One at or below the live version blocks, and nothing overrides that.
6. When the guard cannot tell, it refuses and says why. An operator who checked by hand can set `confirm_unapplied_migrations`.

The number of a migration is the leading number of its file or folder name. golang-migrate, goose, Rails, dbmate, sqlx and Prisma use such names. A tool with random IDs, such as Alembic, always needs the confirmation.

## A backup counts only after a restore

In January 2017, GitLab lost production data, and then found that its backups had failed for a long time. pg_dump ran an older major than the server, and the failure emails bounced [26]. Slipway has one rule for each of those failures.

1. The backup image is built from the same Postgres image as the database.
2. Each run pings Healthchecks.io at start and at success. A missed ping raises an alert, even when mail is broken [27].
3. A monthly drill restores the newest dump into a throwaway Postgres with `pg_restore --single-transaction` [28] and compares it with the receipt taken at backup time.

Dumps are encrypted with age to a public key [29]. The private key lives in Infisical and reaches the drill on stdin only. R2 has no object versioning [30], so a bucket lock blocks delete and overwrite. The lock lasts at least 35 days, so every dump outlives the next monthly drill. A lock wins over lifecycle rules, so the 42-day expiry never removes a locked dump [31].

### The drill demands an exact match

A drill that passes on weak evidence is worse than no drill. So the drill fails on each of these.

- Any difference from the receipt, row counts too. `backup.sh` exports a snapshot, runs `pg_dump --snapshot` with it [65], and takes the receipt in the same transaction. Writes during the dump change neither, so an exact match is fair.
- A dump older than 26 hours. The drill reads the time when R2 stored the object, with `--use-server-modtime` [66]. The uploader can pick the object name and rclone's own time metadata, but not that time.
- A dump whose name does not match its upload time. Bucket locks do not block new objects [31], so a key holder could plant a dump with a far-future name. The newest dump by upload time must also have a name within 6 hours before that time.
- A receipt with an empty migration. An empty migrations table proves nothing about the schema.

A key holder can still upload a well-formed dump with a current name. The drill then proves that dump. Per-app buckets and tokens limit this to the app whose key leaked.

### The drill copy is isolated

The restored database is a full copy of production. The drill starts it on a new Docker network with `--internal`, which has no route to any other network [67]. Only the app's backup container joins it. The Postgres password is new for each run, and the job masks it.

If the runner dies, nothing runs the cleanup. So Postgres runs under `timeout`, which stops it after 45 minutes, and `--rm` then deletes the container and its volume. The next drill removes any network or container that a dead run left.

The image marks itself unhealthy when no backup succeeded for 26 hours. `kamal accessory details` shows that. Healthchecks.io stays the alarm.

## Agents stop before changes

The skills in `skills/` read and report. Each lists its tools in `allowed-tools`, which the Agent Skills specification marks as experimental [32]. No skill pre-approves `curl`, because a pre-approved `curl` can also delete and upload. Each skill allows GET requests only, and the owner approves each call. They separate what the config declares, what was observed now and what is unknown. They stop and ask before a deploy, a payment or a data delete [33].

## Pins have one source of truth

Dependabot moves one copy of each pin, after a 7-day cooldown. Its Docker update ignores new Postgres majors, because pg_dump must match the database major. `scripts/check-pins.sh` fails CI when another copy of the Postgres digest, the Syft version or the OpenTofu version differs. It also fails when an action has no full SHA pin with a version comment. Two files that pin one action to different SHAs also fail it.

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
