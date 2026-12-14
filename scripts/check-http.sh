#!/bin/sh
set -eu

base=${1:-}
case "$base" in
    http://?*|https://?*) base=${base%/} ;;
    *) printf 'Usage: %s http[s]://host[:port]\n' "$0" >&2; exit 2 ;;
esac

body=$(mktemp)
trap 'rm -f -- "$body"' EXIT

check() {
    path=$1
    label=$2
    if ! status=$(curl -q --silent --max-time 10 --proto '=http,https' \
            --output "$body" --write-out '%{http_code}' --url "$base$path"); then
        printf '%s: connection or TLS check failed.\n' "$label" >&2
        return 1
    fi
    if [ "$status" != 200 ]; then
        printf '%s: HTTP %s.\n' "$label" "$status" >&2
        return 1
    fi
    if [ "$path" = / ] && ! grep -Fq 'Create New Cookie' "$body"; then
        printf '%s: CookieSuite overview was absent.\n' "$label" >&2
        return 1
    fi
    printf '%s: HTTP 200.\n' "$label"
}

# Laravel's liveness route can succeed while the cookie table is unreadable.
result=0
check /up 'Laravel startup' || result=1
check / 'Cookie overview and database' || result=1
exit "$result"
