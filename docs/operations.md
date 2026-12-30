# Day-two operations

- Roll back: run the `rollback` workflow in the service repo on `main`, with the last good SHA and the app name as confirmation. It refuses to cross a migration that can break the old code. The guard is a best-effort reader of common migration forms, not a SQL parser. It can miss a rule and it can refuse a harmless file. The owner decides. It does not read SQL that a `DO` block or a function builds from parts, and it does not see a rule that a domain type carries. A foreign key from a new table can block a delete of the parent row or a change of the referenced key, depending on its actions. `ON DELETE CASCADE` deletes the child rows instead. See [design.md](design.md#schema-changes-ship-in-two-releases).
- Restore a database: [restore.md](restore.md).
- Replace, resize or remove a server: [host-replacement.md](host-replacement.md). Each needs a manual infra run that names the server. A replacement or a delete needs an unlock run first. Change one server at a time.
- Cut off an app's CI, or retire an app: [retire-an-app.md](retire-an-app.md). The backups stay.
- Rotate a secret: [secret-rotation.md](secret-rotation.md).
- Run a backup by hand: `docker exec -e BACKUP_JITTER_SECONDS=0 <app>-backup /backup.sh`. Without the setting, the run first waits for the nightly start delay of that app, up to 30 minutes.
- Upgrade the shared Postgres to a new minor: change the digest in `platform/config/deploy.yml`, then `kamal accessory reboot db -d <server>`. Every app on that server loses its database for the restart. Pick a quiet hour.
- Upgrade Docker on a server: `unattended-upgrades` excludes Docker on purpose so an unattended upgrade does not restart every container. Plan a manual Docker upgrade on a monthly schedule during a quiet hour, after taking a fresh dump of each app and asking the owner.
- Upgrade Slipway: read [CHANGELOG.md](../CHANGELOG.md), then run `scripts/pin-slipway.sh --repo <owner>/<slipway-repo> <full-sha> <repo>` to preview the diff. Run it again with `--write` to apply. It does not update the files that you copied. It moves every pin and checks that the backup image exists. When `gh` is installed, it verifies the backup image provenance and stops if `gh` is not signed in or verification fails.
- After a Kamal upgrade: run `kamal proxy reboot` once per server.

## Diagram: what a named infra run can and cannot do

```mermaid
flowchart TD
  PR["Pull request in the infra repo"] --> PG{"What does the plan guard see?"}
  PG -- "nothing that it refuses" --> OK["Merge. The normal apply runs"]
  PG -- "a step that one input allows" --> WARN["Warning. After the merge, the normal apply fails on purpose"]
  PG -- "anything else" --> NO["Refused. The run fails"]
  WARN --> RUN["Manual run on the default branch, with one input"]
  RUN --> UNL["unlock_server: turn the delete and rebuild protection off"]
  RUN --> RES["resize_server: change the type, or turn the Hetzner backups off"]
  RUN --> REP["replace_server: new server, new disk, new tailnet key"]
  RUN --> DES["destroy_server: delete the server and its disk"]
  REP -- "the old server exists" --> LOCK{"Is its protection off?"}
  DES --> LOCK
  LOCK -- "no" --> FIRST["Refused. Run unlock_server first"]
  LOCK -- "yes" --> ONE
  REP -- "the old server is gone" --> ONE
  UNL --> ONE{"Exactly one such change for that name, and nothing else that the guard refuses?"}
  RES --> ONE
  ONE -- "no" --> NO
  ONE -- "yes, with mode apply" --> APPLY["Apply this plan, with every other merged change in it"]
```

Built and tested with local stand-ins. Not yet run on real accounts.

Limits: `replace_server` needs no pull request first. No input lets a run delete a backup bucket, weaken its lock, delete a volume, rename a server or change its `public_net`, `iso` or `rescue`. A tainted server that is locked needs a [state change by hand](host-replacement.md#a-tainted-server). The guard sees one plan only. It cannot see a change by hand, a laptop apply or the rules of a lock that an earlier plan forgot.

## Diagram: backup, monthly drill and manual restore

```mermaid
flowchart TD
  DB[("platform-db")] -- "nightly, one snapshot" --> BK["Backup container of the app: dump, encrypt, write a receipt"]
  BK --> R2[("R2 bucket of the app, locked for 35 days")]
  DR["Monthly drill: claim the server, start a scratch Postgres"] --> AGE{"Is the newest dump at most 26 hours old, with a name that fits?"}
  R2 --> AGE
  AGE -- "yes" --> CMP{"Restore into the scratch Postgres. Does the receipt match?"}
  AGE -- "no" --> BAD["The drill fails and sends no ping"]
  CMP -- "no" --> BAD
  CMP -- "yes" --> PING["Ping Healthchecks.io"]
  PING --> CLEAN["Remove the scratch Postgres and the claim"]
  BAD --> CLEAN
  R2 --> NEW["Restore by hand, steps 1 to 7: restore a dump into a new database"]
  NEW --> MATCH{"Step 8: does the receipt match?"}
  MATCH -- "no" --> OTHER["Stop. Pick another dump. The live database is unchanged"]
  MATCH -- "yes" --> S9["Step 9: ask the owner, turn Actions off, read the live SHA from the server"]
  S9 --> S10["Step 10: ask the owner, show the 503 page, stop the app"]
  S10 --> S11["Step 11: rename the databases, so the restored one is live"]
  S11 --> S12["Step 12: set the roles and grants with app-database.sh"]
  S12 --> S13["Step 13: turn Actions on, deploy that SHA with first_deploy, end the 503 page"]
  S13 --> S14["Steps 14 to 16: check the release, take a backup, drop the old database after 7 days"]
```

Built and tested with local stand-ins. Not yet run on real accounts.

Limits: the drill never touches `platform-db`, and it proves the newest dump only. It pings before the cleanup, so a green check and a red job can both be true. Then a copy of production can still be on the server. The backup is proven only if the last ping and the line `Drill passed` in the log are from this run, because a check stays green after an older ping. See [design.md](design.md#a-green-check-and-a-red-job-can-both-be-true). A restore loses every write after the dump, and visitors get a 503 from step 10 to step 13. Step 16 needs the OK of the owner too. This is the path for one damaged or missing database. A lost server has [its own path](restore.md#if-the-whole-server-is-gone).
