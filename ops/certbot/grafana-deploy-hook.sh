#!/usr/bin/env bash
set -euo pipefail

lineage=/etc/letsencrypt/live/grafana.cookiecraft.bizfactory.tech
[[ "${RENEWED_LINEAGE:-}" == "$lineage" ]] || exit 0

/snap/bin/microk8s kubectl -n cookiecraft-monitoring create secret tls grafana-tls \
    --cert="$lineage/fullchain.pem" --key="$lineage/privkey.pem" --dry-run=client -o yaml |
    /snap/bin/microk8s kubectl apply --server-side --field-manager=cookiecraft-grafana-tls -f -
