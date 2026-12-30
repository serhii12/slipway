# Who can do what

Each trust boundary has its own credentials. No service repo holds a credential of another app or of the platform.

| Identity | Trusted for | Can read or do |
|---|---|---|
| `<app>` deploy, in Infisical | the app repo on `main`, in `deploy.yml` or `rollback.yml` of Slipway | Infisical project `<app>` only |
| `<app>` drill, in Infisical | the app repo on `main`, in `restore-drill.yml` | Infisical project `<app>-drill` only, which holds the app's age key |
| `tag:ci-<app>`, in Tailscale | the app repo on `main`, in a Slipway workflow | Tailscale SSH as `deploy` on the app's own server only |
| `<app>` R2 token | the app's backup accessory | objects in the bucket `<prefix>-<app>` only. It cannot change or remove the bucket lock. |
| infra plan, in Infisical and Tailscale | any ref of the infra repo, pull requests too | read-only provider tokens, read-only state access |
| infra apply, in Infisical and Tailscale | the infra repo in the GitHub environment `infra-apply`, which admits `main` only | write tokens, the only R2 token that can edit a bucket lock |
| `<db>_owner`, in Postgres | the pre-deploy hook of the app | own the app's database and schema, run migrations |
| `<db>_app`, in Postgres | the app container | read and write rows of the app's own database. No DDL, no `BYPASSRLS`. |
| `<db>_backup`, in Postgres | the app's backup container | read the app's own database |
| the Postgres superuser | a person, with `docker exec -u postgres platform-db` on the server | every database on that server. It cannot log in over the network. |

No Postgres role of one app can log in to the database of another app. `<db>` is the app name with dashes changed to underscores. An app name must not end in `-app`, `-owner` or `-backup`. Those endings would give two apps the same role name. With the default Tailscale tags, the names `infra` and `infra-plan` are taken too.

The `deploy` user is in the `docker` group, which is root on that server. Through it, an app's CI can reach every container on its server, the shared Postgres included. Thus apps that must not reach each other need separate servers. See [design.md](design.md).

```mermaid
flowchart TD
  USR["Visitor"] --> CF["Cloudflare: TLS, WAF, rate limit"]
  CF -- "TCP 80 and 443" --> FW["Hetzner firewall"]
  subgraph SRV["Server prod-1"]
    PX["kamal-proxy"] --> WA["App A"]
    PX --> WB["App B"]
    WA -- "database A only" --> DB[("platform-db")]
    WB -- "database B only" --> DB
    BA["Backup of app A"] -- "reads database A only" --> DB
    WA -- "OTLP" --> OT["platform-otel"]
    WB -- "OTLP" --> OT
  end
  FW --> PX
  CI["CI of app A"] -- "Tailscale SSH as deploy" --> SRV
  ADM["Admin"] -- "Tailscale SSH as deploy, or as root after a recent sign-in" --> SRV
  AGT["Coding agent"] --> DEV["Dev box"]
  AGT -. "denied" .-> SRV
  BA -- "encrypted dump" --> R2[("R2 bucket of app A")]
  OT -- "traces, metrics, logs" --> TEL["Telemetry backend"]
  CI -- "HTTPS 443" --> INF["Self-hosted Infisical, on a server of its own"]
  ADM -- "HTTPS 443" --> INF
  ICI["Infra CI"] -- "HTTPS 443" --> INF
  SRV -. "denied" .-> INF
```

Built and tested with local stand-ins. Not yet run on real accounts.

Limits: the arrows of the self-hosted Infisical exist only if you run one. App B has its own CI, backup and bucket too. The CI of app A can reach app B on this server, because `deploy` is root there through Docker. The firewall also opens UDP 41641 to everyone by default, for direct Tailscale paths. Only tests with mock providers cover Cloudflare, the firewall and the Tailscale policy.
