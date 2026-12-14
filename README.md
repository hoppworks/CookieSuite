# CookieSuite

CookieSuite verwaltet Keksproduktion mit Name, Menge und Produktionsdatum. Die Oberfläche läuft mit Laravel 13 und PHP 8.4 über Apache. PostgreSQL 16 speichert die Einträge. Mailpit nimmt im regulären Betrieb die SMTP-Benachrichtigungen intern an.

## Lokal starten

Du brauchst Docker Engine 28 oder neuer, Docker Compose, Git, curl und OpenSSL. Für die automatisierten Tests kommen Node.js ab 22.12, npm, Bats, jq, ShellCheck und Gitleaks dazu.

Lege die Laufzeitkonfiguration einmalig außerhalb des Checkouts an. Verwende für Änderungen und Neustarts dieselbe Datei, damit App-Schlüssel und Datenbankzugang zum Volume passen.

```bash
mkdir -p "$HOME/.config/cookiecraft"
export COMPOSE_ENV_FILES="$HOME/.config/cookiecraft/local.env"
export COMPOSE_PROJECT_NAME=cookiecraft-local
if [ ! -e "$COMPOSE_ENV_FILES" ]; then
    (
        set -euC
        umask 077
        app_key=$(openssl rand -base64 32)
        database_password=$(openssl rand -hex 24)
        {
            printf 'APP_KEY=base64:%s\nPOSTGRES_PASSWORD=%s\n' "$app_key" "$database_password"
            printf '%s\n' POSTGRES_DB=cookiecraft POSTGRES_USER=cookiecraft \
                ADMIN_MAIL=admin@example.test APP_URL=http://127.0.0.1:8080
        } > "$COMPOSE_ENV_FILES"
    )
fi

docker compose build app
docker compose up -d --wait db mailpit
docker compose run -T --rm --no-deps --pull never app php artisan migrate --force --no-interaction
docker compose up -d --no-deps --no-build --pull never --wait app
./scripts/check-http.sh http://127.0.0.1:8080
```

Die [Oberfläche](http://127.0.0.1:8080) und das [interne Postfach](http://127.0.0.1:8025) sind über Loopback erreichbar. PostgreSQL und SMTP haben keine Host-Ports. Bei belegten Ports ändere `APP_PORT`, `MAILPIT_PORT` und `APP_URL` in der Laufzeitkonfiguration und verwende die passenden Adressen. [Docker-Portfreigaben](https://docs.docker.com/engine/network/port-publishing/)

Für die Demo legst du über **Create New Cookie** einen Zimtstern mit Menge `42` und Datum an. Lade die Liste neu, öffne sie in einer frischen Browsersitzung und prüfe **View**. Suche im Postfach nach **New Cookie Created** und dem Namen des Kekses. Ein zweiter Versuch mit leerer Menge lässt Liste und Postfach unverändert. `docker compose down` stoppt das Projekt bei erhaltenem Datenvolume.

## Prüfen

```bash
npm ci
npx playwright install chromium
./scripts/guardrails.sh
./scripts/test-stack.sh build
./scripts/test-stack.sh feature
./scripts/test-stack.sh browser
COOKIECRAFT_IMAGE=cookiecraft:verification bats --print-output-on-failure tests/infrastructure
```

Die Skripte und Bats-Tests legen eigene Compose-Projekte und Daten an. PHPUnit nutzt eine separate PostgreSQL-Datenbank. Playwright steuert das gebaute App-Image über Loopback an und prüft SMTP separat über Mailpit. Der simulierte SMTP-Ausfall hat eine eigene App und Datenbank. [CI-Workflow](.github/workflows/ci.yml)

## Betrieb und Übergabe

- [Deployment, HTTPS, Updates und Rückweg](docs/operations.md)
- [Backup, Cron und Wiederherstellung](docs/backup.md)

Codex half beim Implementieren und Prüfen der lokalen Betriebsumgebung, beim Paketupgrade, bei den Anwendungstests und bei der Dokumentation. Die Projektanforderungen und Betreiberfreigaben kommen vom Team. Die ergänzenden Test- und Betriebsziele wurden im Auftrag vorgegeben.
