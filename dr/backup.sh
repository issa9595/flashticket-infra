#!/usr/bin/env bash
# Sauvegarde logique de la table orders : scan complet -> dr/backups/orders-<UTC>.json.gz, copié dans un second dossier.
# Boucle toutes les INTERVAL secondes (60 par défaut, pour un RPO cible de 5 min) ; ONCE=1 pour une seule sauvegarde.
# Pourquoi un scan : LocalStack (édition communautaire) refuse CreateBackup et RestoreTableToPointInTime.
# Sur AWS, la PITR activée dans Terraform remplace ce script (voir dr/PLAN.md).
set -uo pipefail
export AWS_ENDPOINT_URL="${AWS_ENDPOINT_URL:-http://localhost:4566}" AWS_ACCESS_KEY_ID="${AWS_ACCESS_KEY_ID:-test}" AWS_SECRET_ACCESS_KEY="${AWS_SECRET_ACCESS_KEY:-test}" AWS_DEFAULT_REGION="${AWS_DEFAULT_REGION:-eu-west-3}"
AWS="${AWS_CMD:-aws --endpoint-url $AWS_ENDPOINT_URL}"
DIR="$(cd "$(dirname "$0")" && pwd)/backups"
COPIE="${DR_COPY_DIR:-$HOME/flashticket-dr-copies}"   # 2e copie, sur un autre disque en vrai (règle 3-2-1)
INTERVAL="${INTERVAL:-60}" GARDER="${GARDER:-60}"
mkdir -p "$DIR" "$COPIE"

sauvegarder() {
  local debut ts tmp n
  debut=$(date +%s); ts=$(date -u +%Y%m%dT%H%M%SZ); tmp="$DIR/.orders-$ts.json"
  if ! $AWS dynamodb scan --table-name orders --output json > "$tmp" 2>"$tmp.err"; then
    echo "$(date -u +%FT%TZ) ÉCHEC sauvegarde : $(tail -1 "$tmp.err")"; rm -f "$tmp" "$tmp.err"; return 1
  fi
  n=$(jq '.Items | length' "$tmp")
  gzip -c "$tmp" > "$DIR/orders-$ts.json.gz" && cp "$DIR/orders-$ts.json.gz" "$COPIE/"
  rm -f "$tmp" "$tmp.err"
  # garder les GARDER dernières sauvegardes (1 h à 60 s)
  ls -1t "$DIR"/orders-*.json.gz | tail -n +"$((GARDER + 1))" | xargs rm -f
  echo "$(date -u +%FT%TZ) sauvegarde orders-$ts.json.gz : $n commandes, $(( $(date +%s) - debut )) s"
}

if [ "${ONCE:-0}" = 1 ]; then sauvegarder; exit; fi
while true; do sauvegarder; sleep "$INTERVAL"; done
