#!/usr/bin/env bash
# Rôle injecteur (formateur) : attend un délai tiré au hasard, puis supprime la table orders.
# Le délai reste inconnu des opérateurs ; seule l'heure d'injection est notée, pour la chronologie.
set -uo pipefail
export AWS_ENDPOINT_URL="${AWS_ENDPOINT_URL:-http://localhost:4566}" AWS_ACCESS_KEY_ID="${AWS_ACCESS_KEY_ID:-test}" AWS_SECRET_ACCESS_KEY="${AWS_SECRET_ACCESS_KEY:-test}" AWS_DEFAULT_REGION="${AWS_DEFAULT_REGION:-eu-west-3}"
AWS="${AWS_CMD:-aws --endpoint-url $AWS_ENDPOINT_URL}"
sleep "${DELAI:-$((60 + RANDOM % 60))}"
n=$($AWS dynamodb describe-table --table-name orders --query Table.ItemCount --output text)
$AWS dynamodb delete-table --table-name orders >/dev/null && echo "$(date -u +%FT%TZ) INJECTION : table orders supprimée ($n lignes)"
