#!/bin/sh
set -eu

# Print the setting name only. The same guard runs for Apache and one-off commands.
for name in APP_KEY DB_CONNECTION DB_HOST DB_PORT DB_DATABASE DB_USERNAME DB_PASSWORD ADMIN_MAIL; do
    if ! value="$(printenv "$name")" || [ -z "$value" ]; then
        printf 'Missing required runtime setting: %s\n' "$name" >&2
        exit 1
    fi
done

if [ "${1:-}" = apache2-foreground ]; then
    # Cache runtime configuration in this container's writable layer, never in the image.
    su -s /bin/sh -c 'php artisan config:cache --no-ansi --no-interaction' www-data
fi

exec docker-php-entrypoint "$@"
