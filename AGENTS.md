# CookieSuite

- Read the current code and exercise the relevant public behavior before editing. Keep the failing check and rerun it after the smallest fix. Record passing baseline behavior as such.
- Run PHP and browser tests through `./scripts/test-stack.sh`. Feature tests use a dedicated PostgreSQL database and the array mailer. Browser tests use the runtime image and an isolated Mailpit. Keep skips, exclusive tests and weakened assertions out.
- Use `./scripts/guardrails.sh` and `bats --print-output-on-failure tests/infrastructure` before sharing a change. Use `git config core.hooksPath .githooks` to enable staged checks with ShellCheck and Gitleaks.
- Keep operator configuration, private notes, backups and private keys outside Git and build images. Use reserved addresses for tests and synthetic test data. Report configuration errors without printing values.
- Keep stack startup, migrations and deployment separate. Follow the operations notes before changes to a running instance or an instance with existing data.
