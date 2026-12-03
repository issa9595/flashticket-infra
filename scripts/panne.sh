#!/usr/bin/env bash
# Partie C, étape 4 : panne provoquée de create-order (concurrence réservée à 0) pendant DUREE secondes,
# puis rétablissement. Relève toutes les 15 s les taux d'erreur et l'état de l'alerte OrdersBudgetBurnFast.
# Prérequis : kubectl -n monitoring port-forward svc/kube-prometheus-stack-prometheus 9090:9090
# Usage : bash scripts/panne.sh [DUREE=600]
set -euo pipefail
cd "$(dirname "$0")/.."
DUREE="${1:-600}"; PROM="${PROM:-http://localhost:9090}"
export AWS_ENDPOINT_URL="${AWS_ENDPOINT_URL:-http://localhost:4566}" AWS_ACCESS_KEY_ID=test AWS_SECRET_ACCESS_KEY=test AWS_DEFAULT_REGION=eu-west-3
AWS="aws --endpoint-url $AWS_ENDPOINT_URL"
q() { curl -s --get "$PROM/api/v1/query" --data-urlencode "query=$1" | jq -r '.data.result[0].value[1] // "-"'; }
pct() { [ "$1" = - ] && echo "   -   " || awk -v v="$1" 'BEGIN{printf "%6.2f %%", v*100}'; }
alerte() { curl -s "$PROM/api/v1/alerts" | jq -r '[.data.alerts[]|select(.labels.alertname=="OrdersBudgetBurnFast")|.state][0] // "inactive"'; }
t0=$(date +%s)
ligne() { printf '%s  t=%4ss  %-10s erreurs 5m=%s  1h=%s  alerte=%s\n' "$(date +%H:%M:%S)" $(( $(date +%s) - t0 )) "$1" \
  "$(pct "$(q 'orders:error_ratio:rate5m')")" "$(pct "$(q 'orders:error_ratio:rate1h')")" "$(alerte)"; }

echo "== $(date +%H:%M:%S) Coupure : put-function-concurrency --reserved-concurrent-executions 0"
$AWS lambda put-function-concurrency --function-name create-order --reserved-concurrent-executions 0 >/dev/null
first_firing=""
while [ $(( $(date +%s) - t0 )) -lt "$DUREE" ]; do
  ligne "panne"
  [ -z "$first_firing" ] && [ "$(alerte)" = firing ] && first_firing=$(( $(date +%s) - t0 ))
  sleep 15
done
echo "== $(date +%H:%M:%S) Rétablissement : delete-function-concurrency"
$AWS lambda delete-function-concurrency --function-name create-order
t_fin=$(date +%s)
until [ "$(alerte)" = inactive ]; do ligne "reprise"; sleep 15; done
ligne "résolu"
echo
echo "Alerte firing ${first_firing:-?} s après le début de la panne ; résolue $(( $(date +%s) - t_fin )) s après le rétablissement."
echo "Erreurs comptées par la sonde sur 1 h : $(q 'sum(increase(orders_probe_requests_total{result="error"}[1h]))')"
