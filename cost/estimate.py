#!/usr/bin/env python3
"""Coût mensuel et SCI de FlashTicket, calculés depuis l'état Terraform APPLIQUÉ (terraform show -json).

    terraform -chdir=infra/envs/dev show -json > state.json
    python3 cost/estimate.py state.json                          # configuration appliquée
    python3 cost/estimate.py state.json --levier kinesis-vente   # estimation d'un levier avant de l'appliquer
Leviers : kinesis-vente, journaux-7j, arm64. Toutes les hypothèses sont ci-dessous, avec leur source.
"""
import json
import sys

# --- Prix USD, région eu-west-3 (Paris), à la demande. Relevés le 2026-12-04 dans l'API publique AWS Price List :
# https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/<service>/current/eu-west-3/index.json
# (publicationDate 2026-11-25 pour Lambda, SQS, DynamoDB, Kinesis, CloudWatch, ELB ; EKS 2026-11-11)
# et pour EC2 : https://b0.p.awsstatic.com/pricing/2.0/meteredUnitMaps/ec2/USD/current/ec2-ondemand-without-sec-sel/EU%20(Paris)/Linux/index.json
# Offre gratuite ignorée, sauf les 25 premiers Go de stockage DynamoDB (palier de prix permanent, pas l'essai de 12 mois).
PRIX = {
    "lambda_requete": 0.20 / 1e6,            # AWSLambda : Total Requests (x86 et ARM)
    "lambda_gbs_x86": 0.0000166667,          # AWSLambda : Total Compute, palier 1
    "lambda_gbs_arm": 0.0000133334,          # AWSLambda : Total Compute for ARM, palier 1
    "sqs_requete": 0.40 / 1e6,               # AWSQueueService : standard, palier 1
    "ddb_wru": 0.7423 / 1e6,                 # AmazonDynamoDB : write request unit, à la demande
    "ddb_go_mois": 0.29715,                  # AmazonDynamoDB : stockage au-delà de 25 Go
    "ddb_pitr_go_mois": 0.23772,             # AmazonDynamoDB : stockage PITR
    "kinesis_shard_h": 0.0179,               # AmazonKinesis : provisioned shard-hour
    "kinesis_put_unite": 0.0173 / 1e6,       # AmazonKinesis : PUT payload unit (25 Ko)
    "logs_ingestion_go": 0.5985,             # AmazonCloudWatch : ingestion, classe Standard
    "logs_stockage_go_mois": 0.0315,         # AmazonCloudWatch : stockage des journaux
    "c6g_large_h": 0.081,                    # EC2 : c6g.large Linux (2 vCPU Graviton2, 4 Gio)
    "t4g_medium_h": 0.0376,                  # EC2 : t4g.medium Linux
    "alb_h": 0.02646,                        # AWSELB : Application Load Balancer-hour
    "alb_lcu_h": 0.0084,                     # AWSELB : LCU-hour
    "eks_cluster_h": 0.10,                   # AmazonEKS : cluster usage
}

# --- Scénario du TD (slide 7) : 1 vente par mois, 10 min de pic à 5 000 commandes/min, trafic quasi nul le reste du temps.
HEURES = 730                                 # mois AWS de facturation
COMMANDES_VENTE = 10 * 5000                  # 50 000 commandes de vente
SONDE_INTERVALLE_S = 5                       # orders-probe (jour 3) : 1 commande synthétique toutes les 5 s, 24 h/24
COMMANDES_SONDE = HEURES * 3600 // SONDE_INTERVALLE_S   # 525 600
COMMANDES = COMMANDES_VENTE + COMMANDES_SONDE
FENETRE_VENTE_H = 2                          # levier kinesis-vente : stream créé 1 h avant la vente, supprimé 1 h après
MOIS_EXPLOITATION = 12                       # mois type = 12e mois : les données et journaux sans rétention se sont accumulés

# --- Mesures LocalStack du 2026-12-04 (journaux REPORT et describe-table), voir REPORT-j4.md
DUREE_CREATE_MS = 19                         # durée facturée moyenne de create-order (6 547 appels)
DUREE_PROCESS_MS = 59                        # durée facturée moyenne de process-order par message (6 510 appels d'un message)
LOT_VENTE = 10                               # batch_size : pendant la vente, les lots sont pleins ; hors vente, 1 message par appel
OCTETS_COMMANDE = 213                        # orders : 1 396 138 octets / 6 555 lignes
OCTETS_JOURNAUX = 1340                       # (5 293 494 + 3 463 992) octets de journaux / 6 547 commandes
WRU_PAR_COMMANDE = 3                         # idempotency put + orders put + idempotency update, lignes < 1 Ko
SQS_PAR_COMMANDE = 2                         # SendMessage + suppression après traitement
SQS_SONDAGE = 5 * 3 * 60 * HEURES            # mapping SQS -> Lambda : 5 sondeurs, attente longue de 20 s, 24 h/24
GO = 1e9

# --- Empreinte : méthode Cloud Carbon Footprint (CCF), fichier packages/aws/src/domain/AwsFootprintEstimationConstants.ts,
# dernière modification 2026-03-20, et microsite/docs/HowItWorks/Methodology.md
INTENSITE_G_KWH = 74                         # CCF : EU_WEST_3 = 0,000074 tCO2e/kWh
PUE = 1.135                                  # CCF : PUE_AVG AWS
WATTS = {"x86_64": (0.74, 3.5), "arm64": (0.47, 1.69)}   # CCF : min/max W par vCPU (moyenne AWS, Graviton2)
UTILISATION = 0.5                            # CCF : utilisation CPU par défaut (Lambda n'en publie pas)
MO_PAR_VCPU = 1792                           # CCF : 1 vCPU par tranche de 1 792 Mo de Lambda
KWH_GO_H_MEMOIRE = 0.000392                  # CCF : MEMORY_COEFFICIENT
WH_TO_H_SSD = 1.2                            # CCF : SSDCOEFFICIENT, Wh par To-heure
REPLICATION_DDB = 2                          # CCF : REPLICATION_FACTORS.DYNAMO_DB
# Fabrication (M) : CCF ne l'impute qu'au calcul. Hypothèse : 1 200 kgCO2e par serveur hôte de 64 vCPU
# (ordre de grandeur des jeux Teads et Boavizta repris par CCF), durée de vie 4 ans (CCF : 35 040 h).
M_G_PAR_VCPU_H = 1_200_000 / (35_040 * 64)
# Usages inconnus (requêtes, shards, ingestion) : kWh au prorata du coût, ratio fixé sur la Lambda x86 de référence,
# pour qu'un levier Lambda (arm64) ne déplace pas l'estimation des autres postes.
KWH_PAR_USD = ((1024 / MO_PAR_VCPU / 3600) * (0.74 + UTILISATION * (3.5 - 0.74)) / 1000 + KWH_GO_H_MEMOIRE / 3600) * PUE / 0.0000166667


def ressources(module):
    yield from module.get("resources", [])
    for enfant in module.get("child_modules", []):
        yield from ressources(enfant)


def configuration(etat):
    """Ce qui pèse sur la facture, lu dans l'état appliqué."""
    res = list(ressources(etat["values"]["root_module"]))
    par_type = lambda t: [r["values"] for r in res if r["type"] == t]
    fonctions = {f["function_name"]: f for f in par_type("aws_lambda_function")}
    journaux = {g["name"]: g["retention_in_days"] for g in par_type("aws_cloudwatch_log_group")}
    orders = next(t for t in par_type("aws_dynamodb_table") if t["name"] == "orders")
    return {
        "shards_permanents": sum(s["shard_count"] for s in par_type("aws_kinesis_stream")),
        # absent : la fonction crée son groupe elle-même, sans rétention (0 = jamais expiré)
        "retention_j": {n: journaux.get(f"/aws/lambda/{n}", 0) for n in fonctions},
        "memoire_mo": {n: f["memory_size"] for n, f in fonctions.items()},
        "archi": {n: f["architectures"][0] for n, f in fonctions.items()},
        "pitr": any(p["enabled"] for p in orders.get("point_in_time_recovery", [])),
    }


def appliquer_leviers(cfg, leviers):
    cfg = json.loads(json.dumps(cfg))
    if "kinesis-vente" in leviers:
        cfg["shards_permanents"] = 0
    if "journaux-7j" in leviers:
        cfg["retention_j"] = {n: 7 for n in cfg["retention_j"]}
    if "arm64" in leviers:
        cfg["archi"] = {n: "arm64" for n in cfg["archi"]}
    return cfg


def lignes_flashticket(cfg):
    """(poste, quantité, unité, coût USD) du mois type, plus le détail de calcul pour l'énergie."""
    appels = {"create-order": COMMANDES, "process-order": COMMANDES_SONDE + COMMANDES_VENTE / LOT_VENTE}
    secondes = {"create-order": COMMANDES * DUREE_CREATE_MS / 1000, "process-order": COMMANDES * DUREE_PROCESS_MS / 1000}
    l = []
    for f in ("create-order", "process-order"):
        gbs = secondes[f] * cfg["memoire_mo"][f] / 1024
        prix = PRIX["lambda_gbs_arm" if cfg["archi"][f] == "arm64" else "lambda_gbs_x86"]
        l.append((f"Lambda {f} : calcul ({cfg['memoire_mo'][f]} Mo, {cfg['archi'][f]})", gbs, "Go-s", gbs * prix))
        l.append((f"Lambda {f} : requêtes", appels[f], "appels", appels[f] * PRIX["lambda_requete"]))
    sqs = COMMANDES * SQS_PAR_COMMANDE + SQS_SONDAGE
    l.append(("SQS : envois, suppressions, sondage du mapping", sqs, "requêtes", sqs * PRIX["sqs_requete"]))
    wru = COMMANDES * WRU_PAR_COMMANDE
    l.append(("DynamoDB : écritures à la demande", wru, "WRU", wru * PRIX["ddb_wru"]))
    go_table = COMMANDES * MOIS_EXPLOITATION * OCTETS_COMMANDE / GO
    l.append(("DynamoDB : stockage orders (25 premiers Go gratuits)", go_table, "Go", max(0, go_table - 25) * PRIX["ddb_go_mois"]))
    if cfg["pitr"]:
        l.append(("DynamoDB : PITR de orders", go_table, "Go", go_table * PRIX["ddb_pitr_go_mois"]))
    shard_h = cfg["shards_permanents"] * HEURES if cfg["shards_permanents"] else FENETRE_VENTE_H
    l.append((f"Kinesis : shard-heures ({'24 h/24' if cfg['shards_permanents'] else 'fenêtre de vente'})", shard_h, "h",
              shard_h * PRIX["kinesis_shard_h"]))
    puts = COMMANDES if cfg["shards_permanents"] else COMMANDES_VENTE
    l.append(("Kinesis : PUT", puts, "unités", puts * PRIX["kinesis_put_unite"]))
    go_journaux = COMMANDES * OCTETS_JOURNAUX / GO
    l.append(("CloudWatch Logs : ingestion", go_journaux, "Go", go_journaux * PRIX["logs_ingestion_go"]))
    retention = max(cfg["retention_j"].values())   # les deux fonctions ont la même règle
    go_stock = go_journaux * (MOIS_EXPLOITATION if retention == 0 else min(retention / 30.4, MOIS_EXPLOITATION))
    l.append((f"CloudWatch Logs : stockage ({'sans limite' if retention == 0 else f'{retention} j'})", go_stock, "Go",
              go_stock * PRIX["logs_stockage_go_mois"]))
    return l


def energie_et_carbone(cfg, lignes):
    """SCI = ((E x I) + M) / R, R = commande de vente traitée. Usages non mesurables (requêtes, shards) : au prorata du coût (méthode CCF)."""
    kwh_connu = vcpu_h_total = 0.0
    for f in ("create-order", "process-order"):
        gbs = next(q for p, q, _, _ in lignes if p.startswith(f"Lambda {f} : calcul"))
        secondes = gbs * 1024 / cfg["memoire_mo"][f]
        vcpu_h = secondes / 3600 * cfg["memoire_mo"][f] / MO_PAR_VCPU
        w_min, w_max = WATTS[cfg["archi"][f]]
        kwh_connu += (vcpu_h * (w_min + UTILISATION * (w_max - w_min)) / 1000 + gbs / 3600 * KWH_GO_H_MEMOIRE) * PUE
        vcpu_h_total += vcpu_h
    stockage_go = sum(q for p, q, u, _ in lignes if u == "Go" and ("stockage" in p or "PITR" in p))
    kwh_stockage = stockage_go / 1000 * HEURES * WH_TO_H_SSD / 1000 * REPLICATION_DDB * PUE
    cout_inconnu = sum(c for p, _, _, c in lignes if not p.startswith("Lambda") or "requêtes" in p)
    kwh = kwh_connu + kwh_stockage + cout_inconnu * KWH_PAR_USD
    m = vcpu_h_total * M_G_PAR_VCPU_H
    return kwh, m, (kwh * INTENSITE_G_KWH + m) / COMMANDES_VENTE, kwh_connu


def toujours_allumee(cfg):
    """Référence : 2 c6g.large (une par zone) et un ALB, dimensionnés pour le pic, allumés 24 h/24 ; mêmes données et messagerie."""
    base = [l for l in lignes_flashticket(cfg) if not l[0].startswith("Lambda")]
    calcul = [("EC2 : 2 x c6g.large 24 h/24", 2 * HEURES, "h", 2 * HEURES * PRIX["c6g_large_h"]),
              ("ALB : heures et 1 LCU", HEURES, "h", HEURES * (PRIX["alb_h"] + PRIX["alb_lcu_h"]))]
    vcpu_h = 2 * 2 * HEURES
    kwh_calcul = (vcpu_h * (0.47 + 0.10 * (1.69 - 0.47)) / 1000 + 2 * 4 * HEURES * KWH_GO_H_MEMOIRE) * PUE  # utilisation 10 % hors pic
    return calcul + base, kwh_calcul, vcpu_h * M_G_PAR_VCPU_H


def tableau(titre, lignes):
    print(f"\n### {titre}\n\n| Poste | Quantité | Unité | Coût mensuel (USD) |\n|---|---:|---|---:|")
    for p, q, u, c in lignes:
        qte = f"{q:,.0f}".replace(",", " ") if q >= 100 else f"{q:.2f}"
        print(f"| {p} | {qte} | {u} | {c:.2f} |")
    total = sum(c for *_, c in lignes)
    print(f"| **Total** | | | **{total:.2f}** |")
    return total


def autotest():
    cfg = {"shards_permanents": 1, "retention_j": {"create-order": 0, "process-order": 0},
           "memoire_mo": {"create-order": 128, "process-order": 128},
           "archi": {"create-order": "x86_64", "process-order": "x86_64"}, "pitr": False}
    l = dict((p.split(" (")[0], c) for p, _, _, c in lignes_flashticket(cfg))
    assert abs(l["Kinesis : shard-heures"] - 730 * 0.0179) < 1e-9
    assert COMMANDES == 575_600
    apres = dict((p.split(" (")[0], c) for p, _, _, c in lignes_flashticket(appliquer_leviers(cfg, {"kinesis-vente"})))
    assert abs(apres["Kinesis : shard-heures"] - 2 * 0.0179) < 1e-9
    assert energie_et_carbone(cfg, lignes_flashticket(cfg))[2] > 0


if __name__ == "__main__":
    autotest()
    args = sys.argv[1:]
    leviers = {args[i + 1] for i, a in enumerate(args) if a == "--levier"}
    cfg = appliquer_leviers(configuration(json.load(open(args[0]))), leviers)
    print(f"Configuration : {json.dumps(cfg, ensure_ascii=False)}")
    print(f"Leviers simulés : {', '.join(sorted(leviers)) or 'aucun (configuration appliquée)'}")
    lignes = lignes_flashticket(cfg)
    total = tableau("FlashTicket serverless, mois type", lignes)
    kwh, m, sci, kwh_lambda = energie_et_carbone(cfg, lignes)
    print(f"\nÉnergie E = {kwh:.3f} kWh/mois ; E x I = {kwh * INTENSITE_G_KWH:.1f} gCO2e ; M = {m:.1f} gCO2e ; "
          f"R = {COMMANDES_VENTE} commandes de vente ; **SCI = {sci * 1000:.2f} mgCO2e par commande**")
    print(f"Coût par commande de vente : {total / COMMANDES_VENTE * 1000:.3f} USD pour 1 000 commandes")
    if not leviers:
        ref, kwh_ref, m_ref = toujours_allumee(cfg)
        total_ref = tableau("Référence toujours allumée (dimensionnée pour le pic)", ref)
        # mêmes données et messagerie : on remplace l'énergie et la fabrication des Lambda par celles des EC2
        sci_ref = ((kwh - kwh_lambda + kwh_ref) * INTENSITE_G_KWH + m_ref) / COMMANDES_VENTE
        print(f"\nCalcul toujours allumé : E = {kwh_ref:.2f} kWh, M = {m_ref:.0f} gCO2e ; "
              f"**SCI = {sci_ref * 1000:.1f} mgCO2e par commande** ; coût pour 1 000 commandes : {total_ref / COMMANDES_VENTE * 1000:.3f} USD")
        print(f"Plateforme d'observabilité du jour 3 si elle tournait sur AWS (EKS + 2 t4g.medium, hors Terraform) : "
              f"{HEURES * (PRIX['eks_cluster_h'] + 2 * PRIX['t4g_medium_h']):.2f} USD/mois")
