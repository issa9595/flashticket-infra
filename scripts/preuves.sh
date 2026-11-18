#!/usr/bin/env bash
# Rejoue tout le TD2 depuis un LocalStack vide et enregistre chaque commande avec sa sortie dans preuves/.
# Durée : environ 40 min (dont 11 min d'inactivité imposée pour le cold start).
# Usage : bash scripts/preuves.sh            (depuis la racine du dépôt)
set -uo pipefail
cd "$(dirname "$0")/.."
export AWS_ENDPOINT_URL="${AWS_ENDPOINT_URL:-http://localhost:4566}" AWS_ACCESS_KEY_ID="${AWS_ACCESS_KEY_ID:-test}" AWS_SECRET_ACCESS_KEY="${AWS_SECRET_ACCESS_KEY:-test}" AWS_DEFAULT_REGION="${AWS_DEFAULT_REGION:-eu-west-3}"
# AWS CLI v2 lit AWS_ENDPOINT_URL pour tous les services : toutes les commandes aws ci-dessous visent LocalStack.
PY="${PYTHON:-python3}"   # Python avec boto3, pour les tests unitaires de process-order
OUT=preuves
mkdir -p "$OUT"
FILE=""

begin() { FILE="$OUT/$1.txt"; { echo "# $2"; echo "# capturé le $(date '+%Y-%m-%d %H:%M:%S')"; echo; } > "$FILE"; echo ">> $FILE"; }
# run "<commande telle qu'on la tape>" : affiche la commande puis sa sortie (stdout et stderr)
run() { { echo "\$ $1"; bash -c "$1" 2>&1; echo; } >> "$FILE"; }
note() { echo "$1" >> "$FILE"; }
queue_empty() { local q; q=$(aws sqs get-queue-url --queue-name flashticket-orders --query QueueUrl --output text)
  [ "$(aws sqs get-queue-attributes --queue-url "$q" --attribute-names ApproximateNumberOfMessages ApproximateNumberOfMessagesNotVisible \
    --query 'Attributes.[ApproximateNumberOfMessages,ApproximateNumberOfMessagesNotVisible]' --output text | tr '\t' '+' | bc)" = 0 ]; }
wait_drain() { local s; s=$(date +%s); until queue_empty; do sleep 5; [ $(( $(date +%s) - s )) -gt 900 ] && break; done; }

# ── Poste et LocalStack ─────────────────────────────
begin 00-poste "Outils du poste et démarrage de LocalStack"
run "aws --version; docker --version; node --version; python3 --version; k6 version | head -1"
run "make reset"
run "aws sts get-caller-identity"

# ── Partie A ────────────────────────────────────────
begin A1-ressources "Partie A, étape 2 : création des ressources (scripts/bootstrap.sh)"
run "make bootstrap"
note "## Relancé une seconde fois : le script est relançable"
run "make bootstrap"
run "aws sqs list-queues"
run "aws sqs get-queue-attributes --queue-url \$(aws sqs get-queue-url --queue-name flashticket-orders --query QueueUrl --output text) --attribute-names VisibilityTimeout RedrivePolicy"
run "aws dynamodb list-tables"
run "aws dynamodb describe-table --table-name orders --query 'Table.{cle:KeySchema,facturation:BillingModeSummary.BillingMode}'"
run "aws dynamodb describe-table --table-name idempotency --query 'Table.{cle:KeySchema,facturation:BillingModeSummary.BillingMode}'"
run "aws dynamodb describe-time-to-live --table-name idempotency"
run "aws kinesis describe-stream-summary --stream-name flashticket-sales --query 'StreamDescriptionSummary.{nom:StreamName,shards:OpenShardCount,etat:StreamStatus}'"

begin A2-tests-create-order "Partie A, étape 3 : tests unitaires et typage de create-order"
run "cd functions/create-order && npm ci --silent && npm test 2>&1 | grep -E '^(ok|not ok|# )'"
run "cd functions/create-order && npx tsc -p . && echo 'tsc : aucune erreur'"

begin A3-deploiement "Partie A, étape 4 : déploiement de create-order et exposition par une Function URL"
run "bash scripts/deploy.sh create-order"
run "aws lambda wait function-active-v2 --function-name create-order && echo 'create-order active'"
run "aws lambda list-function-url-configs --function-name create-order --query 'FunctionUrlConfigs[0].{url:FunctionUrl,auth:AuthType}'"

URL=$(aws lambda get-function-url-config --function-name create-order --query FunctionUrl --output text)
begin A4-api-curl "Partie A, étape 5 : tests de l'API avec curl, puis lecture du message dans la file (process-order pas encore déployé)"
note "URL de create-order : $URL"
note ""
note "## Requête valide"
run "curl -s -i -X POST '$URL' -H 'content-type: application/json' -H 'Idempotency-Key: preuve-curl-1' -d '{\"eventId\":\"concert-2026\",\"seats\":2,\"email\":\"issa@example.com\"}'"
note "## Sans Idempotency-Key"
run "curl -s -w '\n-> HTTP %{http_code}\n' -X POST '$URL' -H 'content-type: application/json' -d '{\"eventId\":\"concert-2026\",\"seats\":2,\"email\":\"issa@example.com\"}'"
note "## Corps invalide"
run "curl -s -w '\n-> HTTP %{http_code}\n' -X POST '$URL' -H 'content-type: application/json' -H 'Idempotency-Key: preuve-curl-2' -d '{\"eventId\":\"\",\"seats\":9,\"email\":\"pas-un-mail\"}'"
note "## JSON cassé"
run "curl -s -w '\n-> HTTP %{http_code}\n' -X POST '$URL' -H 'content-type: application/json' -H 'Idempotency-Key: preuve-curl-3' -d '{pas du json'"
note "## Le message publié dans la file (une seule commande valide, donc un seul message)"
run "aws sqs receive-message --queue-url \$(aws sqs get-queue-url --queue-name flashticket-orders --query QueueUrl --output text) --message-attribute-names All --visibility-timeout 0"

begin A5-deploiement-process-order "Partie B, étape 2 : déploiement de process-order et liaison avec la file"
run "bash scripts/deploy.sh process-order"
run "aws lambda wait function-active-v2 --function-name process-order && echo 'process-order active'"
note "## Premier appel à vide : LocalStack crée le conteneur Python. S'il échoue (état Failed), on redéploie et on réessaie."
run "for i in 1 2 3; do aws lambda invoke --function-name process-order --payload '{\"Records\":[]}' --cli-binary-format raw-in-base64-out /tmp/po-warm.json --query StatusCode --output text && cat /tmp/po-warm.json && echo && break; echo \"essai \$i : échec, état \$(aws lambda get-function --function-name process-order --query Configuration.State --output text), redéploiement\"; bash scripts/deploy.sh process-order >/dev/null; aws lambda wait function-active-v2 --function-name process-order; sleep 5; done; aws lambda get-function --function-name process-order --query Configuration.State --output text"
run "aws lambda list-functions --query 'Functions[].{nom:FunctionName,runtime:Runtime,timeout:Timeout}'"
run "aws lambda list-event-source-mappings --function-name process-order --query 'EventSourceMappings[0].{file:EventSourceArn,lot:BatchSize,reponses:FunctionResponseTypes,etat:State}'"
note "## Le message lu en partie A est maintenant consommé et la commande écrite"
run "sleep 20; aws dynamodb scan --table-name orders --filter-expression 'idempotencyKey = :k' --expression-attribute-values '{\":k\":{\"S\":\"preuve-curl-1\"}}' --query 'Items[0]'"

# ── Partie B ────────────────────────────────────────
begin B1-tests-process-order "Partie B : tests unitaires de process-order (DynamoDB et Kinesis simulés)"
run "cd functions/process-order && $PY -m unittest -v 2>&1 | grep -vE '^\\{'"

begin B2-smoke "Tests de fumée fournis (make smoke) : 202/400, doublon, message empoisonné"
run "make smoke"

begin B3-doublon "Partie B, test 3 : 5 envois avec la même Idempotency-Key"
run "bash scripts/partie-b.sh doublon"
begin B4-message-empoisonne "Partie B, test 4 : message empoisonné, 3 tentatives puis DLQ"
run "bash scripts/partie-b.sh poison"
run "aws sqs receive-message --queue-url \$(aws sqs get-queue-url --queue-name flashticket-orders-dlq --query QueueUrl --output text) --attribute-names ApproximateReceiveCount --max-number-of-messages 10 --visibility-timeout 0 --query 'Messages[].{corps:Body,receptions:Attributes.ApproximateReceiveCount}'"
begin B5-echec-partiel "Partie B, test 5 : un message sur deux échoue dans un lot de dix"
run "bash scripts/partie-b.sh partiel"
begin B6-plantage-avant-done "Question du rapport : plantage après l'écriture de la commande, avant DONE"
run "bash scripts/partie-b.sh crash"

# ── Partie C ────────────────────────────────────────
note_k6() { python3 - <<'PY'
import json
d = json.load(open("loadtest/summary.json"))["metrics"]
def v(k, f): return d.get(k, {}).get("values", {}).get(f)
print("orders_accepted_202 :", int(v("orders_accepted_202", "count") or 0))
print("requêtes envoyées   :", int(v("http_reqs", "count") or 0))
print("itérations sautées  :", int(v("dropped_iterations", "count") or 0))
f = d.get("http_req_failed{scenario:orders}", {})
print("échecs (mesure)     : %.2f %%  seuil rate<0.01 :" % (100 * (f.get("values", {}).get("rate") or 0)), "OK" if f.get("thresholds", {}).get("rate<0.01", {}).get("ok") else "KO")
t = d.get("http_req_duration{scenario:orders}", {})
tv = t.get("values", {})
print("durée (mesure)      : médiane %.1f ms, p90 %.1f ms, p95 %.1f ms, max %.1f ms  seuil p(95)<2000 :" % (tv.get("med", 0), tv.get("p(90)", 0), tv.get("p(95)", 0), tv.get("max", 0)), "OK" if t.get("thresholds", {}).get("p(95)<2000", {}).get("ok") else "KO")
PY
}
begin C1-charge-a-froid "Partie C, étape 1 : premier passage de k6, fonctions encore froides (LocalStack juste redémarré)"
note "Seules quelques copies de create-order existent (celles des tests de la partie B) : la charge doit en démarrer des dizaines."
run "bash scripts/partie-c.sh vider"
run "make load 2>&1 | grep -vE '^(running|warmup|orders) ' | grep -vE '^\\s*\$' | tail -20"
note "## Résumé de loadtest/summary.json"
note_k6 >> "$FILE"
wait_drain
note ""
run "bash scripts/partie-c.sh compteurs"
run "docker ps --format '{{.Names}}' | grep -c lambda-create-order"

begin C2-charge-mesuree "Partie C, étapes 1 et 2 : passage mesuré (copies chaudes) et compteurs"
run "bash scripts/partie-c.sh vider"
run "make load 2>&1 | grep -vE '^(running|warmup|orders) ' | grep -vE '^\\s*\$' | tail -20"
note "## Résumé de loadtest/summary.json"
note_k6 >> "$FILE"
note ""
note "## Attente : la file se vide"
wait_drain
run "bash scripts/partie-c.sh compteurs"
cp loadtest/summary.json "$OUT/C2-k6-summary.json"

begin C4-suivre-une-commande "Partie C, étape 4 : suivre une commande de bout en bout grâce à son correlationId"
R=$(curl -s -X POST "$URL" -H 'content-type: application/json' -H "Idempotency-Key: preuve-trace-$(date +%s)" -d '{"eventId":"concert-2026","seats":3,"email":"trace@example.com"}')
CID=$(echo "$R" | python3 -c 'import json,sys; print(json.load(sys.stdin)["correlationId"])')
note "\$ curl -X POST … (nouvelle commande)"
note "$R"
note ""
sleep 10
run "bash scripts/partie-c.sh suivre $CID"
run "aws dynamodb scan --table-name orders --filter-expression 'correlationId = :c' --expression-attribute-values '{\":c\":{\"S\":\"$CID\"}}' --query 'Items[0]'"

begin C3-cold-start "Partie C, étape 3 : démarrage à froid (premier appel après 10 min d'inactivité)"
run "docker ps --format '{{.Names}}' | grep -c lambda-create-order"
run "bash scripts/partie-c.sh coldstart"
run "docker ps --format '{{.Names}}' | grep -c lambda-create-order"

echo "Preuves enregistrées dans $OUT/"
