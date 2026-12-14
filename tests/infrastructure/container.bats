#!/usr/bin/env bats

setup() {
    root="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    compose=(docker compose --env-file /dev/null --project-name "cookiecraft-container-$$-${BATS_TEST_NUMBER}" -f "$root/compose.yaml")
    APP_KEY="base64:$(openssl rand -base64 32)"
    POSTGRES_PASSWORD="$(openssl rand -hex 16)"
    export APP_KEY POSTGRES_PASSWORD
    export APP_URL=http://127.0.0.1:8080 APP_PORT=0 MAILPIT_PORT=0
    export POSTGRES_DB=cookiecraft_container_test POSTGRES_USER=container_test
    export ADMIN_MAIL=admin@example.test MAIL_FROM_ADDRESS=cookies@example.test
}

teardown() {
    if [[ ${started:-} == yes ]]; then
        "${compose[@]}" down --volumes
    fi
    if [[ -n ${built_image:-} ]]; then
        docker image rm "$built_image"
    fi
}

http_status() {
    curl --silent --show-error --max-time 10 --output /dev/null --write-out '%{http_code}' "$@"
}

@test "The Compose test fixture keeps mail addresses reserved" {
    local config
    config=$("${compose[@]}" config --format json)
    jq -e '
        .services.app.environment as $mail |
        $mail.ADMIN_MAIL == "admin@example.test" and $mail.MAIL_FROM_ADDRESS == "cookies@example.test"
    ' >/dev/null <<<"$config"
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

@test "The public webroot serves a cookie after both containers are replaced" {
    if [[ -z ${COOKIECRAFT_IMAGE:-} ]]; then
        export COOKIECRAFT_IMAGE="cookiecraft:container-check-$$-${BATS_TEST_NUMBER}"
        run "${compose[@]}" build app
        [ "$status" -eq 0 ]
        built_image="$COOKIECRAFT_IMAGE"
    fi

    started=yes
    run "${compose[@]}" up -d --wait --wait-timeout 60 db mailpit
    [ "$status" -eq 0 ]
    run "${compose[@]}" up -d --no-deps --no-build --pull never --wait --wait-timeout 30 app
    [ "$status" -eq 0 ]
    app_before="$("${compose[@]}" ps -q app)"
    db_before="$("${compose[@]}" ps -q db)"
    app_url="http://$("${compose[@]}" port app 80)"

    # A running Laravel process is observable before the schema is ready.
    run http_status "$app_url/up"
    [ "$output" = 200 ]
    run http_status "$app_url/"
    [ "$output" = 500 ]

    # Confirm the target database before running migrations in this test project.
    # shellcheck disable=SC2016
    run "${compose[@]}" exec -T db sh -c 'psql -v ON_ERROR_STOP=1 -At --username "$POSTGRES_USER" --dbname "$POSTGRES_DB" --command "SELECT current_database()"'
    [ "$status" -eq 0 ]
    [ "$output" = "$POSTGRES_DB" ]
    run "${compose[@]}" run -T --rm --no-deps --pull never app php artisan migrate --force --no-interaction
    [ "$status" -eq 0 ]
    run http_status "$app_url/composer.json"
    [ "$output" = 404 ]

    # Use the same CSRF-protected form as the browser and read back without its session.
    cookie_jar="$BATS_TEST_TMPDIR/cookies"
    form="$(curl --fail --silent --show-error --max-time 10 --cookie-jar "$cookie_jar" "$app_url/cookies/create")"
    csrf="$(sed -n 's/.*name="_token" value="\([^"]*\)".*/\1/p' <<<"$form")"
    [ -n "$csrf" ]
    name="Zimtstern persist $$"
    run http_status --cookie "$cookie_jar" --data-urlencode "_token=$csrf" \
        --data-urlencode "name=$name" --data-urlencode quantity=42 \
        --data-urlencode production_date=2026-12-14 "$app_url/cookies"
    [ "$output" = 302 ]
    page="$(curl --fail --silent --show-error --max-time 10 "$app_url/")"
    [[ $page == *"<td>$name</td>"* ]]

    run "${compose[@]}" up -d --force-recreate --wait --wait-timeout 60 db mailpit
    [ "$status" -eq 0 ]
    run "${compose[@]}" up -d --no-deps --no-build --pull never --force-recreate --wait --wait-timeout 30 app
    [ "$status" -eq 0 ]
    [ "$app_before" != "$("${compose[@]}" ps -q app)" ]
    [ "$db_before" != "$("${compose[@]}" ps -q db)" ]
    app_url="http://$("${compose[@]}" port app 80)"
    page="$(curl --fail --silent --show-error --max-time 10 "$app_url/")"
    [[ $page == *"<td>$name</td>"* && $page == *'<td>42</td>'* && $page == *'<td>2026-12-14</td>'* ]]
}

@test "The test profiles keep PHPUnit and the failing SMTP app off the browser database" {
    run "${compose[@]}" -f "$root/compose.test.yaml" --profile phpunit --profile smtp-failure config --format json
    [ "$status" -eq 0 ]
    jq -e '
        .services as $services |
        $services.phpunit.environment as $phpunit |
        $services["app-smtp-failure"].environment as $failure |
        $phpunit.APP_ENV == "testing" and
        $phpunit.DB_HOST == "db-phpunit" and
        $phpunit.DB_DATABASE == $services["db-phpunit"].environment.POSTGRES_DB and
        ($phpunit.DB_DATABASE | endswith("_test")) and
        $phpunit.MAIL_MAILER == "array" and
        $failure.DB_HOST == "db-smtp-failure" and
        $failure.DB_DATABASE == $services["db-smtp-failure"].environment.POSTGRES_DB and
        ($failure.DB_DATABASE | endswith("_test")) and
        $failure.DB_DATABASE != $phpunit.DB_DATABASE and
        $failure.MAIL_HOST == "127.0.0.1" and $failure.MAIL_PORT == "1" and
        $services["app-smtp-failure"].image == $services.app.image
    ' >/dev/null <<<"$output"
}

@test "The Docker context excludes repository metadata, runtime settings and private files" {
    context="$BATS_TEST_TMPDIR/project"
    visible="$BATS_TEST_TMPDIR/visible"
    mkdir -p "$context/.git" "$context/app" "$context/storage/logs"
    cp "$root/.dockerignore" "$context/.dockerignore"
    touch "$context/app/Example.php" "$context/.git/probe" "$context/.env.probe" \
        "$context/app/context-probe.pem" "$context/storage/logs/probe.log" "$context/private-plan.md"
    printf 'FROM scratch\nCOPY . /snapshot/\n' > "$BATS_TEST_TMPDIR/probe.Dockerfile"

    run docker build --file "$BATS_TEST_TMPDIR/probe.Dockerfile" --output "type=local,dest=$visible" "$context"
    [ "$status" -eq 0 ]
    [ -f "$visible/snapshot/app/Example.php" ]
    [ ! -e "$visible/snapshot/.git" ]
    [ ! -e "$visible/snapshot/.env.probe" ]
    [ ! -e "$visible/snapshot/app/context-probe.pem" ]
    [ ! -e "$visible/snapshot/storage/logs/probe.log" ]
    [ ! -e "$visible/snapshot/private-plan.md" ]
}

@test "The runtime guard names a missing key, database password or administrator without printing values" {
    export DB_CONNECTION=pgsql DB_HOST=db DB_PORT=5432
    export DB_DATABASE="$POSTGRES_DB" DB_USERNAME="$POSTGRES_USER" DB_PASSWORD="$POSTGRES_PASSWORD"

    run env -u APP_KEY "$root/docker/entrypoint.sh" true
    [ "$status" -eq 1 ]
    [ "$output" = 'Missing required runtime setting: APP_KEY' ]
    run env -u DB_PASSWORD "$root/docker/entrypoint.sh" true
    [ "$status" -eq 1 ]
    [ "$output" = 'Missing required runtime setting: DB_PASSWORD' ]
    run env -u ADMIN_MAIL "$root/docker/entrypoint.sh" true
    [ "$status" -eq 1 ]
    [ "$output" = 'Missing required runtime setting: ADMIN_MAIL' ]
}

@test "The host overlay leaves app and inbox reachable only on the private bridge" {
    run "${compose[@]}" -f "$root/compose.host.yaml" config --format json
    [ "$status" -eq 0 ]
    jq -e '
        .services | all(.[]; (.ports // [] | length) == 0)
    ' >/dev/null <<<"$output"
    jq -e '
        .services.app as $app | .services.mailpit as $mailpit |
        ($app.networks | keys == ["default", "web"]) and
        ($mailpit.networks | keys == ["web"]) and
        $app.build == null and $app.pull_policy == "never" and
        $app.networks.web.ipv4_address == "172.30.177.2" and
        $mailpit.networks.web.ipv4_address == "172.30.177.3" and
        $app.environment.TRUSTED_PROXIES == "172.30.177.1" and
        .networks.default.internal == true and .networks.web.internal == true and
        .networks.web.ipam.config == [{subnet: "172.30.177.0/29", gateway: "172.30.177.1"}]
    ' >/dev/null <<<"$output"
}

@test "A host one-off task joins only the database network" {
    run "${compose[@]}" -f "$root/compose.host.yaml" -f "$root/compose.host.task.yaml" config --format json
    [ "$status" -eq 0 ]
    jq -e '
        .services.app as $app |
        ($app.networks | keys == ["default"]) and
        ($app.ports // [] | length == 0) and
        $app.environment.DB_HOST == "db" and .networks.default.internal == true
    ' >/dev/null <<<"$output"
}
