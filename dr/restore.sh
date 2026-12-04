#!/usr/bin/env bash
# Restauration de orders, chronométrée :
#   1. Terraform recrée la table manquante (vide, mêmes réglages) ;
#   2. rechargement de la dernière sauvegarde (ou celle passée en argument), par lots de 25 en parallèle ;
#   3. redrive de la DLQ : les commandes refusées pendant la panne repartent dans la file.
# La fin de la restauration n'est pas ici : c'est dr/verify.sh qui passe.
set -uo pipefail
export AWS_ENDPOINT_URL="${AWS_ENDPOINT_URL:-http://localhost:4566}" AWS_ACCESS_KEY_ID="${AWS_ACCESS_KEY_ID:-test}" AWS_SECRET_ACCESS_KEY="${AWS_SECRET_ACCESS_KEY:-test}" AWS_DEFAULT_REGION="${AWS_DEFAULT_REGION:-eu-west-3}"
export AWS="${AWS_CMD:-aws --endpoint-url $AWS_ENDPOINT_URL}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SAUV="${1:-$(ls -1t "$ROOT"/dr/backups/orders-*.json.gz | head -1)}"
t0=$(date +%s)
etape() { echo "$(date -u +%FT%TZ) [+$(( $(date +%s) - t0 )) s] $*"; }

etape "début ; sauvegarde utilisée : $(basename "$SAUV") ($(gzip -dc "$SAUV" | jq '.Items | length') commandes)"
terraform -chdir="$ROOT/infra/envs/dev" apply -auto-approve -input=false -no-color | grep -E '^(Plan|Apply complete)' || { etape "ÉCHEC terraform apply"; exit 1; }
$AWS dynamodb wait table-exists --table-name orders
etape "table orders recréée par Terraform"

lots=$(mktemp -d)
gzip -dc "$SAUV" | jq -c '.Items | _nwise(25) | {orders: map({PutRequest: {Item: .}})}' | split -l 1 - "$lots/lot-"
charger() { # rejoue les UnprocessedItems jusqu'à 5 fois
  local f=$1 out u
  for _ in 1 2 3 4 5; do
    out=$($AWS dynamodb batch-write-item --request-items "file://$f" --output json) || { sleep 1; continue; }
    u=$(jq -c '.UnprocessedItems' <<<"$out"); [ "$u" = "{}" ] && return 0
    echo "$u" > "$f"; sleep 1
  done
  echo "lot non chargé : $f" >&2; return 1
}
export -f charger
if ls "$lots"/lot-* | xargs -P 8 -n 1 bash -c 'charger "$0"'; then
  etape "sauvegarde rechargée ($(ls "$lots" | wc -l | tr -d ' ') lots de 25)"
else
  etape "ÉCHEC : des lots n'ont pas été chargés"; exit 1
fi
rm -rf "$lots"

dlq_url=$($AWS sqs get-queue-url --queue-name flashticket-orders-dlq --query QueueUrl --output text)
attr() { $AWS sqs get-queue-attributes --queue-url "$1" --attribute-names "$2" --query "Attributes.$2" --output text; }
n=$(attr "$dlq_url" ApproximateNumberOfMessages)
if [ "$n" -gt 0 ]; then
  dlq_arn=$(attr "$dlq_url" QueueArn)
  file_arn=$(attr "$($AWS sqs get-queue-url --queue-name flashticket-orders --query QueueUrl --output text)" QueueArn)
  $AWS sqs start-message-move-task --source-arn "$dlq_arn" --destination-arn "$file_arn" >/dev/null
  until [ "$($AWS sqs list-message-move-tasks --source-arn "$dlq_arn" --max-results 1 --query 'Results[0].Status' --output text)" = COMPLETED ]; do sleep 2; done
  etape "redrive DLQ -> flashticket-orders : $n messages"
else
  etape "DLQ vide, pas de redrive"
fi
etape "restauration terminée, à vérifier : dr/verify.sh $SAUV"
