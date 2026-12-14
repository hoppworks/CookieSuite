# Betrieb von CookieSuite

## Freigabe und Image

Baue aus einem eingecheckten, geprüften Commit für die Architektur des Zielhosts. Führe für das ausgewählte Image die Browser- und Infrastrukturprüfungen aus. Verwende das Image aus diesem Lauf für die Freigabe. Referenziere ein Registry-Image mit seinem Manifest-Digest. Bei direkter Übertragung per `docker image save` prüft das Team sowohl die SHA-256-Prüfsumme der Archivdatei als auch die Image-ID nach `docker image load`.

```bash
revision=$(git rev-parse HEAD)
image="cookiecraft:$revision"
# Linux/amd64 ist hier ein Beispiel. Prüfe die Zielarchitektur vor dem Build.
docker buildx build --platform linux/amd64 --load \
    --label "org.opencontainers.image.revision=$revision" --tag "$image" .
docker image inspect --format '{{.Id}}' "$image"
```

Vor der Übertragung prüft das Team Commit, Ziel, freigegebenen Transport, ausgehenden Diff und geschwärzten Gitleaks-Befund. Die Image-Buildregeln kopieren nur Anwendungs- und Build-Dateien. Laufzeitkonfiguration, private Notizen, Dumps und Browser-Artefakte gehören in die jeweils geschützte Umgebung. Auf dem Ziel lädt der Betreiber das geprüfte Image und setzt `COOKIECRAFT_IMAGE` auf dessen freigegebene Referenz. [Docker-Image-Archiv](https://docs.docker.com/reference/cli/docker/image/save/)

Der GitHub-Workflow ist das CI-Konzept für den Prüfstand. Veröffentlichung und Datenbankmigration erfordern eine manuelle Freigabe. Das Team protokolliert Commit, Image-Referenz beziehungsweise Archivprüfsumme, Zeitpunkt und Ergebnis der Zielabnahme.

## Start und Update

Verwende einen eigenen Compose-Projektnamen und eine geschützte Laufzeitdatei mit Modus `0600` außerhalb des Checkouts. Setze dort `APP_KEY`, `APP_URL` auf die freigegebene HTTPS-Domain, `POSTGRES_DB`, `POSTGRES_USER`, `POSTGRES_PASSWORD` und `ADMIN_MAIL` für das interne Postfach. Halte den Schlüssel bei Imagewechseln stabil. Behalte das Datenvolume beim Wechsel.

1. Prüfe den bisherigen Zielzustand, bestehende Listener und den Zugriff auf Docker. Sichere die vorhandene Projekt- und Proxy-Konfiguration geschützt. Halte die bisherige Image-ID fest.
2. Sichere bei bestehender Datenbank mit [backup.md](backup.md) und prüfe den Restore in einer separaten Datenbank. Falls eine Migration das alte Image inkompatibel macht, plane das Wartungsfenster und den Umgang mit Änderungen seit dem Dump. Bei Erstinstallation protokolliere die leere Datenbank.
3. Lade und vergleiche das freigegebene Image. Starte `docker compose up -d --wait db mailpit`. Verifiziere die konfigurierte Datenbank im PostgreSQL-Container. Führe `docker compose run -T --rm --no-deps --pull never app php artisan migrate --force --no-interaction` einmalig aus. Starte danach `docker compose up -d --no-deps --no-build --pull never --wait app`.
4. Prüfe `./scripts/check-http.sh http://127.0.0.1:8080` und die öffentliche HTTPS-Abnahme mit dem vereinbarten Zugang. Der Wechsel ist erst nach erfolgreicher Zielprüfung abgeschlossen.

Wenn das neue Image fehlschlägt und beide Images zum aktuellen Schema passen, setze die vorherige Image-Referenz zurück und stelle den vorherigen Proxy-Zustand wieder her. Prüfe die alte App erneut. Wenn die Migration inkompatibel war, halte Schreibzugriffe an, stelle den geprüften Dump in einer getrennten Datenbank wieder her und schalte nach einer Vorprüfung auf das alte Image und diese Datenbank um. Änderungen seit dem Dump brauchen eine eigene Entscheidung des Teams. Bei Erstinstallation kann der Betreiber die Freischaltung zurücknehmen und das Volume zur Untersuchung behalten.

### Zielhost mit Docker 27

Auf diesem Host ergänzt [compose.host.yaml](../compose.host.yaml) die Basisdatei. Dadurch entfallen die Container-Portfreigaben. Nginx erreicht die App auf `172.30.177.2:80`. Mailpit ist vom Host unter `172.30.177.3:8025` erreichbar. Der App-Container vertraut dem Bridge-Gateway `172.30.177.1` für Proxy-Header. Prüfe vor dem Start, dass das Subnetz frei ist. Docker-Versionen vor 28 können Loopback-Freigaben für Rechner im selben Layer-2-Netz erreichbar machen. [Docker-Portfreigaben](https://docs.docker.com/engine/network/port-publishing/)

Setze auf dem Host im Projektverzeichnis `COMPOSE_PROJECT_NAME=cookiecraft`, `COMPOSE_FILE=compose.yaml:compose.host.yaml` und `COMPOSE_ENV_FILES=/var/lib/cookiecraft/runtime.env`. Prüfe das Projekt mit `docker compose config --quiet`. Für Migrationen und einmalige Prüfungen verwende den zusätzlichen Modus mit [compose.host.task.yaml](../compose.host.task.yaml). Das lässt die feste Web-Adresse für den laufenden App-Container frei. Compose 2.29.1 unterstützt bei `run` keinen `--pull`-Schalter. Der Host-Modus setzt die Pull-Richtlinie auf `never` und entfernt die Build-Konfiguration der App.

```bash
docker compose up -d --wait db mailpit
COMPOSE_FILE=compose.yaml:compose.host.yaml:compose.host.task.yaml \
    docker compose run -T --rm --no-deps app php artisan migrate --force --no-interaction
docker compose up -d --no-deps --no-build --wait app
./scripts/check-http.sh http://172.30.177.2
```

Mailpit kann bei Bedarf über einen lokalen SSH-Tunnel zum internen Ziel `172.30.177.3:8025` aufgerufen werden. Der Host-VHost liefert CookieSuite öffentlich per HTTPS und erreicht die App über ihren privaten Port. Der ACME-Webroot liegt auf dem Ziel unter `/var/www/cookiecraft-acme`. Der Certbot-Deploy-Hook prüft die Nginx-Konfiguration und lädt sie nach Erneuerung dieses Zertifikats neu.

Für diese Erstinstallation liegt der Rückweg in `/srv/cookiecraft/rollback-target.sh`. Das Argument `web` nimmt den VHost aus der aktiven Konfiguration. `app` stoppt das Compose-Projekt bei erhaltenem Volume. `backup` nimmt den Projekt-Cronjob aus dem Zeitplan. Der Nachtlauf startet auf dem Ziel um 02:15 Uhr UTC. Backup- und Frischemeldungen liegen in `/var/log/cookiecraft/backup.log`.

## Host-Nginx und TLS

- Prüfe Domain, IPv4, gegebenenfalls IPv6 und erreichbare Listener, bevor du den VHost installierst. Prüfe zuerst, ob bereits ein wirksamer Teamzugang besteht. Für Änderungen an den Netz- und SSH-Regeln gilt die separat freigegebene Abfolge des Betreibers.
- Verwende auf einem Host mit Nginx die [ACME-Vorlage](../ops/nginx/cookiecraft-acme.conf.example) für die Erstausstellung. Ersetze den Beispiel-Hostnamen und lege das Webroot `/var/www/letsencrypt` an. Prüfe die Konfiguration mit `nginx -t` vor dem Reload. Fordere das Zertifikat mit `certbot certonly --webroot -w /var/www/letsencrypt -d "$domain"` an. [Certbot-Webroot](https://eff-certbot.readthedocs.io/en/stable/using.html#webroot)
- Die [TLS-Vorlage](../ops/nginx/cookiecraft-tls.conf.example) erhält Pfad und Query beim HTTP-Redirect sowie die ACME-Challenge für Erneuerungen. Für den öffentlichen Zugriff setze im TLS-VHost `auth_basic off;` in `location /`. Die Schreibfunktionen sind öffentlich erreichbar und verwenden die Laravel-Schreiblimits. Für eine separat freigegebene Team-Demo verwende dort die beiden Basic-Auth-Direktiven. Lege die Passwortdatei mit `htpasswd -B` interaktiv und außerhalb des Projekts an. Setze Leserechte nur für den Nginx-Dienst und die Betreiber. Sichere den aktiven VHost, prüfe die Änderung mit `nginx -t` und lade den Dienst neu. [Nginx Basic Auth](https://nginx.org/en/docs/http/ngx_http_auth_basic_module.html)
- Nginx setzt `X-Forwarded-For` aus seinem tatsächlichen Socket-Peer neu. Ermittle an Apache die unmittelbare Verbindungsadresse des Host-Proxys, die hinter Docker-Weiterleitung die Bridge-Gateway-IP sein kann. Setze genau diese Adresse in `TRUSTED_PROXIES` und stelle den App-Container mit demselben Image neu her. Prüfe die Adresse nach einer Änderung des Compose-Netzes erneut. [Nginx Proxy-Header](https://nginx.org/en/docs/http/ngx_http_proxy_module.html#proxy_set_header)

Prüfe von außen Weiterleitung, unveränderten Pfad, Hostname und Zertifikatskette mit regulärer Zertifikatsprüfung. Die öffentliche HTTPS-Oberfläche liefert HTTP 200 ohne Zugangsdaten. Für eine Team-Demo mit Basic Auth erwartet die anonyme Gegenprobe HTTP 401. Prüfe nach erfolgreichem Seitenaufruf das HTTPS-Formularziel, das Anlegen eines Kekses, Reload, eine frische Sitzung und genau eine Benachrichtigung für `ADMIN_MAIL` im internen Mailpit. Prüfe den Erneuerungstimer und `certbot renew --dry-run` für das Zertifikat. Falls Proxy oder TLS fehlschlagen, stelle den gesicherten VHost wieder her, prüfe die Syntax und lade erst danach erneut. [Certbot-Erneuerung](https://eff-certbot.readthedocs.io/en/stable/using.html#renewing-certificates)

## Host-Firewall

`cookiecraft-firewall.service` ist auf dem Ziel für den Systemstart aktiviert. Seine nftables-Tabelle `inet cookiecraft_input` filtert eingehenden IPv4- und IPv6-Verkehr. Neue TCP-Verbindungen sind auf SSH 22, HTTP 80 und HTTPS 443 begrenzt. Antworten für DHCPv4 auf der Internet-Schnittstelle und der erforderliche IP-Kontrollverkehr bleiben erlaubt. Docker verwaltet seine Weiterleitungsregeln in eigenen Tabellen. Der Compose-Stack veröffentlicht keine Container-Ports.

```bash
systemctl is-enabled cookiecraft-firewall.service
systemctl is-active cookiecraft-firewall.service
sudo nft list table inet cookiecraft_input
```

Die Regeln liegen in `/etc/cookiecraft-firewall.nft`. Der Dienst prüft die Syntax und ersetzt seine eigene Tabelle beim Reload atomar. Halte vor einer Änderung eine SSH-Sitzung offen und aktiviere den vereinbarten zeitgesteuerten Rückweg. Prüfe danach von außen die Schlüsselanmeldung in einer neuen Sitzung, HTTP und HTTPS sowie den internen App-Zugriff. Beende den Rückweg erst nach diesen Gegenproben. [nftables · Atomare Regeländerung](https://wiki.nftables.org/wiki-nftables/index.php/Atomic_rule_replacement)

## Betriebskontrolle

| Prüfung | Ort und Reaktion bei Fehler |
|---|---|
| App-Start und Datenbank | `scripts/check-http.sh` prüft `/up` und die Seite mit PostgreSQL-Zugriff einzeln. Bei grünem Start und fehlerhafter Übersicht prüft das Team DB-Verbindung und Migrationen. |
| Container- und Proxy-Logs | Compose verwendet den Docker-Treiber `local` mit drei Dateien von je 10 MB. Nginx-, Cron- und Certbot-Logs rotiert der Host. Bei Meldung zum Mailtransport bleibt der Eintrag gespeichert und das Team prüft SMTP. |
| Backup und Ausbleiben | Host-Cron führt den Dump täglich aus. Überwache Exitcodes und rufe `ops/check-backup.sh` regelmäßig auf. Das Team prüft bei Bedarf Backup-Log und freien Speicher. [Backup-Betrieb](backup.md#cron-und-überwachung) |
| TLS | Prüfe Timer und Dienststatus sowie die Laufzeit des von der Domain gelieferten Zertifikats. Bei Fehler prüft das Team die Challenge, die Domainauflösung und den Certbot-Dienstlog. |

Die lokale Fehlerinjektion und der Restore laufen in getrennten Testumgebungen. Für ausgehende Benachrichtigungen verwende den freigegebenen internen Überwachungsweg des Teams.
