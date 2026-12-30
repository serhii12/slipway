# Deploy flow

Each deploy does these steps:

1. Build the image once, tagged with the full commit SHA. With `attest: true`, a later run of the same commit reuses the image if its provenance verifies. With `attest: false`, every run builds again.
2. Run that exact image against an empty Postgres. It must answer 200 on `/up` and report the SHA on `/version.json`.
3. Push the tested image to GHCR.
4. With `attest: true`, write an SBOM of the pushed digest. Sign build provenance and the SBOM as GitHub artifact attestations.
5. With `attest: true`, verify the provenance of that digest. A failed check stops the deploy.
6. Install Kamal from a lockfile with checksums.
7. Join the tailnet and read the app secrets, both with GitHub OIDC.
8. Run `kamal deploy` with that SHA. Its pre-deploy hook migrates the database as the owner role. kamal-proxy moves traffic only after `/up` answers with a 2xx. Answer exactly 200, because the checks in steps 2 and 9 accept nothing else.
9. Remove the secrets from the job. Then poll the public `/version.json` and `/up` until both answer 200 and `/version.json` reports the SHA.

```mermaid
flowchart TD
  CI["ci passes on a push to main"] --> BR
  MAN["Manual run on main, with a SHA or the newest commit"] --> BR
  BR{"Is the commit on the default branch?"}
  BR -- "no" --> STOP["Stop. Nothing is deployed"]
  BR -- "yes" --> LIVE{"What does the public /version.json say?"}
  LIVE -- "a newer commit" --> SKIP["Skip the deploy"]
  LIVE -- "a diverged commit, or 200 without a SHA" --> STOP
  LIVE -- "no 200" --> FD{"Is first_deploy true?"}
  FD -- "no" --> STOP
  FD -- "yes" --> REG
  LIVE -- "the same or an older commit" --> REG{"Is there an image of this commit in GHCR?"}
  REG -- "no, or attest is false" --> BUILD["Build once, tagged with the SHA"]
  REG -- "yes" --> PROV{"Do the provenance and the labels fit?"}
  PROV -- "no" --> STOP
  PROV -- "only the service label is missing" --> BUILD
  PROV -- "yes" --> SMOKE
  BUILD --> SMOKE["Smoke test on an empty Postgres: 200 on /up, and the SHA"]
  SMOKE --> PUSH["Push the image, if this run built it"]
  PUSH --> SIGN["With attest: sign what is missing, then verify it"]
  SIGN --> KAMAL["Install Kamal from the lockfile"]
  KAMAL --> TAIL["Join the tailnet with OIDC"]
  TAIL --> SEC["Fetch the app secrets with OIDC"]
  SEC --> CHECK["Check the kamal config and the digest of the tag"]
  CHECK --> MIG["kamal deploy: the pre-deploy hook migrates as the owner role"]
  MIG --> PROXY{"Does the new container answer 2xx on /up?"}
  PROXY -- "no" --> OLD["The job fails. An old container keeps the traffic"]
  PROXY -- "yes" --> SW["kamal-proxy moves the traffic. The job drops the secrets"]
  SW --> PUB["Poll /version.json and /up until both answer 200 and the SHA matches"]
```

Built and tested with local stand-ins. Not yet run on real accounts.

Limits: a manual run does not wait for `ci`. `first_deploy` helps only when `/version.json` gives no 200, and it skips only the comparison with the live commit. A step that fails before `kamal deploy` changes nothing on the server. A failed deploy can leave its migration applied. A failed public poll does not roll back.

[design.md](design.md) gives the reason for each rule, with public sources.

Status: the workflows, the infrastructure code and the backup scripts pass lint, validation and tests. The whole chain has not yet run on a real server. See [status.md](status.md#what-is-not-verified-yet).
