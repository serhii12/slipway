## What changed and why

<!-- Keep each pull request to one change. Link the issue: Closes #123 -->

## Evidence

- **Declared:** <!-- Code and config changes, with file and line -->
- **Observed:** <!-- Commands and checks you ran now, with UTC time -->
- **Unknown:** <!-- What could not be tested, including any real-account behavior -->

## What I did not check

<!-- Say plainly what you did not run or verify. -->

## Checks

- [ ] Commits are signed and contain no secrets, real account IDs, or personal values
- [ ] Relevant checks from `AGENTS.md` pass

Only if it fits. Delete the rest:

- [ ] Workflow input, module variable, or backup format changed: linked to an issue discussed first
- [ ] Trust rule changed: uses immutable `OWNER@OWNER_ID/REPO@REPO_ID` with no wildcard and one repo per app
- [ ] Plan guard changed: `tests/plan-guard.sh` covers the change and any new forgotten type states why
- [ ] Pin moved: release is at least 7 days old, uses full commit SHA or image digest, and `scripts/check-pins.sh` passes
- [ ] Adopters must act when moving their pin: `CHANGELOG.md` explains how
