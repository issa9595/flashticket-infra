# Plan de reprise FlashTicket

Rédigé et en place **avant** le game day du 2026-12-04. Objectifs fixés avec le métier (sujet du jour 4) : **RPO 5 min, RTO 30 min** pour la prise de commande.

## Stratégie : sauvegarde et restauration

Pourquoi cette stratégie, la moins chère des quatre :
- tout le reste se reconstruit par le code : l'infrastructure par Terraform (`make rebuild` du jour 3 : en moins de 15 min), la plateforme par Argo CD ;
- la file et les fonctions sont sans état ;
- seule la table `orders` porte une donnée qu'on ne sait pas recréer.

Une veilleuse multi-région n'apporterait rien contre le scénario redouté, l'erreur humaine : une table supprimée l'est aussi dans ses répliques.

## Composants

| Composant | Donnée perdue si rien n'est fait | Protection | RPO | RTO |
|---|---|---|---|---|
| Table `orders` | commandes confirmées | AWS : PITR (35 j, `point_in_time_recovery` dans Terraform). LocalStack : `dr/backup.sh`, scan toutes les 60 s, 2 copies | 5 min (60 s visés) | 30 min |
| Table `idempotency` | clés des 24 dernières heures | aucune : TTL de 24 h. Perte = risque de doublon sur une requête rejouée, accepté | sans objet | recréée par Terraform |
| File, DLQ | commandes en transit | rétention SQS (4 j) ; un message en échec finit en DLQ et se rejoue (redrive) | 0 | immédiat |
| Stream `flashticket-sales` | événements OrderConfirmed | rétention 24 h, aucun consommateur aujourd'hui | sans objet | recréé par Terraform |
| Fonctions, IAM, réseau | aucune | code dans Git, `terraform apply` | 0 | < 15 min (mesuré au jour 3) |
| Plateforme d'observabilité, sonde | métriques (2 j de rétention) | dépôt `flashticket-gitops`, Argo CD | métriques perdues | < 10 min |

## Sauvegardes

- **Production AWS** : PITR sur `orders` et sauvegardes AWS Backup quotidiennes copiées dans un autre compte et une autre région, coffre verrouillé (immuable) et chiffré. C'est la règle 3-2-1 : la table, la copie du coffre, la copie hors région.
- **TD (LocalStack communautaire)** : `CreateBackup` et `RestoreTableToPointInTime` y répondent `UnknownOperationException`, vérifié le 2026-12-04. On utilise donc `dr/backup.sh`, une sauvegarde logique de la table entière, faite toutes les 60 s :
  - les fichiers vont dans `dr/backups/`, qui n'est pas suivi par Git ;
  - une copie part dans `~/flashticket-dr-copies` ;
  - les 60 dernières sauvegardes sont gardées.
- **Limites honnêtes** :
  - les deux copies sont sur le même disque, donc le « hors site » manque ;
  - un scan n'est pas un instantané cohérent ; c'est acceptable pour une table où chaque ligne est indépendante.

## Rôles du game day

| Rôle | Qui | Ce qu'il fait |
|---|---|---|
| Injecteur | formateur (ici : `dr/inject.sh`, délai tiré au hasard) | choisit le moment, supprime la table, note l'heure ; ne dit rien |
| Opérateur | binôme | surveille, déclare l'incident, restaure, vérifie |
| Scribe | binôme | horodate chaque étape dans `preuves-j4/` (tous les scripts horodatent en UTC) |
| Observateur | formateur | regarde, ne corrige pas, alimente le retour d'expérience |

**Arrêt d'urgence** : si un script de restauration touche autre chose que `orders`, on l'arrête (Ctrl-C), et `make rebuild` reconstruit tout à partir du code.

## Procédure (opérateur)

**Avant :**
1. Lancer `dr/backup.sh` : au moins deux sauvegardes réussies avant le début.
2. Lancer `dr/watch.sh`, la commande témoin de bout en bout, toutes les 10 s.
3. Lancer la charge k6.

**Pendant :**
1. **Détecter.** `dr/watch.sh` passe en `KO ALERTE` après deux témoins perdus de suite, soit environ 50 s. Signaux secondaires :
   - les erreurs `ResourceNotFoundException` dans les journaux de process-order ;
   - la DLQ qui monte après 3 réceptions de 60 s.
   La sonde du jour 3 ne détecte pas ce cas : create-order répond toujours 202.
2. **Geler les sauvegardes.** Arrêter `dr/backup.sh`, sinon la prochaine sauvegarde, faite d'une table vide ou partielle, devient « la dernière ». Noter le nom de la dernière bonne sauvegarde. Sur AWS, l'équivalent est de choisir l'heure de restauration juste avant l'incident.
3. **Diagnostiquer.** `aws dynamodb describe-table --table-name orders` répond `ResourceNotFoundException`.
4. **Restaurer.** Lancer `dr/restore.sh <dernière bonne sauvegarde>`. Il enchaîne :
   - Terraform, qui recrée la table ;
   - le rechargement de la sauvegarde par lots de 25 ;
   - le redrive de la DLQ vers la file.

   Les messages encore dans la file sont traités dès que la table existe : process-order reprend les clés `IN_PROGRESS` abandonnées depuis plus de 30 s.

   **Second redrive, une fois la file vide** (leçon du game day). Un message qui échoue juste avant ou juste après la recréation de la table arrive en DLQ jusqu'à 3 × 60 s plus tard, donc après le premier redrive. Le jour du game day, 2 commandes sont arrivées 8 s trop tard. Il faut donc relancer `aws sqs start-message-move-task` vers la file quand celle-ci est vide.
5. **Vérifier.** Lancer `dr/verify.sh <même sauvegarde>`, qui vérifie deux choses :
   - chaque orderId de la sauvegarde est présent dans la table ;
   - `make smoke` passe au vert.

   **L'incident est clos quand ce test passe, pas avant.**
6. **Mesurer.** Une fois la file vide, lancer `dr/rpo.sh <début du test> <heure d'injection> <sauvegarde>`. Il compte les commandes acceptées par create-order mais absentes de la table.

**Sur AWS**, l'étape 4 devient :
- `aws dynamodb restore-table-to-point-in-time --source-table-name orders --target-table-name orders-restauree --restore-date-time <injection - 1 s>` ;
- puis bascule de `orders_table` dans Terraform (la variable existe), apply, et redrive.

La restauration PITR prend de quelques minutes à plusieurs dizaines de minutes selon la taille : à mesurer lors d'un test réel, car c'est le premier risque sur le RTO.

## Mesures

- **RTO mesuré** : de l'injection jusqu'à `dr/verify.sh` au vert.
- **RPO mesuré** : la fenêtre exposée, qui va du début de la dernière bonne sauvegarde jusqu'à l'injection, et le nombre de commandes réellement perdues. Ces commandes perdues sont celles qui ont été écrites dans la table après le début de la sauvegarde puis effacées avec elle : leur message SQS a déjà été supprimé, rien ne permet de les rejouer.
