#!/usr/bin/env bats

setup() {
    root="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    compose=(docker compose --env-file /dev/null --project-name "cookiecraft-container-$$" -f "$root/compose.yaml")
    export APP_KEY="base64:$(openssl rand -base64 32)"
    export APP_URL=http://127.0.0.1:8080 APP_PORT=0 MAILPIT_PORT=0
    export POSTGRES_DB=cookiecraft_container_test POSTGRES_USER=container_test
    export POSTGRES_PASSWORD="$(openssl rand -hex 16)"
    export ADMIN_MAIL=admin@example.test
}

@test "Compose publishes only the loopback web and inbox ports and persists PostgreSQL" {
    run "${compose[@]}" config --format json
    [ "$status" -eq 0 ]
    jq -e '
        .services.app.ports | length == 1 and .[0].host_ip == "127.0.0.1" and .[0].target == 80
    ' >/dev/null <<<"$output"
    jq -e '
        .services.mailpit.ports | length == 1 and .[0].host_ip == "127.0.0.1" and .[0].target == 8025
    ' >/dev/null <<<"$output"
    jq -e '
        .services.db as $db | ($db.ports // [] | length == 0) and
        any($db.volumes[]; .type == "volume" and .target == "/var/lib/postgresql/data") and
        .services.app.depends_on.db.condition == "service_healthy" and
        .services.app.environment.MAIL_HOST == "mailpit" and
        .services.app.environment.APP_DEBUG == "false" and
        .networks.default.internal == true
    ' >/dev/null <<<"$output"
}
