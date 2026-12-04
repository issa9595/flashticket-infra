#!/usr/bin/env bash
# Mesure du RPO après le game day, une fois la file vidée :
#   commandes acceptées (journal « commande acceptée » de create-order depuis DEPUIS) absentes de orders = données perdues.
# Usage : dr/rpo.sh <DEPUIS, ISO UTC> <INJECTION, ISO UTC> [sauvegarde utilisée]
set -uo pipefail
export AWS_ENDPOINT_URL="${AWS_ENDPOINT_URL:-http://localhost:4566}" AWS_ACCESS_KEY_ID="${AWS_ACCESS_KEY_ID:-test}" AWS_SECRET_ACCESS_KEY="${AWS_SECRET_ACCESS_KEY:-test}" AWS_DEFAULT_REGION="${AWS_DEFAULT_REGION:-eu-west-3}"
AWS="${AWS_CMD:-aws --endpoint-url $AWS_ENDPOINT_URL}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEPUIS=$1 INJECTION=$2
SAUV="${3:-$(ls -1t "$ROOT"/dr/backups/orders-*.json.gz | head -1)}"
epoch() { date -j -u -f %Y-%m-%dT%H:%M:%SZ "$1" +%s 2>/dev/null || date -u -d "$1" +%s; }
tmp=$(mktemp -d)
# journaux Node : « horodatage<TAB>requestId<TAB>INFO<TAB>{json} » ; on lit le JSON à partir de la première accolade
JSON='def ligne: (index("{")) as $i | if $i then (.[$i:] | try fromjson catch {}) else {} end; '

q=$($AWS sqs get-queue-url --queue-name flashticket-orders --query QueueUrl --output text)
until [ "$($AWS sqs get-queue-attributes --queue-url "$q" --attribute-names ApproximateNumberOfMessages ApproximateNumberOfMessagesNotVisible \
  --query 'Attributes.[ApproximateNumberOfMessages, ApproximateNumberOfMessagesNotVisible]' --output text | awk '{print $1 + $2}')" = 0 ]; do sleep 5; done
echo "File vidée."

$AWS logs filter-log-events --log-group-name /aws/lambda/create-order --start-time "$(( $(epoch "$DEPUIS") * 1000 ))" --output json \
  | jq -r "$JSON"'.events[] | (.message | ligne) | select(.msg == "commande acceptée") | "\(.correlationId) \(.orderId)"' | sort -u > "$tmp/acc"
# doublons volontaires (même Idempotency-Key, ex. make smoke) : acceptés, mais ignorés à juste titre par process-order
$AWS logs filter-log-events --log-group-name /aws/lambda/process-order --start-time "$(( $(epoch "$DEPUIS") * 1000 ))" --output json \
  | jq -r "$JSON"'.events[] | (.message | ligne) | select(.msg == "doublon ignoré") | "\(.idempotencyKey) \(.correlationId)"' | sort -u > "$tmp/doublons_cle"
# ... mais seulement si une commande portant cette clé est bien dans orders : sinon la clé DONE (table idempotency intacte)
# masque une commande effacée avec la table, qui est donc perdue.
$AWS dynamodb scan --table-name orders --projection-expression idempotencyKey --output json | jq -r '.Items[].idempotencyKey.S' | sort -u > "$tmp/cles_table"
join "$tmp/doublons_cle" "$tmp/cles_table" | awk '{print $2}' | sort -u > "$tmp/doublons"
join -v1 "$tmp/doublons_cle" "$tmp/cles_table" | awk '{print $2}' | sort -u > "$tmp/masquees"
join -v1 "$tmp/acc" "$tmp/doublons" | awk '{print $2}' | sort > "$tmp/acceptees"
$AWS dynamodb scan --table-name orders --projection-expression orderId --output json | jq -r '.Items[].orderId.S' | sort > "$tmp/table"
comm -23 "$tmp/acceptees" "$tmp/table" > "$tmp/perdues"
sauv_ts=$(basename "$SAUV" | sed -E 's/orders-([0-9]{4})([0-9]{2})([0-9]{2})T([0-9]{2})([0-9]{2})([0-9]{2})Z.*/\1-\2-\3T\4:\5:\6Z/')

echo "Commandes acceptées depuis $DEPUIS : $(wc -l < "$tmp/acc" | tr -d ' '), dont $(wc -l < "$tmp/doublons" | tr -d ' ') doublons volontaires ignorés"
echo "Commandes perdues (acceptées, absentes de orders) : $(wc -l < "$tmp/perdues" | tr -d ' ')"
echo "  dont masquées par l'idempotence (clé DONE, commande absente) : $(join "$tmp/masquees" <(sort "$tmp/acc") | wc -l | tr -d ' ')"
echo "Dernière sauvegarde avant l'injection : $sauv_ts ; injection : $INJECTION"
echo "Fenêtre exposée (injection - début de la sauvegarde) : $(( $(epoch "$INJECTION") - $(epoch "$sauv_ts") )) s"
if [ -s "$tmp/perdues" ]; then
  # heure d'acceptation des commandes perdues : elles doivent toutes tomber dans la fenêtre exposée
  $AWS logs filter-log-events --log-group-name /aws/lambda/create-order --start-time "$(( $(epoch "$DEPUIS") * 1000 ))" --output json \
    | jq -r --rawfile p "$tmp/perdues" "$JSON"'($p | split("\n")) as $ids | .events[] | (.message | ligne) as $m
        | select($m.msg == "commande acceptée" and ($ids | index($m.orderId))) | .timestamp' | sort -n > "$tmp/ts"
  echo "Première perdue : $(date -u -r $(( $(head -1 "$tmp/ts") / 1000 )) +%FT%TZ) ; dernière perdue : $(date -u -r $(( $(tail -1 "$tmp/ts") / 1000 )) +%FT%TZ)"
fi
rm -rf "$tmp"
