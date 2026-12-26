# Changelog

Slipway has no version tags yet. Service repos pin a commit SHA. Read this file before you move a pin.

## Unreleased

### Changes that need action

- App names must not end in `-app`, `-owner` or `-backup`. `scripts/app-database.sh` and the rollback workflow refuse such a name. The group role of such an app has the name of a login role of another app.
- `scripts/app-database.sh` sets a `statement_timeout` of 60 seconds and an `idle_in_transaction_session_timeout` of 5 minutes on `<db>_app`. They apply at the next run of the script, to new connections. Change them with `--statement-timeout` and `--idle-in-transaction-timeout`. Pass the same flags on every run, in a password rotation too. A run without them sets the defaults again. `0` turns one off.
- The nightly backup of each app starts up to 30 minutes after 03:00 UTC. The delay comes from the app name. Run a backup by hand with `docker exec -e BACKUP_JITTER_SECONDS=0 <app>-backup /backup.sh`.
- `scripts/pin-slipway.sh` refuses a full SHA that is not a commit on the default branch of the Slipway repo. `--allow-unmerged` skips the check.
- `scripts/pin-slipway.sh` and `scripts/check-pins.sh` need bash 4 or newer, and say so. On macOS, run `brew install bash`.
- The pre-deploy hook template caps the migration container at 512 MB and gives it a writable `/tmp`. Copy the new hook to get both. Raise `migrate_memory` if a migration exits with 137. The `/tmp` is `noexec`.

### Fixed

- `scripts/app-database.sh` did not check that the three URLs name one server. It checks now. A URL without a port counts as port 5432.
- `scripts/app-database.sh` could take the login away from a role of another app. It stops before any change when a role name exists with another purpose. If an interrupted run of the old script left a role that cannot log in, drop that role and run again.
- `scripts/app-database.sh` accepted a query parameter that replaces the host, port, user or database of a URL, such as `&host=`. It refuses those now. Other parameters, such as `connection_limit`, still pass.
- `scripts/pin-slipway.sh` read the wrong repo when `GIT_DIR` was set, as in a git hook.
- `scripts/app-database.sh` keeps the passwords out of the here-document, which bash can write to a temp file.
- The rollback workflow accepted a redirect on `/up`. It needs a 200 now. Its live check stops after five minutes even when every request hangs, and a transfer that fails after the headers no longer counts.
- The backup image workflow took the image digest from a read of the tag after the push. The digest is the one of the local image now, and the registry must agree.
- `tests/pin-slipway.sh` and `tests/backup-restore.sh` run on macOS.

### Added

- CI runs zizmor on the workflows.
- `tests/app-database.sh` tests the name, URL and flag checks of `scripts/app-database.sh` without Docker.
- The service template explains when `max(MIGRATIONS_COLUMN)` gives a wrong answer.
