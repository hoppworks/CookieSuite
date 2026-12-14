#!/usr/bin/env bats

setup_file() {
    nginx_repo_root="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    export nginx_repo_root
    export nginx_image=nginx:1.30.9-alpine3.24
    export nginx_test_host=cookiecraft.example.test
    export nginx_test_ca="$BATS_FILE_TMPDIR/ca.pem"
    export nginx_test_live="$BATS_FILE_TMPDIR/live"

    local certificate="$nginx_test_live/$nginx_test_host"
    mkdir -p "$certificate"
    (
        umask 077
        openssl req -x509 -newkey rsa:2048 -nodes -days 1 -sha256 \
            -subj '/CN=CookieCraft disposable test CA' -addext 'basicConstraints=critical,CA:TRUE' \
            -keyout "$BATS_FILE_TMPDIR/ca.key" -out "$nginx_test_ca"
        openssl req -new -newkey rsa:2048 -nodes -subj "/CN=$nginx_test_host" \
            -keyout "$certificate/privkey.pem" -out "$BATS_FILE_TMPDIR/site.csr"
        cat > "$BATS_FILE_TMPDIR/site-extensions.cnf" <<EOF_EXTENSIONS
subjectAltName=DNS:$nginx_test_host
basicConstraints=critical,CA:FALSE
extendedKeyUsage=serverAuth
EOF_EXTENSIONS
        openssl x509 -req -days 1 -sha256 -CA "$nginx_test_ca" -CAkey "$BATS_FILE_TMPDIR/ca.key" \
            -set_serial 1 -in "$BATS_FILE_TMPDIR/site.csr" -out "$certificate/fullchain.pem" \
            -extfile "$BATS_FILE_TMPDIR/site-extensions.cnf"
    )
}

setup() {
    nginx_test_name="cookiecraft-nginx-${BATS_RUN_TMPDIR##*/}-${BATS_TEST_NUMBER}"
    nginx_test_sites="$BATS_TEST_TMPDIR/sites"
    nginx_test_webroot="$BATS_TEST_TMPDIR/acme"
    mkdir -p "$nginx_test_sites" "$nginx_test_webroot/.well-known/acme-challenge"
    # The Nginx worker must be able to read a public token in the disposable webroot.
    chmod 755 "$nginx_test_webroot" "$nginx_test_webroot/.well-known" "$nginx_test_webroot/.well-known/acme-challenge"
    printf '%s\n' 'cookiecraft-testing-token' > "$nginx_test_webroot/.well-known/acme-challenge/check"
    chmod 644 "$nginx_test_webroot/.well-known/acme-challenge/check"
}

teardown() {
    if docker container inspect "$nginx_test_name" >/dev/null 2>&1; then
        docker rm -f "$nginx_test_name" >/dev/null
    fi
}

start_nginx() {
    cp "$nginx_repo_root/ops/nginx/cookiecraft-$1.conf.example" "$nginx_test_sites/site.conf"

    # The test-only loopback backend exposes the headers actually sent by the host template.
    cat > "$nginx_test_sites/backend.conf" <<'EOF_BACKEND'
server {
    listen 127.0.0.1:8080;
    access_log off;

    location = /cookies/create {
        default_type text/html;
        add_header X-Test-Client-IP $http_x_forwarded_for always;
        add_header X-Test-Client-Host $http_x_forwarded_host always;
        add_header X-Test-Forwarded $http_forwarded always;
        return 200 "<form action=\"$http_x_forwarded_proto://$http_host/cookies\" method=\"post\"></form>";
    }

    location / { return 404; }
}
EOF_BACKEND

    local -a mounts=(
        --mount "type=bind,source=$nginx_test_sites,target=/etc/nginx/conf.d,readonly"
        --mount "type=bind,source=$nginx_test_webroot,target=/var/www/letsencrypt,readonly"
        --mount "type=bind,source=$nginx_test_live,target=/etc/letsencrypt/live,readonly"
    )
    docker run --rm --entrypoint nginx "${mounts[@]}" "$nginx_image" -t
    docker run --rm -d --name "$nginx_test_name" --entrypoint nginx "${mounts[@]}" \
        -p 127.0.0.1::80 -p 127.0.0.1::443 "$nginx_image" -g 'daemon off;' >/dev/null
    local http_binding https_binding
    http_binding=$(docker port "$nginx_test_name" 80/tcp)
    https_binding=$(docker port "$nginx_test_name" 443/tcp)
    [[ "$http_binding" == 127.0.0.1:* && "$https_binding" == 127.0.0.1:* ]]
    nginx_http_port=${http_binding##*:}
    nginx_https_port=${https_binding##*:}
    site_request --retry 4 --retry-connrefused --retry-delay 1 --output /dev/null "http://$nginx_test_host/"
}

site_request() {
    # Keep the canonical Host, SNI and verification even when Docker chooses unused host ports.
    curl --silent --show-error --noproxy '*' --max-time 7 --cacert "$nginx_test_ca" \
        --connect-to "$nginx_test_host:80:127.0.0.1:$nginx_http_port" \
        --connect-to "$nginx_test_host:443:127.0.0.1:$nginx_https_port" "$@"
}

response_header() {
    awk -v header="$1" 'tolower($1) == tolower(header) ":" { sub(/\r$/, ""); sub(/^[^:]*:[ \t]*/, ""); print }' "$2"
}

@test 'HTTP bootstrap serves a challenge token and keeps the application closed' {
    start_nginx acme

    run site_request --fail "http://$nginx_test_host/.well-known/acme-challenge/check"
    [ "$status" -eq 0 ]
    [ "$output" = cookiecraft-testing-token ]
    run site_request --output /dev/null --write-out '%{http_code}' "http://$nginx_test_host/.well-known/acme-challenge/missing"
    [ "$output" = 404 ]
    run site_request --output /dev/null --write-out '%{http_code}' "http://$nginx_test_host/cookies/create"
    [ "$output" = 404 ]
}

@test 'HTTP redirects to the configured HTTPS host with the original path and query while ACME remains reachable' {
    start_nginx tls

    local headers="$BATS_TEST_TMPDIR/redirect-headers" path='/cookies/create?item=Zimtstern%20und%20Kakao&next=%2Fcookies%2F42'
    run site_request --path-as-is --header 'Host: forged.example.test' --dump-header "$headers" \
        --output /dev/null --write-out '%{http_code}' "http://$nginx_test_host$path"
    [ "$status" -eq 0 ]
    [ "$output" = 308 ]
    [ "$(response_header Location "$headers")" = "https://$nginx_test_host$path" ]
    run site_request --fail "http://$nginx_test_host/.well-known/acme-challenge/check"
    [ "$status" -eq 0 ]
    [ "$output" = cookiecraft-testing-token ]
}

@test 'HTTPS validates the hostname and forwards the original scheme and observed client IP' {
    start_nginx tls

    local headers="$BATS_TEST_TMPDIR/tls-headers" path='/cookies/create?probe=forwarded'
    run site_request --fail --dump-header "$headers" --header 'X-Forwarded-For: 192.0.2.19' \
        --header 'X-Forwarded-Host: forged.example.test' --header 'X-Forwarded-Proto: http' \
        --header 'Forwarded: for=192.0.2.19;proto=http;host=forged.example.test' "https://$nginx_test_host$path"
    [ "$status" -eq 0 ]
    [ "$output" = "<form action=\"https://$nginx_test_host/cookies\" method=\"post\"></form>" ]
    local observed_ip
    observed_ip=$(docker logs "$nginx_test_name" 2>&1 | awk -v path="$path" 'index($0, "GET " path " HTTP/") { print $1 }')
    [ -n "$observed_ip" ]
    [ "$(response_header X-Test-Client-IP "$headers")" = "$observed_ip" ]
    [ "$(response_header X-Test-Client-Host "$headers")" = "$nginx_test_host" ]
    [ -z "$(response_header X-Test-Forwarded "$headers")" ]

    run site_request --connect-to "wrong.example.test:443:127.0.0.1:$nginx_https_port" "https://wrong.example.test/"
    [ "$status" -eq 60 ]
    run site_request --output /dev/null --write-out '%{http_code}' "https://$nginx_test_host/mailpit/"
    [ "$output" = 404 ]
}
