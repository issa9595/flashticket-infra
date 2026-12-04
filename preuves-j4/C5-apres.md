Configuration : {"shards_permanents": 0, "retention_j": {"create-order": 7, "process-order": 7}, "memoire_mo": {"create-order": 128, "process-order": 128}, "archi": {"create-order": "x86_64", "process-order": "x86_64"}, "pitr": true}
Leviers simulés : aucun (configuration appliquée)

### FlashTicket serverless, mois type

| Poste | Quantité | Unité | Coût mensuel (USD) |
|---|---:|---|---:|
| Lambda create-order : calcul (128 Mo, x86_64) | 1 367 | Go-s | 0.02 |
| Lambda create-order : requêtes | 575 600 | appels | 0.12 |
| Lambda process-order : calcul (128 Mo, x86_64) | 4 245 | Go-s | 0.07 |
| Lambda process-order : requêtes | 530 600 | appels | 0.11 |
| SQS : envois, suppressions, sondage du mapping | 1 808 200 | requêtes | 0.72 |
| DynamoDB : écritures à la demande | 1 726 800 | WRU | 1.28 |
| DynamoDB : stockage orders (25 premiers Go gratuits) | 1.47 | Go | 0.00 |
| DynamoDB : PITR de orders | 1.47 | Go | 0.35 |
| Kinesis : shard-heures (fenêtre de vente) | 2.00 | h | 0.04 |
| Kinesis : PUT | 50 000 | unités | 0.00 |
| CloudWatch Logs : ingestion | 0.77 | Go | 0.46 |
| CloudWatch Logs : stockage (7 j) | 0.18 | Go | 0.01 |
| **Total** | | | **3.17** |

Énergie E = 0.102 kWh/mois ; E x I = 7.6 gCO2e ; M = 0.5 gCO2e ; R = 50000 commandes de vente ; **SCI = 0.16 mgCO2e par commande**
Coût par commande de vente : 0.063 USD pour 1 000 commandes

### Référence toujours allumée (dimensionnée pour le pic)

| Poste | Quantité | Unité | Coût mensuel (USD) |
|---|---:|---|---:|
| EC2 : 2 x c6g.large 24 h/24 | 1 460 | h | 118.26 |
| ALB : heures et 1 LCU | 730 | h | 25.45 |
| SQS : envois, suppressions, sondage du mapping | 1 808 200 | requêtes | 0.72 |
| DynamoDB : écritures à la demande | 1 726 800 | WRU | 1.28 |
| DynamoDB : stockage orders (25 premiers Go gratuits) | 1.47 | Go | 0.00 |
| DynamoDB : PITR de orders | 1.47 | Go | 0.35 |
| Kinesis : shard-heures (fenêtre de vente) | 2.00 | h | 0.04 |
| Kinesis : PUT | 50 000 | unités | 0.00 |
| CloudWatch Logs : ingestion | 0.77 | Go | 0.46 |
| CloudWatch Logs : stockage (7 j) | 0.18 | Go | 0.01 |
| **Total** | | | **146.57** |

Calcul toujours allumé : E = 4.56 kWh, M = 1562 gCO2e ; **SCI = 38.1 mgCO2e par commande** ; coût pour 1 000 commandes : 2.931 USD
Plateforme d'observabilité du jour 3 si elle tournait sur AWS (EKS + 2 t4g.medium, hors Terraform) : 127.90 USD/mois
