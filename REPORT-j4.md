# REPORT-j4 : coûts, empreinte carbone, reprise après sinistre

Résumé :
- FlashTicket coûte **16,15 USD par mois type** avant optimisation, dont 81 % pour un shard Kinesis qui ne sert à rien hors vente.
- Deux leviers appliqués dans Terraform ramènent la facture à **3,17 USD**. Le SCI passe de **0,77 à 0,16 mgCO2e par commande**.
- Le game day a supprimé la table `orders` sous charge. Le service a été rétabli et vérifié par un test en **5 min 05 s**, pour un RTO cible de 30 min.
- La fenêtre de données exposée était de **98 s**, pour un RPO cible de 5 min. **19 commandes** ont été perdues, dont 9 masquées par l'idempotence.

Date : 2026-12-04. Dépôt `flashticket-infra`, branche `td4`.

| Commit | Contenu |
|---|---|
| `181d8b2` | Partie A (audit, `cost/estimate.py`), `dr/PLAN.md` et sauvegarde de `orders`, **avant** l'incident |
| `c250120` | Partie B : game day, chronologie, mesures |
| `4dc4157` | Partie C : deux leviers dans Terraform, k6, `make smoke`, tableau recalculé |

## Barème : où se trouve chaque point

| Critère (points) | Preuve |
|---|---|
| Optimisation chiffrée (10) | Partie A ; `cost/estimate.py` ; `preuves-j4/A1-avant.md`, `A2-leviers.md` |
| Empreinte carbone (5) | Partie A, section SCI ; constantes et sources en tête de `cost/estimate.py` |
| Plan de reprise (5) | `dr/PLAN.md` ; `dr/backup.sh` ; PITR dans `infra/modules/messaging/main.tf` ; commit `181d8b2` antérieur à l'injection |
| Game day (15) | Partie B ; `preuves-j4/B1` à `B9` |
| Leviers appliqués (6) | Partie C ; `preuves-j4/C1-plan-leviers.txt` (plan relu), `C2-apply-leviers.txt`, commit `4dc4157` |
| Non-régression (6) | Partie C ; `preuves-j4/C0-k6-avant-summary.json`, `C3-k6-apres-summary.json`, `C4-smoke.txt` |
| Tableau recalculé (5) | Partie C ; `preuves-j4/state-apres.json`, `C5-apres.md` |
| Arbitrages (3) | Page « Arbitrages » ci-dessous |

---

## Partie A : audit des coûts et de l'empreinte

### Méthode

`cost/estimate.py` calcule le coût et le SCI **à partir de l'état Terraform appliqué** (`terraform show -json`). Il lit :
- les shards Kinesis ;
- la rétention des groupes de journaux ;
- la mémoire et l'architecture des fonctions ;
- la PITR de `orders`.

Les quantités viennent du scénario et des mesures ci-dessous. L'option `--levier` simule un levier avant de l'appliquer. Un autotest (`assert`) tourne à chaque exécution.

```bash
terraform -chdir=infra/envs/dev show -json > state.json
python3 cost/estimate.py state.json [--levier kinesis-vente|journaux-7j|arm64]
```

### Scénario du mois type (hypothèses explicites)

| Hypothèse | Valeur | Origine |
|---|---|---|
| Durée facturée | 730 h | mois de facturation AWS |
| Ventes | 1 par mois : 10 min à 5 000 commandes/min, soit **50 000 commandes** | sujet, slide 7 |
| Trafic hors vente | quasi nul côté clients | sujet |
| Sonde `orders-probe` (jour 3) | 1 commande toutes les 5 s, 24 h/24, soit **525 600 commandes synthétiques** | `flashticket-gitops/apps/orders-probe/deployment.yaml` (`INTERVAL=5s`) |
| Mois type | 12e mois d'exploitation : données et journaux sans rétention accumulés sur 12 mois | choix pour rendre visibles les postes oubliés |
| Lots de process-order | 10 messages pendant la vente, 1 hors vente | `batch_size = 10` |
| Sondage SQS du mapping Lambda | 5 sondeurs, attente longue de 20 s, 24 h/24, soit 657 000 requêtes | fonctionnement documenté du mapping SQS |

### Mesures (LocalStack, 2026-12-04)

| Mesure | Valeur | Source |
|---|---|---|
| Durée facturée de create-order | 19 ms en moyenne (p95 32 ms) | 6 547 lignes `REPORT` des journaux |
| Durée facturée de process-order, par message | 59 ms en moyenne (p95 104 ms) | 6 510 lignes `REPORT` |
| Taille d'une ligne `orders` | 213 octets | `describe-table` : 1 396 138 octets pour 6 555 lignes |
| Journaux par commande | 1 340 octets | `storedBytes` des deux groupes / commandes |
| Rétention des journaux | **illimitée** (`retentionInDays: None`) | `describe-log-groups` |
| Écritures DynamoDB par commande | 3 WRU | réservation, commande, passage à `DONE` |

Les journaux contiennent un avertissement SQS propre à LocalStack, d'environ 250 octets par appel : les 1 340 octets sont une borne haute.

### Prix datés et sourcés

Prix relevés le **2026-12-04** dans l'API publique AWS Price List, région eu-west-3 (Paris), à la demande, en USD :
- adresse : `https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/<service>/current/eu-west-3/index.json` ;
- date de publication des fichiers : 2026-11-25 (EKS : 2026-11-11) ;
- prix EC2 : fichier `b0.p.awsstatic.com/.../ec2-ondemand-without-sec-sel/EU (Paris)/Linux`, publié le 2026-12-03.

L'offre gratuite est ignorée, sauf les 25 premiers Go de stockage DynamoDB : c'est un palier de prix permanent, pas l'essai de 12 mois.

| Service | Prix |
|---|---|
| Lambda : requêtes | 0,20 USD par million |
| Lambda : calcul x86 / ARM | 0,0000166667 / 0,0000133334 USD par Go-s |
| SQS standard | 0,40 USD par million de requêtes |
| DynamoDB à la demande : écritures | 0,7423 USD par million de WRU |
| DynamoDB : stockage au-delà de 25 Go / PITR | 0,29715 / 0,23772 USD par Go-mois |
| Kinesis : shard provisionné / PUT | 0,0179 USD par shard-heure / 0,0173 USD par million d'unités |
| CloudWatch Logs : ingestion / stockage | 0,5985 USD par Go / 0,0315 USD par Go-mois |
| EC2 c6g.large / t4g.medium | 0,081 / 0,0376 USD par heure |
| ALB | 0,02646 USD par heure + 0,0084 USD par LCU-heure |
| EKS | 0,10 USD par heure de cluster |

### Avant : FlashTicket tel que livré au jour 3

| Poste | Quantité | Coût mensuel (USD) |
|---|---:|---:|
| Lambda (calcul et requêtes, deux fonctions) | 5 612 Go-s ; 1,1 M appels | 0,32 |
| SQS (envois, suppressions, sondage) | 1 808 200 requêtes | 0,72 |
| DynamoDB : écritures | 1 726 800 WRU | 1,28 |
| DynamoDB : stockage (1,47 Go < 25 Go) | | 0,00 |
| **Kinesis : 1 shard 24 h/24** | 730 h | **13,07** |
| Kinesis : PUT | 575 600 | 0,01 |
| CloudWatch Logs : ingestion | 0,77 Go | 0,46 |
| CloudWatch Logs : stockage sans limite (12 mois) | 9,26 Go | 0,29 |
| **Total** | | **16,15** |

Détail ligne à ligne : `preuves-j4/A1-avant.md`.

**Comparaison des deux architectures** (note de la slide 7) :

| Architecture | Coût mensuel | Coût pour 1 000 commandes de vente | SCI |
|---|---:|---:|---:|
| Toujours allumée, dimensionnée pour le pic : 2 c6g.large (une par zone) et un ALB 24 h/24, mêmes données et messagerie | 159,54 USD | 3,19 USD | 38,8 mgCO2e |
| FlashTicket serverless (avant leviers) | 16,15 USD | 0,32 USD | 0,77 mgCO2e |

**Ce qui domine hors événement :**
- **Le shard Kinesis** : 81 % de la facture, pour un stream que personne ne lit (aucun consommateur dans le dépôt).
- **La sonde synthétique** : elle représente **91 % du volume** de commandes (525 600 contre 50 000).
- **La plateforme d'observabilité du jour 3.** Elle tourne en local (k3d), mais sur AWS (EKS et 2 t4g.medium), elle coûterait **127,90 USD par mois**, soit 8 fois FlashTicket. Elle est hors du périmètre Terraform et n'est donc pas comptée dans les totaux.

### Trois leviers, estimés avant application

| Levier | Effet attendu | Coût estimé | Gain | SCI | Risque ou limite |
|---|---|---:|---:|---:|---|
| **Kinesis seulement pendant la vente** (échelle à zéro) : stream créé 1 h avant, supprimé 1 h après | 730 → 2 shard-heures | 3,11 USD | **−13,04 USD (−81 %)** | 0,18 | Hors vente, aucun événement `OrderConfirmed` (aucun consommateur aujourd'hui). Dépend d'un `terraform apply` avant chaque vente : à mettre dans le runbook de vente. |
| **Rétention des journaux à 7 jours** | 9,26 Go → 0,18 Go stockés | 15,86 USD | −0,29 USD au 12e mois, et le gain croît chaque mois | 0,73 | Plus d'historique au-delà de 7 jours : un audit lointain demanderait un export (S3 Glacier). |
| **Lambda en arm64** (Graviton, −20 % par Go-s) | calcul moins cher, moins de watts par vCPU | 16,13 USD | −0,02 USD | 0,76 | Gain négligeable hors pic. Il faut recompiler et retester les dépendances natives. |
| **Les trois ensemble** | | **2,81 USD** | −13,34 USD (−83 %) | **0,14** | |

Détail : `preuves-j4/A2-leviers.md`.

### Empreinte carbone : SCI par commande

On applique la formule **SCI = ((E × I) + M) / R**. R est la **commande de vente traitée** (50 000 par mois). Les commandes de la sonde consomment de l'énergie sans compter dans R, ce qui rend leur surcoût visible.

La méthode est celle de **Cloud Carbon Footprint** (CCF) : fichier `packages/aws/src/domain/AwsFootprintEstimationConstants.ts` (dernière modification le 2026-03-20) et document `microsite/docs/HowItWorks/Methodology.md`.

| Terme | Valeur et source |
|---|---|
| I, intensité du réseau électrique | **74 gCO2e/kWh** pour eu-west-3 (CCF, `EU_WEST_3 = 0,000074 tCO2e/kWh`) |
| E, calcul Lambda | vCPU-heures = Go-s × 1 024 / 1 792 / 3 600 (CCF : 1 vCPU par 1 792 Mo). Watts par vCPU : 0,74 à 3,5 en x86, 0,47 à 1,69 en Graviton2, à 50 % d'utilisation (valeur CCF par défaut). Mémoire : 0,000392 kWh par Go-heure. PUE : 1,135. |
| E, stockage | 1,2 Wh par To-heure (SSD), réplication × 2 pour DynamoDB (facteur CCF) |
| E, usages non mesurables (requêtes SQS et DynamoDB, shard Kinesis, ingestion des journaux) | au prorata du coût, comme le fait CCF : 0,0303 kWh par USD, ratio fixé sur la Lambda x86 de référence |
| M, fabrication | calcul seulement (comme CCF) : 1 200 kgCO2e par hôte de 64 vCPU sur 4 ans (35 040 h, durée CCF), soit 0,535 g par vCPU-heure. **Hypothèse** d'ordre de grandeur (jeux Teads et Boavizta). |

| Configuration | E (kWh/mois) | E × I | M | **SCI** |
|---|---:|---:|---:|---:|
| Toujours allumée | 4,56 (calcul) | | 1 562 g | **38,8 mgCO2e** |
| FlashTicket, avant | 0,511 | 37,8 g | 0,5 g | **0,77 mgCO2e** |
| FlashTicket, après les deux leviers appliqués | 0,102 | 7,6 g | 0,5 g | **0,16 mgCO2e** |

**Limites reconnues :**
- **Les quatre cinquièmes de E sont estimés au prorata du coût.** Le SCI de FlashTicket suit donc presque mécaniquement la facture : c'est la faiblesse de la méthode CCF pour les services managés, qui ne publient ni énergie ni utilisation.
- **74 g/kWh est une moyenne annuelle** reprise par CCF. L'intensité réelle du réseau français varie d'un facteur 2 à 3 selon l'heure et la saison (source horaire : RTE éCO2mix ou Electricity Maps). Une vente à 20 h en hiver émet plus que la moyenne.
- **M est une hypothèse.** Aucune donnée publique n'existe pour les hôtes Lambda.
- Le réseau (transferts dans la région) et la fabrication du stockage sont ignorés.
- Une région moins carbonée n'est pas forcément moins chère : Paris est à la fois peu carbonée et plus chère que l'Irlande (305 g/kWh selon CCF).

---

## Partie B : game day

### Plan de reprise et sauvegarde en place avant l'incident

`dr/PLAN.md` fixe :
- les objectifs : RPO 5 min, RTO 30 min ;
- la stratégie : sauvegarde et restauration, plus reconstruction par le code ;
- la protection de chaque composant ;
- les rôles, la procédure et la méthode de mesure.

Ce qui était en place avant l'incident :
- **PITR activée sur `orders`** dans Terraform (`preuves-j4/B0-plan-pitr.txt`), pour AWS. LocalStack (édition communautaire) répond `UnknownOperationException` à `CreateBackup` et `RestoreTableToPointInTime` : c'est vérifié, pas supposé.
- **`dr/backup.sh`**, une sauvegarde logique faite par un scan complet toutes les 60 s, copiée dans un second dossier. Elle tournait depuis **11:10:41 UTC**, et trois sauvegardes étaient réussies avant l'injection (`preuves-j4/B1-sauvegardes.log`). Le commit `181d8b2` est lui aussi antérieur à l'incident.

### Rôles

| Rôle | Tenu par |
|---|---|
| Injecteur | `dr/inject.sh`, avec un délai tiré au hasard entre 60 et 120 s. Son journal n'a été lu qu'après la déclaration de l'incident. |
| Opérateur | binôme |
| Scribe | binôme ; tous les scripts horodatent en UTC |
| Observateur | formateur |

### Chronologie (UTC)

| Heure | t | Événement | Preuve |
|---|---|---|---|
| 11:10:41 | | sauvegardes toutes les 60 s et témoin de bout en bout toutes les 10 s démarrés | B1, B2 |
| 11:12:08 | | charge k6 démarrée (20 req/s) | B3 |
| 11:12:41 | | premier témoin perdu, **avant** l'injection : LocalStack sature sous la charge (« Execution environment timed out during startup »). C'est un faux positif. | B2 |
| 11:12:44 | | dernière sauvegarde réussie : `orders-20261204T111244Z`, 6 890 commandes | B1 |
| **11:14:22** | **0** | **INJECTION : table `orders` supprimée** (6 911 lignes) | B4 |
| 11:15:20 | | témoin lancé, perdu ; la ligne `KO ALERTE` est écrite à la fin de son attente | B2 |
| 11:15:21 | 59 s | la sauvegarde suivante échoue (`ResourceNotFoundException`) | B1 |
| **11:16:44** | **2 min 22 s** | **alerte reçue, incident déclaré** | B5 |
| 11:16:45 | | sauvegardes gelées (`dr/backup.sh` arrêté), pour ne pas écraser la dernière bonne sauvegarde | B5 |
| 11:16:52 | | diagnostic : `describe-table` répond `ResourceNotFoundException` | B5 |
| 11:16:53 | | `dr/restore.sh orders-20261204T111244Z.json.gz` | B6 |
| 11:17:07 | +14 s | table recréée par `terraform apply` | B6 |
| 11:18:02 | +69 s | 6 890 commandes rechargées (276 lots de 25, 8 en parallèle) | B6 |
| 11:18:03 | +70 s | redrive de la DLQ vers la file | B6 |
| 11:18:42 | | témoin de nouveau OK | B2 |
| 11:19:02 | | `dr/verify.sh` **ROUGE** : bogue du test, pas de la restauration (voir plus bas) | B7 |
| **11:19:27** | **5 min 05 s** | `dr/verify.sh` **VERT** : les 6 890 commandes de la sauvegarde sont présentes, et `make smoke` passe | B7-2 |
| 12:10:55 | | second redrive : 2 commandes du game day étaient arrivées en DLQ 8 s **après** le premier redrive ; elles sont récupérées (`CONFIRMED`) | B5, B9 |

### RTO mesuré : 5 min 05 s, pour un objectif de 30 min

Le RTO va de l'injection jusqu'au test de vérification au vert. Il se décompose ainsi :
- **2 min 22 s de détection.**
- **25 s** de la déclaration au démarrage de la restauration.
- **70 s de restauration**, dont 14 s pour Terraform et 55 s de rechargement.
- **84 s jusqu'au vert.** Ce délai comprend la correction d'un bogue du test de fumée : `--query Count` renvoie un compte par page dès que la table dépasse 1 Mo, et la comparaison échouait. La cause est corrigée dans `scripts/smoke.sh`.

La détection est le poste le plus long. Le témoin attend 20 s par essai et en exige deux de suite, et LocalStack saturé ralentissait chaque appel. Sur AWS, une restauration PITR prend de quelques minutes à des dizaines de minutes : il faut la mesurer, car c'est elle qui menacerait les 30 min.

### RPO mesuré : 98 s de fenêtre exposée, 19 commandes perdues

`dr/rpo.sh` (`preuves-j4/B8-rpo.txt`, puis `B9-rpo-apres-second-redrive.txt`) attend que la file soit vide, puis compare deux ensembles :
- les commandes acceptées par create-order depuis le début du test, lues dans le journal `commande acceptée` ;
- les commandes présentes dans `orders`.

Il exclut les doublons volontaires du test de fumée, mais seulement si une commande portant la même clé est bien dans la table.

| Mesure | Valeur |
|---|---|
| Commandes acceptées pendant le game day | 818, dont 8 doublons volontaires (mesure B8) |
| **Fenêtre exposée** (injection − début de la dernière sauvegarde) | **98 s**, pour un objectif de 5 min |
| **Commandes perdues** | **19**, toutes acceptées entre 11:12:34 et 11:12:35, et écrites dans la table entre 11:12:46 et 11:13:02 (journal `commande traitée`) : après le début du scan de 11:12:44, avant l'injection |
| dont **masquées par l'idempotence** | **9** : leur message a été relivré, process-order a trouvé la clé `DONE` dans `idempotency` (table intacte) et a conclu à un doublon |
| Commandes en transit pendant la panne | 0 perdue, mais 2 ont demandé un second redrive. Elles ont échoué une 3e fois à 11:17:11, 4 s après la recréation de la table (pas encore prête), et sont arrivées en DLQ vers 11:18:11, soit 8 s après le premier redrive. La première mesure (B8) les comptait comme perdues : 21. |

Ces 19 commandes ont bien été perdues. Le RPO cible n'est pas « zéro perte » mais « au plus 5 minutes de données ». La fenêtre de 98 s le respecte, mais elle dépasse l'intervalle prévu de 60 s : sous charge, le scan de 11:13:46 n'avait pas fini quand la table a disparu.

### Retour d'expérience

**Ce qui a marché :**
- **La sauvegarde existait avant l'incident.**
- **La reconstruction par Terraform a pris 14 s.**
- **La file a joué son rôle de tampon** : aucune commande en transit n'a été perdue.
- **Le critère de fin était un test.** C'est grâce à lui qu'on a vu le bogue du test de fumée, au lieu de déclarer la reprise sur la foi d'un compteur.

**Ce qui n'a pas marché :**
1. **Personne n'aurait été prévenu en production.** create-order répond toujours 202 et la sonde du jour 3 ne regarde que ce code, donc le SLO restait vert pendant que plus aucune commande n'était enregistrée. Seul le témoin de bout en bout, écrit pour le game day, a détecté la panne.
2. **L'idempotence masque des pertes.** Une clé `DONE` survit à la commande qu'elle protège : un client qui réessaie reçoit un 202, et sa commande n'existe pas.
3. **La sauvegarde en boucle aurait écrasé la bonne sauvegarde.** Après la recréation de la table vide, le scan suivant serait devenu « la dernière sauvegarde ». Le gel des sauvegardes, prévu dans le plan, l'a évité.
4. **Le faux positif de 11:12:41.** Sous charge, LocalStack sature et le témoin perd une commande avant toute panne.
5. **La sauvegarde ralentit sous charge.** Son intervalle effectif s'allonge, et la fenêtre exposée aussi.
6. **Un seul redrive ne suffit pas.** Les messages encore en réessai arrivent en DLQ jusqu'à 3 × 60 s après la reprise : 2 commandes ont failli être comptées comme perdues. `dr/PLAN.md` impose désormais un second redrive une fois la file vide.

**Actions correctives** (probabilité × impact, de 1 à 3) :

| Risque | Score | Action |
|---|---|---|
| Panne du traitement invisible (point 1) | 3 × 3 = 9 | SLO de bout en bout : la sonde vérifie que sa commande arrive dans `orders`. Alarme DLQ > 0 et alarme sur l'âge du plus vieux message de la file. |
| Table supprimée par erreur | 2 × 3 = 6 | `deletion_protection_enabled = true` sur `orders`, et un refus de `dynamodb:DeleteTable` pour les rôles humains. Non appliqué aujourd'hui pour garder le game day rejouable ; à faire avant la production. |
| Perte masquée par l'idempotence (point 2) | 2 × 3 = 6 | Écrire la commande et la clé `DONE` dans une même transaction (`TransactWriteItems`). Sinon, quand la clé est `DONE`, vérifier que la commande existe et la réécrire si elle manque. |
| Écrasement de la bonne sauvegarde (point 3) | 1 × 3 = 3 | Sur AWS : PITR à un horodatage choisi, donc le problème disparaît. En local : la sauvegarde refuse d'écrire si le nombre de lignes chute de plus de 50 %. |

---

## Partie C : deux leviers appliqués

### Ce qui a changé (commit `4dc4157`)

**Levier 1 : Kinesis seulement pendant la vente.**
- La variable `sales_stream_enabled` (`false` par défaut) crée le stream avec `count`. Un bloc `moved` conserve l'adresse existante.
- Hors vente, `STREAM_NAME` n'est pas transmis à process-order, et le droit `kinesis:PutRecord` disparaît de son rôle, ce qui est aussi un gain de moindre privilège.
- process-order ne publie que si `STREAM_NAME` est défini. Un test unitaire a été ajouté : 8 tests sur 8 passent.
- Pour une vente : `terraform apply -var sales_stream_enabled=true` 1 h avant, puis le même apply sans la variable 1 h après.

**Levier 2 : journaux gardés 7 jours.**
- Les groupes `/aws/lambda/create-order` et `/aws/lambda/process-order` sont déclarés dans Terraform avec `retention_in_days = 7` (variable `log_retention_days`).
- Ils sont créés **avant** les fonctions (`depends_on`) : sinon Lambda les crée lui-même, sans rétention, à la première invocation.
- Les deux groupes existants ont été importés une fois (`terraform import`).
- L'endpoint `logs` a été ajouté au fournisseur.

**Plan relu** (`preuves-j4/C1-plan-leviers.txt`) : 0 ajout, 4 modifications, 1 suppression. Le détail :
- rétention 0 → 7 sur les deux groupes ;
- `PublishSale` retiré de la politique de process-order ;
- `STREAM_NAME` retiré et nouveau code pour process-order ;
- stream `flashticket-sales[0]` détruit.

L'apply s'est terminé sans écart : un nouveau `plan -detailed-exitcode` renvoie 0.

**Écart constaté pendant l'apply.** Terraform a détruit le stream en parallèle de la mise à jour de process-order. Pendant environ 1 min (11:43-11:44), l'ancienne version a échoué **73 fois** sur `PutRecord` avec « stream not found ». Les messages ont été rejoués avec succès et aucun n'est arrivé en DLQ. La leçon : retirer d'abord la publication, puis supprimer le stream dans un second apply, et jamais pendant une vente.

### Non-régression : k6 et `make smoke`

**Conditions de mesure, identiques avant et après :**
- Le cluster k3d est arrêté pendant k6.
- Une première passe k6 sert de chauffe ; c'est la seconde, conteneurs chauds, qui est mesurée.

Pourquoi ces conditions : avec k3d allumé, LocalStack démarre des dizaines de conteneurs Lambda en parallèle et le processeur de la VM Docker ne suit plus. Le journal dit « Execution environment timed out during startup », et le mock Kinesis dit « CPU is probably starving ». Une passe faite dans ces conditions donnait 69 % d'échecs et un p95 de 60 s : c'est une limite de l'émulateur, pas de l'architecture. La passe de chauffe sans k3d donnait 0 % d'échecs mais un p95 de 3,5 s, encore marqué par les démarrages à froid (`C0-k6-avant-chauffe-summary.json`).

| Phase mesurée (20 req/s, 150 s) | Avant (`C0`) | Après (`C3`) | SLO et seuils du jour 3 | Verdict |
|---|---:|---:|---|---|
| Requêtes en échec | 0 % | 0 % | disponibilité 99,9 %, soit < 0,1 % d'échecs | tenu |
| p95 | 13,8 ms | 14,0 ms | < 2 000 ms (seuil k6) | tenu |
| Médiane | 9,2 ms | 9,2 ms | | |
| Commandes acceptées | 3 308 | 3 307 | | |
| Itérations abandonnées par k6 | 7 | 7 | | |

Les leviers ne touchent pas le chemin de create-order : la latence est identique, à la mesure près.

**`make smoke` complet : au vert** (`preuves-j4/C4-smoke.txt`) :
- requête valide : 202 ;
- requête sans clé : 400 ;
- 5 envois de la même clé : 1 commande ;
- message empoisonné : en DLQ après 178 s.

Une première tentative, lancée tout de suite après les deux passes k6, était rouge (`C4-smoke-file-pleine.txt`). La file contenait plus de 3 000 messages en attente, et process-order les traite à environ 8,5 messages par seconde (vidange mesurée : 3 118 → 2 768 en 40 s). Le test de fumée passait derrière cette file. Relancé une fois la file vide, il est vert. C'est aussi un constat de performance, repris dans la revue.

### Tableau avant / après, recalculé depuis la configuration appliquée

Le recalcul utilise `python3 cost/estimate.py preuves-j4/state-apres.json`, sur l'état réellement appliqué (`preuves-j4/C5-apres.md`).

| Poste | Avant (état du jour 3) | Estimé en partie A (2 leviers) | **Recalculé (état appliqué)** |
|---|---:|---:|---:|
| Kinesis : shard-heures | 13,07 | 0,04 | **0,04** |
| Kinesis : PUT | 0,01 | 0,00 | 0,00 |
| CloudWatch Logs : stockage | 0,29 | 0,01 | **0,01** |
| CloudWatch Logs : ingestion | 0,46 | 0,46 | 0,46 |
| DynamoDB : PITR | — | — | **0,35** |
| Lambda, SQS, écritures DynamoDB | 2,32 | 2,32 | 2,32 |
| **Total mensuel** | **16,15 USD** | **2,82 USD** | **3,17 USD** |
| Pour 1 000 commandes de vente | 0,323 USD | 0,056 USD | 0,063 USD |
| SCI | 0,77 mgCO2e | 0,14 mgCO2e | **0,16 mgCO2e** |

**Écart entre l'estimé et le recalculé : +0,35 USD.** Il vient entièrement de la **PITR**, ajoutée en partie B pour le plan de reprise et absente de l'estimation de la partie A. Le même poste, ajouté à l'énergie de stockage et au prorata du coût, explique l'écart de SCI (+0,02 mg). Les deux leviers eux-mêmes donnent exactement le gain estimé, puisque le modèle et les mesures sont les mêmes. L'écart qui compte vraiment est ailleurs : le gain de 81 % repose sur l'hypothèse que le stream n'est allumé que 2 h par mois. Un oubli de le supprimer après la vente ramène la facture à 16 USD.

---

## Arbitrages

**Refusé : réduire la sonde de 5 s à 60 s.** C'est pourtant le plus gros gisement restant : les 525 600 commandes synthétiques coûtent environ **2,10 USD par mois sur 3,17** (écritures DynamoDB, SQS, journaux).
- Avec 1 appel par minute, la fenêtre de 5 min de l'alerte de brûlage du jour 3 ne contient que 5 échantillons. Une seule erreur y pèse 20 %, bien au-dessus du seuil de 1,44 % : l'alerte deviendrait du bruit.
- La bonne réponse est de **ne plus écrire de vraies commandes** : une sonde marquée, que process-order valide puis supprime, ou un `eventId` de test purgé par un TTL. Cela demande du code et une revue, et ce n'est pas un réglage.

**Gardé malgré son coût : la PITR** (+0,35 USD, +11 % de la facture). Sans elle, le RPO de 5 min est intenable sur AWS : la seule autre option serait une sauvegarde quotidienne, avec un RPO de 24 h.

**Rétention de 7 jours, et non 1.** Le game day a montré qu'on relit les journaux bien après les faits : le RPO a été mesuré 20 min plus tard, et un retour d'expérience se rédige sur plusieurs jours. Passer de 7 à 1 jour ne ferait gagner que 0,01 USD.

**Non appliqué : arm64.** Le gain est de 0,02 USD par mois à ce volume, pour un risque : recompiler, retester, et vérifier les dépendances natives de create-order. On le reprendra si le volume réel est multiplié par 100.

**Non réduit : la mémoire des fonctions.** Elle est déjà au minimum de 128 Mo. L'augmenter pourrait réduire la durée de process-order (plus de processeur alloué) et le goulot de consommation ; c'est à mesurer, pas à supposer.

**Accepté : le risque du stream absent hors vente.** Aujourd'hui personne ne lit ces événements. Le jour où un consommateur existera (analytique, facturation), il faudra soit un stream permanent, soit Kinesis à la demande, plus cher hors vente (0,048 USD par heure de stream, soit 35 USD par mois).

---

## Revue d'architecture : les 12 questions, appliquées à notre dépôt

Chaque réponse cite une preuve. Une réponse sans preuve est classée comme risque.

| Pilier | Question | Réponse et preuve |
|---|---|---|
| Excellence opérationnelle | Peut-on reconstruire l'environnement avec le seul dépôt ? Où est le runbook ? | **Oui** : `make rebuild` reconstruit tout en 1 min 46 s, tests au vert en 4 min 59 s (`preuves-j3/A5-reconstruction.txt`). Aujourd'hui, la table a été recréée en 14 s. Runbooks : `flashticket-gitops/runbooks/orders-slo.md` et `dr/PLAN.md`. **Risque** : l'état Terraform est local (`*.tfstate` ignoré par Git), donc perdre le poste revient à perdre l'état. |
| | Comment voit-on qu'un déploiement a échoué, et comment revient-on en arrière ? | Plateforme : Argo CD passe en **Degraded** en 92 s et `git revert` rétablit (REPORT-j3, `preuves-j3/B6-revert.txt`). Fonctions : `terraform apply` sans déploiement progressif ; on revient en arrière par `git revert` puis apply. **Risque** : un mauvais code de process-order se voit seulement à la DLQ, et personne n'est alerté. |
| Sécurité | Quelles identités peuvent supprimer des données ? Où sont les secrets ? | process-order : `PutItem` sur `orders`, sans `DeleteItem` (`infra/modules/functions/main.tf`). create-order : `sqs:SendMessage` seulement. **Les opérateurs humains peuvent supprimer la table** : le game day l'a fait d'une commande. Secrets : `.env` ignoré par Git. **Risque** : le mot de passe admin de Grafana est en clair dans `flashticket-gitops/values/kube-prometheus-stack.yaml`. |
| | Quel flux entre segments, ou quelle politique IAM avec un `*`, n'est pas justifié ? | Actions de journalisation sur `arn:aws:logs:*:*:log-group:/aws/lambda/*` : chaque fonction peut écrire dans les journaux de toutes les autres, alors qu'il faudrait viser son propre groupe, désormais connu de Terraform. Sortie 443 vers `0.0.0.0/0` depuis le segment applicatif : marquée `shortcut` dans `network/main.tf`, faute de VPC endpoints. Function URL de create-order en `authorization_type = "NONE"`. |
| Fiabilité | Que se passe-t-il quand une dépendance est lente ? Le plan de reprise est-il testé ? | La file absorbe les à-coups : create-order ne dépend que de SQS. Le timeout de 10 s et la visibilité de 60 s garantissent qu'un message lent est rejoué, pas perdu. Plan testé aujourd'hui : RTO de 5 min 05 s, RPO de 98 s. **Risque** : quand LocalStack sature, le témoin et la sauvegarde ralentissent avec lui. |
| | Que devient un message qui échoue toujours ? Qui est prévenu quand la DLQ se remplit ? | Il part en DLQ après 3 réceptions (178 s dans `C4-smoke.txt`), et `dr/restore.sh` le redirige vers la file. **Personne n'est prévenu** : aucune alarme sur la DLQ. C'est le risque n° 1, voir les actions correctives. |
| Performance | Quel est le premier goulot à 10 fois la charge ? | **La consommation.** process-order vide la file à environ 8,5 messages par seconde (mesuré). Le pic du sujet est de 83 commandes par seconde : la file grossirait d'environ 75 messages par seconde pendant les 10 min du pic, soit environ 45 000 messages, et leur traitement prendrait environ 1 h 30 sur LocalStack. Sur AWS, le mapping SQS augmente le nombre de sondeurs, et la limite devient la concurrence Lambda du compte (1 000 par défaut) ou DynamoDB. |
| | Le cold start est-il mesuré, la concurrence du consommateur limitée ? | Mesuré sous LocalStack seulement : la passe à froid a un p95 de 3,5 s et un maximum de 32 s, la passe chaude un p95 de 14 ms (`C0`). **Aucune limite de concurrence** (`scaling_config.maximum_concurrency` absent du mapping). Sans risque pour DynamoDB à la demande, mais à fixer si une base relationnelle arrive. |
| Coûts | Quel est le coût hors événement et quel poste domine ? | Avant : 16,15 USD par mois, dont 81 % pour le shard Kinesis. Après : 3,17 USD, dont les écritures DynamoDB (1,28 USD), elles-mêmes dues à 91 % à la sonde. La plateforme d'observabilité coûterait 127,90 USD sur EKS. |
| | Qu'est-ce qui tourne et se paie entre deux événements de vente ? | La sonde (525 600 commandes par mois), le sondage SQS du mapping (657 000 requêtes par mois), la PITR et le cluster d'observabilité. Le shard Kinesis n'y est plus. |
| Durabilité | Quelles ressources restent allouées sans servir, dans quelle région ? | Région eu-west-3 (Paris, 74 g/kWh, l'un des réseaux les moins carbonés d'Europe). **Le VPC à trois segments du jour 1 ne sert à rien** dans l'architecture serverless : aucune fonction n'y est attachée. Il est gratuit tant qu'il n'a ni NAT ni adresse IP, mais c'est du code à maintenir. Le cluster d'observabilité tourne 24 h/24. |
| | La rétention des journaux et des données est-elle justifiée ? | Journaux : 7 jours, justifié ci-dessus (c'était illimité). `idempotency` : TTL de 24 h, justifié. **`orders` n'a aucune rétention** : à fixer avec le métier (obligations comptables) et à archiver hors de DynamoDB. DLQ : 4 jours par défaut, à porter à 14 pour laisser le temps d'analyser. Prometheus : 2 jours. |

---

## Clôture du module

1. **La décision d'architecture que nous prendrions différemment : l'idempotence séparée de la commande.** process-order fait trois écritures successives : la clé passe à `IN_PROGRESS`, la commande est écrite dans `orders`, puis la clé passe à `DONE`. Les deux tables vivent donc indépendamment. Au game day, la table `orders` a été effacée, mais pas la table `idempotency`. Les clés `DONE` ont ensuite fait ignorer comme doublons des commandes qui n'existaient plus : **9 des 19 commandes perdues l'ont été sans aucune trace**, et il a fallu écrire `dr/rpo.sh` pour les retrouver. Nous écririons aujourd'hui la commande et sa clé `DONE` dans une seule transaction (`TransactWriteItems`). Mieux encore, nous mettrions la clé d'idempotence dans `orders` elle-même, avec une écriture conditionnelle. Ainsi, une restauration ramène les deux ensemble, et une commande effacée ne peut plus être prise pour un doublon.
2. **La compétence du module que nous jugeons la moins acquise : l'estimation de l'empreinte carbone.** Nous savons appliquer la formule SCI, trouver les coefficients et citer nos sources. Mais nous ne mesurons presque rien nous-mêmes : la majeure partie de E est estimée au prorata du coût, et M repose sur une hypothèse de 1 200 kg par serveur. Si on nous demandait de défendre le chiffre de 0,16 mgCO₂e par commande à ±50 % près, nous ne saurions pas le faire. Pour progresser, il faudrait refaire le calcul avec les données du Customer Carbon Footprint Tool d'AWS sur un vrai compte, puis comparer.

---

## Rejouer

```bash
python3 cost/estimate.py <(terraform -chdir=infra/envs/dev show -json)        # coût et SCI de la config appliquée
bash dr/backup.sh &                                    # sauvegardes toutes les 60 s (ONCE=1 pour une seule)
bash dr/watch.sh                                       # témoin de bout en bout
DELAI=90 bash dr/inject.sh                             # injecteur
bash dr/restore.sh dr/backups/orders-<horodatage>.json.gz && bash dr/verify.sh dr/backups/orders-<horodatage>.json.gz
bash dr/rpo.sh <début du test> <heure d'injection> dr/backups/orders-<horodatage>.json.gz
terraform -chdir=infra/envs/dev apply -var sales_stream_enabled=true   # ouverture d'une vente
```
