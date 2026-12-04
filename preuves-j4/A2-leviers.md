## Levier kinesis-vente
Configuration : {"shards_permanents": 0, "retention_j": {"create-order": 0, "process-order": 0}, "memoire_mo": {"create-order": 128, "process-order": 128}, "archi": {"create-order": "x86_64", "process-order": "x86_64"}, "pitr": false}
Leviers simulés : kinesis-vente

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
| Kinesis : shard-heures (fenêtre de vente) | 2.00 | h | 0.04 |
| Kinesis : PUT | 50 000 | unités | 0.00 |
| CloudWatch Logs : ingestion | 0.77 | Go | 0.46 |
| CloudWatch Logs : stockage (sans limite) | 9.26 | Go | 0.29 |
| **Total** | | | **3.11** |

Énergie E = 0.116 kWh/mois ; E x I = 8.6 gCO2e ; M = 0.5 gCO2e ; R = 50000 commandes de vente ; **SCI = 0.18 mgCO2e par commande**
Coût par commande de vente : 0.062 USD pour 1 000 commandes

## Levier journaux-7j
Configuration : {"shards_permanents": 1, "retention_j": {"create-order": 7, "process-order": 7}, "memoire_mo": {"create-order": 128, "process-order": 128}, "archi": {"create-order": "x86_64", "process-order": "x86_64"}, "pitr": false}
Leviers simulés : journaux-7j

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
| CloudWatch Logs : stockage (7 j) | 0.18 | Go | 0.01 |
| **Total** | | | **15.86** |

Énergie E = 0.484 kWh/mois ; E x I = 35.8 gCO2e ; M = 0.5 gCO2e ; R = 50000 commandes de vente ; **SCI = 0.73 mgCO2e par commande**
Coût par commande de vente : 0.317 USD pour 1 000 commandes

## Levier arm64
Configuration : {"shards_permanents": 1, "retention_j": {"create-order": 0, "process-order": 0}, "memoire_mo": {"create-order": 128, "process-order": 128}, "archi": {"create-order": "arm64", "process-order": "arm64"}, "pitr": false}
Leviers simulés : arm64

### FlashTicket serverless, mois type

| Poste | Quantité | Unité | Coût mensuel (USD) |
|---|---:|---|---:|
| Lambda create-order : calcul (128 Mo, arm64) | 1 367 | Go-s | 0.02 |
| Lambda create-order : requêtes | 575 600 | appels | 0.12 |
| Lambda process-order : calcul (128 Mo, arm64) | 4 245 | Go-s | 0.06 |
| Lambda process-order : requêtes | 530 600 | appels | 0.11 |
| SQS : envois, suppressions, sondage du mapping | 1 808 200 | requêtes | 0.72 |
| DynamoDB : écritures à la demande | 1 726 800 | WRU | 1.28 |
| DynamoDB : stockage orders (25 premiers Go gratuits) | 1.47 | Go | 0.00 |
| Kinesis : shard-heures (24 h/24) | 730 | h | 13.07 |
| Kinesis : PUT | 575 600 | unités | 0.01 |
| CloudWatch Logs : ingestion | 0.77 | Go | 0.46 |
| CloudWatch Logs : stockage (sans limite) | 9.26 | Go | 0.29 |
| **Total** | | | **16.13** |

Énergie E = 0.510 kWh/mois ; E x I = 37.7 gCO2e ; M = 0.5 gCO2e ; R = 50000 commandes de vente ; **SCI = 0.76 mgCO2e par commande**
Coût par commande de vente : 0.323 USD pour 1 000 commandes

## Trois leviers ensemble
Configuration : {"shards_permanents": 0, "retention_j": {"create-order": 7, "process-order": 7}, "memoire_mo": {"create-order": 128, "process-order": 128}, "archi": {"create-order": "arm64", "process-order": "arm64"}, "pitr": false}
Leviers simulés : arm64, journaux-7j, kinesis-vente

### FlashTicket serverless, mois type

| Poste | Quantité | Unité | Coût mensuel (USD) |
|---|---:|---|---:|
| Lambda create-order : calcul (128 Mo, arm64) | 1 367 | Go-s | 0.02 |
| Lambda create-order : requêtes | 575 600 | appels | 0.12 |
| Lambda process-order : calcul (128 Mo, arm64) | 4 245 | Go-s | 0.06 |
| Lambda process-order : requêtes | 530 600 | appels | 0.11 |
| SQS : envois, suppressions, sondage du mapping | 1 808 200 | requêtes | 0.72 |
| DynamoDB : écritures à la demande | 1 726 800 | WRU | 1.28 |
| DynamoDB : stockage orders (25 premiers Go gratuits) | 1.47 | Go | 0.00 |
| Kinesis : shard-heures (fenêtre de vente) | 2.00 | h | 0.04 |
| Kinesis : PUT | 50 000 | unités | 0.00 |
| CloudWatch Logs : ingestion | 0.77 | Go | 0.46 |
| CloudWatch Logs : stockage (7 j) | 0.18 | Go | 0.01 |
| **Total** | | | **2.81** |

Énergie E = 0.088 kWh/mois ; E x I = 6.5 gCO2e ; M = 0.5 gCO2e ; R = 50000 commandes de vente ; **SCI = 0.14 mgCO2e par commande**
Coût par commande de vente : 0.056 USD pour 1 000 commandes
