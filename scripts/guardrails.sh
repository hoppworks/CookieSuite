#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."

if ! awk '
    /^ADMIN_MAIL=/ {
        entries++
        populated = populated || $0 != "ADMIN_MAIL="
    }
    END { exit entries != 1 || populated }
' .env.example; then
    printf 'The checked-in configuration template must leave ADMIN_MAIL empty.\n' >&2
    exit 1
fi

# ShellCheck reports the first offending owned script.
git ls-files -z --cached --others --exclude-standard | while IFS= read -r -d '' path; do
    case "$path" in
        *.bats) shellcheck --shell=bash -- "$path" ;;
        *.sh|.githooks/pre-commit) shellcheck -- "$path" ;;
    esac
done

if command -v gitleaks >/dev/null 2>&1; then
    gitleaks git --redact
else
    docker run --rm --user "$(id -u):$(id -g)" --volume "$PWD:/repo:ro" \
        ghcr.io/gitleaks/gitleaks:v8.30.1 git /repo --redact
fi

docker run --rm --workdir /app \
    --mount "type=bind,src=$PWD/composer.json,dst=/app/composer.json,readonly" \
    --mount "type=bind,src=$PWD/composer.lock,dst=/app/composer.lock,readonly" \
    composer:2 composer audit --locked
npm audit
