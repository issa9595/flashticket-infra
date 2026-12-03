# REPORT jour 3 : reproductible, déployé par Git, mesuré

FlashTicket entièrement reconstruit à partir du code (Terraform sur LocalStack), plateforme d'observabilité et sonde déployées par GitOps (Argo CD et Gitea dans k3d), SLO de 99,9 % sur la création de commande avec son alerte de brûlage de budget.

| Livrable | Emplacement |
|---|---|
| Terraform modulaire | `infra/modules/{network,messaging,functions}`, `infra/envs/dev` |
| Dépôt GitOps | `../flashticket-gitops` (poussé dans le Gitea du cluster) |
| Tableau de bord Grafana (JSON) | `flashticket-gitops/apps/observability/dashboards/orders-red.json` |
| Règle d'alerte | `flashticket-gitops/apps/observability/orders-slo.yaml` |
| Runbook | `flashticket-gitops/runbooks/orders-slo.md` |
| Preuves (sorties brutes, captures) | `preuves-j3/` |

Poste : macOS (Apple Silicon), Docker Desktop (7,75 Go), Terraform 1.17.3, k3d 5.9.0 (k3s v1.36.4), Argo CD v2.12.6 (kit), LocalStack 3.8.1.

---

## Partie A : Terraform sur LocalStack

### Organisation

```
infra/
├── modules/
│   ├── network/     network.tf du jour 1 : VPC, 6 sous-réseaux (public, app, data × 2 zones), IGW, routes, 3 groupes de sécurité
│   ├── messaging/   ce que faisait bootstrap.sh : file + DLQ (redrive), tables orders et idempotency (TTL), stream Kinesis
│   └── functions/   rôles IAM des deux fonctions, create-order + Function URL, process-order + lien file → fonction
└── envs/dev/        fournisseur vers LocalStack, variables, assemblage des modules, sorties
```

- **Fournisseur** : `aws` vers `http://localhost:4566` pour sqs, dynamodb, kinesis, lambda, iam, ec2 et sts, avec des identifiants factices (`infra/envs/dev/providers.tf`). `ec2` a été ajouté aux `SERVICES` de LocalStack dans `docker-compose.yml` pour le module network.
- **Aucune valeur en dur** : les CIDR, zones, ports, délai de visibilité (60 s), `maxReceiveCount` (3), noms de tables, nombre de shards, timeout et taille de lot sont des variables de `envs/dev`. Les modules se branchent par leurs sorties : `module.messaging.orders_queue_arn` alimente `module.functions` (rôle IAM, lien file → fonction), etc. Un bloc `check` vérifie que `visibility_timeout >= 6 × function_timeout`.
- **IAM au moindre privilège** : un rôle par fonction. Les politiques du jour 1 (`iam/*.json`) étaient incomplètes pour le code du jour 2. process-order a aussi besoin de `GetItem`/`UpdateItem`/`PutItem` sur `idempotency` et de `kinesis:PutRecord` sur le stream. Elles sont maintenant générées avec les vrais ARN (`aws_iam_policy_document`).
- **Paquets** : `archive_file` zippe `handler.py` et le bundle esbuild de create-order. Un changement de code change le `source_code_hash`, donc la fonction est redéployée.
- **État** : local (`infra/envs/dev/terraform.tfstate`), exclu de Git par `*.tfstate*` et `.terraform/` dans `.gitignore`. Bonus état distant non fait.
- **Cycle** : `make infra` (build de create-order, `terraform init`, puis `apply`). Le plan est lisible avec `terraform -chdir=infra/envs/dev plan`.

Deux écarts dus à LocalStack, signalés dans le code :

1. **Fausse dérive des groupes de sécurité.** LocalStack renvoie `000000000000/sg-…` pour le groupe référencé, et `ModifySecurityGroupRules` n'y existe pas. On a donc `lifecycle { ignore_changes = [referenced_security_group_id] }` sur les 4 règles concernées (commentaire `shortcut:` : à retirer sur AWS).
2. **Adresse de create-order stable.** Sans précaution, l'identifiant de la Function URL change à chaque reconstruction, et le `TARGET_URL` de la sonde, versionné dans Git, devient faux. L'étiquette LocalStack `_custom_id_` (variable `function_url_id`, sans effet sur AWS) fixe l'adresse : `http://flashticket-create-order.lambda-url.eu-west-3.localhost.localstack.cloud:4566/`.

### Étape 5 : test de reconstruction (`make rebuild`, sortie complète : `preuves-j3/A5-reconstruction.txt`)

`scripts/rebuild.sh` vide LocalStack (`docker compose down -v`, puis `up`), lance `make infra`, puis `make smoke`, et chronomètre l'ensemble.

| Étape | Temps écoulé |
|---|---|
| LocalStack vide et prêt | 5 s |
| `terraform apply` terminé : 34 ressources créées | **1 min 46 s** |
| `make smoke` au vert (202/400, 5 envois → 1 commande, message empoisonné en DLQ après 184 s) | **4 min 59 s** |

**Cible tenue : moins de 15 min, tests au vert.** Le test de la DLQ représente à lui seul 3 min (3 réceptions × 60 s de visibilité).

### Étape 6 : test de dérive (`preuves-j3/A6-derive.txt`)

File `flashticket-orders` supprimée à la main (`aws sqs delete-queue`), puis `terraform plan` :

- Section « Objects have changed outside of Terraform » : `module.messaging.aws_sqs_queue.orders has been deleted`.
- Plan : **2 à créer, 3 à modifier, 1 à détruire**. La file est recréée. Le lien file → process-order est **remplacé** (`event_source_arn … # forces replacement`), car le nouvel ARN n'est connu qu'après création. Les deux politiques IAM et la variable `QUEUE_URL` de create-order sont relues (« known after apply »). Une suppression à la main a donc des effets en cascade, que le plan rend visibles.
- `terraform apply` : `2 added, 0 changed, 1 destroyed`. Ensuite, `terraform plan -detailed-exitcode` renvoie 0 : l'infrastructure correspond de nouveau au code.

---

## Partie B : GitOps avec Argo CD

### Mise en place

- `make cluster` (k3d `flashticket`, 1 agent, réécriture CoreDNS `*.localhost.localstack.cloud` → `host.k3d.internal`), puis `make argocd`, puis `make image` (sonde importée dans k3d).
- Serveur Git : **Gitea dans le cluster** (`k3d/gitea.yaml`, `make gitea`). Le dépôt `flashticket/flashticket-gitops` est public en lecture, donc Argo CD le lit sans identifiants. On pousse par `kubectl port-forward` ; le compte de test est dans `.env`, non versionné.
- Vérification réseau : un pod du cluster obtient un **202** de create-order par son adresse LocalStack.

### Dépôt `flashticket-gitops`

```
root.yaml                     app of apps (bonus) : seule ressource appliquée à la main
bootstrap/                    une Application par dossier de apps/ : automated { prune, selfHeal }, CreateNamespace, retry
  observability.yaml          → apps/observability (namespace monitoring)
  orders-probe.yaml           → apps/orders-probe (namespace flashticket)
apps/observability/           kustomization : 3 Applications de charts + PrometheusRule + ConfigMap du tableau de bord
  kube-prometheus-stack.yaml  chart 65.1.1, releaseName kube-prometheus-stack, ServerSideApply, ServerSideDiff
  loki.yaml                   loki-stack 2.10.2 (Loki 2.9.3 + Promtail), release loki → http://loki.monitoring:3100
  otel-collector.yaml         opentelemetry-collector 0.108.0
  orders-slo.yaml             règle SLO (Partie C)
  dashboards/orders-red.json  tableau de bord exporté
apps/orders-probe/            Namespace, Deployment, Service, ServiceMonitor
values/                       valeurs Helm du kit (complétées), lues par les charts via la source multiple « $values »
runbooks/orders-slo.md
```

Pièges du sujet rencontrés et traités :

- **Sélecteur `release`** : PrometheusRule et ServiceMonitor portent `release: kube-prometheus-stack`, et le `releaseName` est fixé dans l'Application pour que ce nom ne dépende pas du nom de l'Application.
- **Ordre de création** : le ServiceMonitor et la PrometheusRule arrivent avant leurs CRD, installés par kube-prometheus-stack. On utilise l'annotation `SkipDryRunOnMissingResource=true`, un `retry` avec délai croissant, et des sync waves (kube-prometheus-stack en vague 0, Loki et le Collector en vague 1).
- **CRD trop gros pour `kubectl apply`** : `ServerSideApply=true`.
- **`host.k3d.internal`** : géré par la réécriture CoreDNS du kit. L'adresse Terraform est utilisée telle quelle.
- **Écart non prévu par le sujet** : avec k3s v1.36, Argo CD 2.12 affichait `kube-prometheus-stack` en **Unknown** (`ComparisonError … .status.terminatingReplicas: field not declared in schema`), un champ que son schéma embarqué ne connaît pas. Corrigé par un commit qui ajoute `argocd.argoproj.io/compare-options: ServerSideDiff=true` : c'est l'API server qui calcule le diff. Autre solution : épingler k3s 1.30 (`k3d cluster create --image rancher/k3s:v1.30.6-k3s1`).

### Étape 4 : Synced et Healthy

Capture : `preuves-j3/captures/argocd-applications.png`. Sortie texte : `preuves-j3/B4-applications.txt`.

```
NAME                    SYNC STATUS   HEALTH STATUS
kube-prometheus-stack   Synced        Healthy
loki                    Synced        Healthy
observability           Synced        Healthy
orders-probe            Synced        Healthy
otel-collector          Synced        Healthy
root                    Synced        Healthy
```

![Argo CD : applications Synced et Healthy](preuves-j3/captures/argocd-applications.png)

### Étape 5 : dérive (`preuves-j3/B5-derive.txt`)

| Essai | Observation |
|---|---|
| `kubectl scale deployment orders-probe --replicas=3` **avec selfHeal** | OutOfSync à t = 0, retour à **1 réplica en 3 s**, Synced |
| Même essai **sans selfHeal** (commit `selfHeal: false` dans `bootstrap/orders-probe.yaml`) | Reste à **3 réplicas**, **OutOfSync** pendant toute l'observation (60 s) et au-delà |
| `git revert` du commit précédent (selfHeal rétabli) | Argo CD corrige l'écart dès la relecture : **1 réplica en 3 s**, Synced |

**Différence** : sans selfHeal, la synchronisation automatique ne se déclenche que si **Git** change. Une modification faite à la main dans le cluster est seulement **signalée** (OutOfSync) et reste en place jusqu'à une synchronisation manuelle ou un nouveau commit. Avec selfHeal, l'état du cluster est ramené à celui de Git dès que l'écart est détecté. Le changement de réglage s'est lui-même fait par Git, grâce à l'app of apps : modifier l'Application avec `kubectl patch` aurait été annulé par le selfHeal de `root`.

### Étape 6 : retour arrière (`preuves-j3/B6-revert.txt`)

1. Commit `c2c316a` : image `orders-probe:td3-inexistante`. Argo CD synchronise (il reste **Synced**, puisque Git est bien appliqué), mais le nouveau pod tombe en `ErrImagePull` / `ImagePullBackOff`. L'application passe de **Progressing** à **Degraded** au bout de **92 s** (`Deployment "orders-probe" exceeded its progress deadline` ; `progressDeadlineSeconds: 90` a été ajouté pour ne pas attendre les 10 min par défaut). L'ancien pod a continué de tourner pendant tout ce temps : la mise à jour progressive (rolling update) n'arrête pas l'ancienne version tant que la nouvelle n'est pas prête.
2. `git revert c2c316a` puis `git push` : **Healthy en 5 s**, un seul pod, image `orders-probe:td3`. L'historique Git garde la trace de l'erreur et de sa correction.

---

## Partie C : tableau de bord, SLO et alerte

### Tableau de bord RED (`apps/observability/dashboards/orders-red.json`)

Le tableau est déployé par Argo CD comme du code : un `configMapGenerator` le transforme en ConfigMap étiquetée `grafana_dashboard: "1"`, et le sidecar de Grafana le charge.

| Panneau | Requête |
|---|---|
| Rate : requêtes/s par résultat | `sum by (result) (rate(orders_probe_requests_total[5m]))` |
| Errors : part en échec, 5 min et 1 h, avec le seuil 1,44 % | `orders:error_ratio:rate5m`, `orders:error_ratio:rate1h` |
| Duration : p95 et p50 | `histogram_quantile(0.95, sum by (le) (rate(orders_probe_request_duration_seconds_bucket[5m])))` |
| Disponibilité sur 30 jours | `sum(increase(…{result="ok"}[30d])) / sum(increase(…[30d]))` |
| Budget d'erreur restant | `1 - (taux d'erreur sur 30 j) / 0.001` |
| Journaux Loki | `{namespace="flashticket", container="orders-probe"} \|= "probe" \| json \| result=~"$result"` |

Limite : la rétention de Prometheus est de 2 jours (valeurs du kit), donc les panneaux « 30 jours » portent sur les données disponibles. Ce point est indiqué dans la description de chaque panneau.

### Règle `orders-slo` (`apps/observability/orders-slo.yaml`)

Deux règles d'enregistrement (`orders:error_ratio:rate5m`, `orders:error_ratio:rate1h`) et l'alerte `OrdersBudgetBurnFast` : rapport sur 1 h > 14,4 × 0,001 **et** rapport sur 5 min > 14,4 × 0,001, pendant 2 min, `severity: page`, annotations `summary`, `description` et `runbook_url`. Elle est déployée par Argo CD et chargée par Prometheus (`health: ok`).

### Étape 4 : panne provoquée (`make panne`, relevé : `preuves-j3/C4-panne.txt`)

| Heure | t | Erreurs 5 min | Erreurs 1 h | Alerte |
|---|---|---|---|---|
| 11:03:06 | 0 s | 1,07 % | 0,97 % | inactive : **coupure** (`put-function-concurrency … 0`) |
| 11:03:36 | 30 s | 5,34 % | 4,60 % | **pending** (les deux fenêtres dépassent 1,44 %, le `for: 2m` démarre) |
| 11:05:37 | **151 s** | 50,16 % | 21,88 % | **firing** |
| 11:12:55 | 589 s | 100 % | 52,24 % | firing |
| 11:13:10 | 604 s | 100 % | 53,53 % | firing : **rétablissement** (`delete-function-concurrency`) |
| 11:17:57 | 891 s | 10,53 % | 44,12 % | firing (la fenêtre de 5 min se vide) |
| 11:18:12 | 906 s | 0,00 % | 43,18 % | **résolue**, 302 s après le rétablissement |

- Pendant la coupure, LocalStack répond **500** `TooManyRequestsException: Rate Exceeded` (AWS répondrait 429). La sonde compte toute réponse autre que 202 comme `error` : 122 erreurs relevées sur 1 h, cohérent avec 10 min × 12 appels par minute = 120, plus 2 erreurs dues à un essai de coupure fait avant la panne (d'où les 1,07 % de départ).
- **Alerte déclenchée 2 min 31 s après le début de la panne** : environ 30 s pour que les fenêtres dépassent le seuil, puis les 2 min du `for`. À ce moment, environ 2,5 min d'indisponibilité, soit 5,8 % du budget mensuel, étaient déjà consommées.
- **Résolution 5 min après le rétablissement** : c'est la fenêtre de 5 min qui fait retomber l'alerte. La fenêtre de 1 h reste à 43 % bien après : c'est précisément pour cela que la règle combine les deux fenêtres, et l'alerte ne reste pas en firing pendant une heure une fois la panne finie.
- Le taux sur 1 h est plus fort qu'en régime établi, parce que Prometheus n'avait qu'environ 25 min d'historique au moment de la panne. Avec une heure pleine de données saines, la fenêtre de 1 h dépasserait 1,44 % après 0,0144 × 60 ≈ 52 s de panne, et l'alerte partirait vers 2 min 50 s.
- Pour la même raison, le tableau de bord affiche une disponibilité « 30 jours » de 54,9 % et un budget fortement négatif : ces panneaux portent sur les seules données disponibles, environ 30 min dont 10 de panne. Sur 30 jours réels, la même panne donnerait 99,977 % de disponibilité et 76,9 % de budget restant (calcul ci-dessous).
- La bosse du débit à 0,3 req/s vers 11:00 correspond au test de dérive de la Partie B (3 réplicas, donc 3 sondes pendant quelques secondes).

Captures : alerte en firing dans Prometheus et dans Alertmanager (avec `summary`, `description` et `runbook_url`), puis tableau de bord sur la période de la panne.

![Prometheus : OrdersBudgetBurnFast en firing](preuves-j3/captures/prometheus-alerte-firing.png)

![Alertmanager : OrdersBudgetBurnFast](preuves-j3/captures/alertmanager-alerte.png)

![Grafana : tableau RED pendant et après la panne, journaux Loki filtrés sur result=error](preuves-j3/captures/grafana-orders-red.png)

### Étape 5 : calcul du budget d'erreur

SLO de 99,9 % sur 30 jours, donc budget d'erreur de 0,1 % du temps :

- Fenêtre : 30 j × 24 h × 60 min = **43 200 min**
- Budget : 43 200 × 0,001 = **43,2 min** d'indisponibilité par mois
- Panne de 10 min : 10 / 43,2 = **0,2315, soit environ 23,1 % du budget mensuel**
- Reste après la panne : 33,2 min, soit 76,9 % du budget

Même calcul en requêtes de la sonde (1 appel toutes les 5 s, soit 12 par minute) :

- Requêtes sur 30 jours : 43 200 × 12 = 518 400
- Budget : 518 400 × 0,001 = 518,4 erreurs
- Erreurs pendant la panne : 10 × 12 = 120, et 120 / 518,4 = **23,1 %**

Pendant la panne, le taux d'erreur est de 100 %, soit **1 000 fois** le rythme nominal de 0,1 %. Le budget mensuel entier serait épuisé en 43,2 min. Quatre pannes de ce type dans le mois suffisent à manquer le SLO : 4 × 23,1 % = 92,6 %, et une cinquième dépasse 100 %.

---

## Barème : où se trouve chaque point

| Critère | Preuve |
|---|---|
| Terraform modulaire (3) | `infra/modules/*`, `infra/envs/dev`, variables et sorties, aucune valeur en dur |
| Reconstruction < 15 min (3) | 1 min 46 s pour l'infrastructure, 4 min 59 s avec les tests verts (`A5-reconstruction.txt`) |
| GitOps : Synced, dérive, revert (3) | `argocd-applications.png`, `B5-derive.txt`, `B6-revert.txt` |
| Tableau RED et journaux (2) | `orders-red.json`, capture `grafana-orders-red.png` |
| SLO et alerte déclenchée (3) | `orders-slo.yaml`, `prometheus-alerte-firing.png`, `alertmanager-alerte.png`, `C4-panne.txt` |
| Runbook et budget (1) | `flashticket-gitops/runbooks/orders-slo.md`, calcul ci-dessus |

## Pour rejouer

```bash
make up && make infra                 # Partie A (make rebuild pour le test chronométré)
make cluster argocd image gitea       # Partie B : cluster, Argo CD, sonde, serveur Git
# pousser ../flashticket-gitops vers Gitea, puis :
kubectl apply -f ../flashticket-gitops/root.yaml
kubectl -n monitoring port-forward svc/kube-prometheus-stack-prometheus 9090:9090 &
make panne                            # Partie C : 10 min de panne, relevé de l'alerte
```
