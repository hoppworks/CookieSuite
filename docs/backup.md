# PostgreSQL sichern und wiederherstellen

## Backup auf dem Host

Führe die Befehle mit dem Betriebskonto im Arbeitsverzeichnis des laufenden Compose-Projekts aus. Verwende denselben Compose-Projektnamen und dieselbe Laufzeitkonfiguration wie beim Deployment. Bei einer separat abgelegten Konfiguration berücksichtigt Compose den absoluten Dateipfad in `COMPOSE_ENV_FILES`. Das Betriebskonto braucht Zugriff auf den Docker-Daemon. Dieser Zugriff umfasst administrative Rechte. [Compose-Konfiguration](https://docs.docker.com/compose/how-tos/environment-variables/envvars/#compose_env_files), [Docker-Daemon](https://docs.docker.com/engine/security/protect-access/)

Lege `/var/lib/cookiecraft/backups` und `/var/log/cookiecraft` mit Modus `0700` und dem Betriebskonto als Eigentümer an. Verwende das Sicherungsverzeichnis ausschließlich für automatisch erzeugte Archive. Lege manuelle Sicherungen getrennt ab und prüfe einen vorhandenen Bestand vor der Aktivierung der Rotation.

```bash
cd /srv/cookiecraft
docker compose ps db
./ops/backup.sh /var/lib/cookiecraft/backups
./ops/check-backup.sh /var/lib/cookiecraft/backups
```

`backup.sh` verwendet `pg_dump` aus dem laufenden PostgreSQL-Container. Anschließend liest `pg_restore --exit-on-error --file=/dev/null` das vollständige Archiv. Erst dann veröffentlicht das Skript die Datei mit Modus `0600` atomar per Hardlink und rotiert alte Archive. Bei einem Fehler beim Dump, Lesen oder Veröffentlichen bleiben die früheren Archive erhalten. Die Rotation erfasst reguläre, nichtleere Dateien mit Modus `0600` nach dem Muster `cookiecraft-YYYYMMDDThhmmssZ.XXXXXXXX.dump` mit acht alphanumerischen Zeichen am Ende des Namens. `BACKUP_RETENTION_DAYS` ändert die standardmäßige Aufbewahrung von 14 Tagen.

## Cron und Überwachung

Übernimm diese Zeilen in die Crontab des Betriebskontos. Passe Pfade, Projektnamen und bei Bedarf `COMPOSE_ENV_FILES` an. Die Uhrzeiten richten sich nach dem Host. `MAILTO` bleibt leer, damit Cron keine E-Mails versendet.

```cron
SHELL=/bin/bash
PATH=/usr/local/bin:/usr/bin:/bin
MAILTO=""
COMPOSE_PROJECT_NAME=cookiecraft
15 2 * * * umask 077 && ( cd /srv/cookiecraft && ./ops/backup.sh /var/lib/cookiecraft/backups ) >>/var/log/cookiecraft/backup.log 2>&1
30 2 * * * umask 077 && /srv/cookiecraft/ops/check-backup.sh /var/lib/cookiecraft/backups >>/var/log/cookiecraft/backup.log 2>&1
```

Zum Abnehmen des Zeitplans vergleiche zum nächsten Termin den Cron-Dienstlog, den neuen Archiveintrag und die Dateizeit. `check-backup.sh` erwartet ein geschütztes Archiv mit Inhalt aus den letzten 26 Stunden. Wenn es fehlt, liefert das Skript Exit `1`. `BACKUP_MAX_AGE_HOURS` ändert das Zeitfenster. Für die Benachrichtigung kann ein freigegebener externer Beobachter den Exitcode auswerten. Der Frischecheck bewertet Name, Dateirechte, Größe und Alter. Ein Restore belegt den wiederhergestellten Datenstand separat. Bei einem Fehler prüft das Team `/var/log/cookiecraft/backup.log`, den Dienst `db` und den freien Plattenplatz und wiederholt den Dump nach der Behebung. Rotiere den Log mit den übrigen Host-Logs unter Beibehaltung seiner Dateirechte.

Für die Wiederherstellung nach einem Hostverlust braucht das Team eine verschlüsselte Kopie des Dumps an einem freigegebenen Ablageort. Begrenze dort die Zugriffsrechte, bewahre den Schlüssel getrennt auf und prüfe eine Rücksicherung dieser Kopie. Transfers setzen ein freigegebenes Ziel voraus.

## Restore prüfen

Verwende ein vertrauenswürdiges Archiv aus diesem Betrieb. `restore.sh` legt das Ziel mit `template0` neu an. Der Name der aktiven Datenbank oder ein bereits vorhandener Zielname führt vor dem Einspielen zu einem Fehler. Die Wiederherstellung läuft in einer Transaktion. Falls sie scheitert, bleibt die neue Datenbank für die Diagnose bestehen. [PostgreSQL-Restore](https://www.postgresql.org/docs/16/app-pgrestore.html), [PostgreSQL-Datenbankerstellung](https://www.postgresql.org/docs/16/app-createdb.html)

Setze `archive` auf das geprüfte Archiv und verwende für jeden Versuch einen freien Namen. Starte die Prüfung mit der bereits ausgewählten App-Image-Version und lies die Liste an der angezeigten Loopback-Adresse. Mit `DB_DATABASE` wählst du die wiederhergestellte Datenbank für den Prüfcontainer aus.

```bash
restore_database=cookies_restore_check_20261214
./ops/restore.sh "$archive" "$restore_database"
restore_app=$(docker compose run -d --no-deps -p '127.0.0.1::80' -e "DB_DATABASE=$restore_database" app)
docker port "$restore_app" 80/tcp
```

Vergleiche bei der isolierten Übung die Quelle und die Restore-App. In der Quelle stehen Keks A und Keks B. Keks A war zur Sicherung bereits gespeichert und erscheint im wiederhergestellten HTML mit Menge `42` und Produktionsdatum. Keks B entstand erst nach dem Dump. Sein Fehlen in der Restore-App belegt den richtigen Datenbankanschluss. Lege mit isoliertem SMTP zusätzlich Keks C über die Restore-App an. Eine frische Sitzung muss C dort lesen können, während er in der Quelle fehlt. Entferne den Prüfcontainer nach der Abnahme mit `docker rm -f "$restore_app"`. Die gesonderte Datenbank bleibt für die vereinbarte Aufbewahrung und spätere freigegebene Bereinigung erhalten.

Verwende auf dem Zielhost mit Docker 27 die in der [Betriebsdokumentation](operations.md#zielhost-mit-docker-27) beschriebenen Compose-Dateien. Starte die Restore-App zusätzlich mit `compose.host.task.yaml` und ohne `-p`. Prüfe das HTML mit `docker exec "$restore_app" curl -fsS http://127.0.0.1/` innerhalb des Restore-Containers. Der reguläre App-Container bleibt am ursprünglichen Datenbankanschluss.

```bash
bats tests/infrastructure/backup.bats
COOKIECRAFT_IMAGE=cookiecraft:local bats tests/infrastructure/restore-app.bats
```
