Configuration : {"shards_permanents": 1, "retention_j": {"create-order": 0, "process-order": 0}, "memoire_mo": {"create-order": 128, "process-order": 128}, "archi": {"create-order": "x86_64", "process-order": "x86_64"}, "pitr": false}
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
| Kinesis : shard-heures (24 h/24) | 730 | h | 13.07 |
| Kinesis : PUT | 575 600 | unités | 0.01 |
| CloudWatch Logs : ingestion | 0.77 | Go | 0.46 |
| CloudWatch Logs : stockage (sans limite) | 9.26 | Go | 0.29 |
| **Total** | | | **16.15** |

Énergie E = 0.511 kWh/mois ; E x I = 37.8 gCO2e ; M = 0.5 gCO2e ; R = 50000 commandes de vente ; **SCI = 0.77 mgCO2e par commande**
Coût par commande de vente : 0.323 USD pour 1 000 commandes

### Référence toujours allumée (dimensionnée pour le pic)

| Poste | Quantité | Unité | Coût mensuel (USD) |
|---|---:|---|---:|
| EC2 : 2 x c6g.large 24 h/24 | 1 460 | h | 118.26 |
| ALB : heures et 1 LCU | 730 | h | 25.45 |
| SQS : envois, suppressions, sondage du mapping | 1 808 200 | requêtes | 0.72 |
| DynamoDB : écritures à la demande | 1 726 800 | WRU | 1.28 |
| DynamoDB : stockage orders (25 premiers Go gratuits) | 1.47 | Go | 0.00 |
| Kinesis : shard-heures (24 h/24) | 730 | h | 13.07 |
| Kinesis : PUT | 575 600 | unités | 0.01 |
| CloudWatch Logs : ingestion | 0.77 | Go | 0.46 |
| CloudWatch Logs : stockage (sans limite) | 9.26 | Go | 0.29 |
| **Total** | | | **159.54** |

Calcul toujours allumé : E = 4.56 kWh, M = 1562 gCO2e ; **SCI = 38.8 mgCO2e par commande** ; coût pour 1 000 commandes : 3.191 USD
Plateforme d'observabilité du jour 3 si elle tournait sur AWS (EKS + 2 t4g.medium, hors Terraform) : 127.90 USD/mois
