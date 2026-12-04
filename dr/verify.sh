#!/usr/bin/env bash
# Critère de fin de la restauration : ce test passe.
#   1. chaque commande de la sauvegarde est dans orders (comparaison des orderId, pas seulement du nombre) ;
#   2. make smoke (sans le test DLQ de 4 min) : API, traitement de bout en bout, idempotence.
set -uo pipefail
export AWS_ENDPOINT_URL="${AWS_ENDPOINT_URL:-http://localhost:4566}" AWS_ACCESS_KEY_ID="${AWS_ACCESS_KEY_ID:-test}" AWS_SECRET_ACCESS_KEY="${AWS_SECRET_ACCESS_KEY:-test}" AWS_DEFAULT_REGION="${AWS_DEFAULT_REGION:-eu-west-3}"
AWS="${AWS_CMD:-aws --endpoint-url $AWS_ENDPOINT_URL}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SAUV="${1:-$(ls -1t "$ROOT"/dr/backups/orders-*.json.gz | head -1)}"
tmp=$(mktemp -d); fail=0

gzip -dc "$SAUV" | jq -r '.Items[].orderId.S' | sort > "$tmp/sauvegarde"
$AWS dynamodb scan --table-name orders --projection-expression orderId --output json | jq -r '.Items[].orderId.S' | sort > "$tmp/table"
manquantes=$(comm -23 "$tmp/sauvegarde" "$tmp/table" | wc -l | tr -d ' ')
echo "== Restauration : $(wc -l < "$tmp/sauvegarde" | tr -d ' ') commandes dans la sauvegarde, $(wc -l < "$tmp/table" | tr -d ' ') dans orders"
if [ "$manquantes" = 0 ]; then echo "  [OK] toutes les commandes de la sauvegarde sont présentes"
else echo "  [KO] $manquantes commandes de la sauvegarde absentes"; fail=1; fi
rm -rf "$tmp"

SMOKE_DLQ=0 bash "$ROOT/scripts/smoke.sh" || fail=1
echo "$(date -u +%FT%TZ) verify : $([ $fail = 0 ] && echo VERT || echo ROUGE)"
exit $fail
