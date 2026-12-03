#!/usr/bin/env bash
# Partie A, étape 5 : test de reconstruction.
# Détruit tout (LocalStack repart vide), reconstruit avec Terraform, rejoue les tests du jour 2, et chronomètre.
# Cible : moins de 15 min, tests au vert. Usage : make rebuild   (SMOKE_DLQ=0 pour sauter le test DLQ, ~4 min)
set -euo pipefail
cd "$(dirname "$0")/.."
t0=$(date +%s)
step() { printf '\n== [%4ss] %s\n' "$(( $(date +%s) - t0 ))" "$1"; }

step "Destruction : LocalStack vide (docker compose down -v, puis up)"
make --no-print-directory reset
step "Reconstruction : make infra (terraform apply)"
make --no-print-directory infra
t_apply=$(( $(date +%s) - t0 ))
step "Tests du jour 2 : make smoke"
make --no-print-directory smoke
t_total=$(( $(date +%s) - t0 ))
printf '\nReconstruction terminée : infrastructure prête en %d min %02d s, tests au vert après %d min %02d s.\n' \
  $((t_apply/60)) $((t_apply%60)) $((t_total/60)) $((t_total%60))
