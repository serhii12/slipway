# Contributing

Slipway has one maintainer. For now, only people that the maintainer adds as collaborators can open a pull request. GitHub refuses a pull request from anyone else.

## If you are not a collaborator

1. Open an issue for a bug or an idea. Say what you ran, what you expected and what happened.
2. Report a vulnerability in private, as [SECURITY.md](SECURITY.md) describes. Do not open a public issue for it.
3. Fork the repo if you need a change now. Pin your service repos to your fork with `scripts/pin-slipway.sh --repo <owner>/<repo>`.

## If you are a collaborator

1. Open an issue first for a change that alters a workflow input, a module variable or the backup format.
2. Keep each pull request to one change.
3. Sign your commits. The default branch refuses unsigned commits.
4. Run the checks in [AGENTS.md](AGENTS.md) before you push.
5. Pin any new action by full commit SHA with a version comment. Pin any new image by digest.
6. Add a test only when it can find a real defect. Name it by the behavior it proves.
7. Write docs in short sentences with numbered steps.
8. Add a line to [CHANGELOG.md](CHANGELOG.md) when a repo that moves its pin must act.

By contributing, you agree that your contribution is licensed under the Apache License 2.0.
