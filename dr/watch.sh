#!/usr/bin/env bash
# Détection pendant le game day : une commande témoin de bout en bout toutes les 10 s (create-order -> file ->
# process-order -> orders), plus la profondeur de la DLQ. Deux témoins perdus de suite : ALERTE.
# La sonde du jour 3 ne voit que le 202 de create-order : elle reste verte quand le traitement est cassé.
set -uo pipefail
export AWS_ENDPOINT_URL="${AWS_ENDPOINT_URL:-http://localhost:4566}" AWS_ACCESS_KEY_ID="${AWS_ACCESS_KEY_ID:-test}" AWS_SECRET_ACCESS_KEY="${AWS_SECRET_ACCESS_KEY:-test}" AWS_DEFAULT_REGION="${AWS_DEFAULT_REGION:-eu-west-3}"
AWS="${AWS_CMD:-aws --endpoint-url $AWS_ENDPOINT_URL}"
URL="${FUNCTION_URL:-$($AWS lambda list-function-url-configs --function-name create-order --query 'FunctionUrlConfigs[0].FunctionUrl' --output text)}"
DLQ=$($AWS sqs get-queue-url --queue-name flashticket-orders-dlq --query QueueUrl --output text)
DELAI="${DELAI:-20}" ko=0

while true; do
  t=$(date -u +%FT%TZ)
  id=$(curl -s -m 5 -X POST -H 'content-type: application/json' -H "Idempotency-Key: temoin-$(date +%s%N)" \
    -d '{"eventId":"temoin","seats":1,"email":"temoin@flashticket.local"}' "$URL" | jq -r '.orderId // empty' 2>/dev/null)
  vu=0
  for _ in $(seq 1 "$DELAI"); do
    [ -n "$id" ] && $AWS dynamodb get-item --table-name orders --key "{\"orderId\":{\"S\":\"$id\"}}" --query Item.orderId.S --output text 2>/dev/null | grep -q "$id" && { vu=1; break; }
    sleep 1
  done
  dlq=$($AWS sqs get-queue-attributes --queue-url "$DLQ" --attribute-names ApproximateNumberOfMessages --query Attributes.ApproximateNumberOfMessages --output text)
  if [ $vu = 1 ]; then ko=0; etat=OK; else ko=$((ko + 1)); etat=KO; fi
  [ $ko -ge 2 ] && etat="KO ALERTE (témoin perdu $ko fois de suite)"
  echo "$t témoin ${id:-sans-orderId} $etat dlq=$dlq"
  sleep 5
done
