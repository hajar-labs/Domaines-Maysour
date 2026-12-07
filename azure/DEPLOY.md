# CoopShop · partie Azure : guide de déploiement

Tout se lance depuis **PowerShell**, dans `C:\Users\pc\Domaines-Maysour\azure`.
Les noms utilisent `suffix = sh42` (`app-coopshop-sh42`, `func-coopshop-sh42`, `psql-coopshop-sh42`). Si ton suffixe est différent, remplace-le partout.

## Contenu de ce zip

```
azure/
├─ main.tf, variables.tf     ← remplacent ceux que tu as déjà (nouveaux réglages de déploiement)
├─ db/        schema.sql + init_db.py      → crée les tables et les 7 produits de départ
├─ shop/      app.py, templates/…          → la boutique Flask (étapes 1 à 3 du schéma)
├─ function/  function_app.py, host.json   → l'Azure Function « stock-update » (étapes 6 et 7)
└─ dist/      shop.zip, function.zip       → paquets prêts à déployer (ne pas committer)
```

Extrais le zip **dans** ton dossier `azure/` (accepte de remplacer `main.tf` et `variables.tf`). Ajoute une ligne `dist/` dans le `.gitignore` à la racine du dépôt.
Ton `terraform.tfvars` reste tel quel : les nouvelles variables ont des valeurs par défaut.

---

## Étape 1 · Mettre à jour l'infrastructure

```powershell
terraform plan
```
Tu dois voir **`Plan: 0 to add, 2 to change, 0 to destroy`** (la boutique et la Function reçoivent leurs nouveaux réglages). Si Terraform veut détruire quoi que ce soit, **arrête-toi** et envoie-moi le plan.

```powershell
terraform apply
```
Tape `yes`. Durée : environ 1 minute.

## Étape 2 · Créer les tables dans PostgreSQL

La base n'accepte que les services Azure : il faut d'abord autoriser ton PC.

```powershell
$ip = (Invoke-RestMethod https://api.ipify.org)
az postgres flexible-server firewall-rule create --resource-group rg-coopshop --name psql-coopshop-sh42 --rule-name mon-pc --start-ip-address $ip --end-ip-address $ip

pip install psycopg2-binary
$env:DB_HOST = "psql-coopshop-sh42.postgres.database.azure.com"
$env:DB_PASSWORD = 'LE-MOT-DE-PASSE-DE-TON-TFVARS'
python db\init_db.py
```
Utilise des **apostrophes** autour du mot de passe (un `$` ou un `!` poserait problème avec des guillemets).
Résultat attendu : `OK : tables créées, 7 produits en base :` suivi de la liste. Le script est rejouable sans risque.

## Étape 3 · Déployer l'Azure Function

```powershell
az functionapp deployment source config-zip --resource-group rg-coopshop --name func-coopshop-sh42 --src dist\function.zip --build-remote true
```
Attends 1 à 2 minutes, puis récupère la clé et teste :

```powershell
$key = az functionapp keys list --resource-group rg-coopshop --name func-coopshop-sh42 --query "functionKeys.default" -o tsv
$url = "https://func-coopshop-sh42.azurewebsites.net/api/stock-update?code=$key"
$body = @{ product = "LAIT-1L"; stock = 40; version = 1 } | ConvertTo-Json
Invoke-RestMethod -Method Post -Uri $url -ContentType "application/json" -Body $body
```
- 1er appel : `updated : True`
- même commande une 2e fois : `updated : False` (version déjà appliquée → ignorée, c'est voulu)
- si `$key` est vide, patiente une minute et relance la 1re ligne.

## Étape 4 · Déployer la boutique

```powershell
az webapp deploy --resource-group rg-coopshop --name app-coopshop-sh42 --src-path dist\shop.zip --type zip
```
Le premier démarrage prend 1 à 3 minutes (installation des dépendances). Ensuite :

- `https://app-coopshop-sh42.azurewebsites.net/health` → `{"db":true,"status":"ok"}`
- `https://app-coopshop-sh42.azurewebsites.net/` → le catalogue
- Passe une commande : tu arrives sur la page de confirmation, statut **PENDING**.
  Tant que B n'a pas donné l'URL de la file SQS, la page affiche « En attente d'envoi » : c'est normal, la commande est bien en base.
- `/orders` liste les dernières commandes (utile pour la démo).

## Étape 5 · Message à envoyer à B

> **Webhook stock (Odoo → Azure)** : `POST https://func-coopshop-sh42.azurewebsites.net/api/stock-update?code=<CLÉ>` (la clé, je te l'envoie en privé)
> Corps JSON : `{"product": "LAIT-1L", "stock": 40, "version": 12}`
> - `product` = le **code article** (7 codes à créer dans Odoo avec exactement ces références : `LAIT-1L`, `LBEN-1L`, `YAOURT-NAT`, `YAOURT-FRAISE`, `FROM-FRAIS`, `FROM-CHEVRE`, `FROM-PRESSE`)
> - `version` = entier **≥ 1** qui augmente à chaque mouvement de stock du produit. Une version plus ancienne ou déjà reçue est ignorée.
> - Réponses : `200` traité (`updated` true/false), `400` corps invalide, `404` produit inconnu, `503` base indisponible → réessayer.
>
> **Message SQS (Azure → AWS)** : `{"order_id": "<uuid>", "lines": [{"product": "LAIT-1L", "qty": 3}]}`
> Un même message peut arriver **deux fois** : la Lambda doit ignorer un `order_id` déjà créé dans Odoo.
>
> **Ce qu'il me faut de ta part** : l'URL de la file SQS, et une clé d'accès IAM limitée à `sqs:SendMessage` sur cette file.

## Étape 6 · Brancher SQS quand B a répondu

Ajoute dans `terraform.tfvars` (une seule fois chaque ligne) :

```hcl
sqs_queue_url         = "https://sqs.eu-west-3.amazonaws.com/123456789012/NOM-DE-LA-FILE"
aws_access_key_id     = "AKIA..."
aws_secret_access_key = "..."
admin_token           = "un-jeton-long-et-aleatoire"
```
```powershell
terraform apply
az webapp restart --resource-group rg-coopshop --name app-coopshop-sh42
```
Le redémarrage force la boutique à relire les nouveaux secrets du Key Vault.

Les commandes passées avant ce branchement sont restées « en attente d'envoi ». Pour les renvoyer :

```powershell
Invoke-RestMethod -Method Post -Uri https://app-coopshop-sh42.azurewebsites.net/admin/resend -Headers @{ "X-Admin-Token" = "le-même-jeton" }
```
Réponse : `pending`, `sent`, `failed`.

## Étape 7 · Images des produits (GCP)

1. Dans ton bucket Cloud Storage, autorise la lecture publique des objets (rôle *Storage Object Viewer* pour `allUsers`).
2. Dépose ces fichiers (noms exacts) :
   `lait-1l.jpg`, `lben-1l.jpg`, `yaourt-nature.jpg`, `yaourt-fraise.jpg`, `fromage-frais.jpg`, `fromage-chevre.jpg`, `fromage-presse.jpg`
3. Dans `terraform.tfvars` : `image_base_url = "https://storage.googleapis.com/NOM-DU-BUCKET"` puis `terraform apply`.

Sans images, la boutique affiche une icône 🧀 : rien ne casse.

---

## Si ça ne marche pas

| Symptôme | Cause probable | Que faire |
|---|---|---|
| `/health` → `db: false` | Mot de passe du Key Vault non résolu | Portail Azure → App Service → *Environment variables* : `DB_PASSWORD` doit afficher « Key vault Reference » en vert. Sinon `az webapp restart …` |
| Boutique : « Application Error » | Démarrage encore en cours ou erreur Python | `az webapp log tail --resource-group rg-coopshop --name app-coopshop-sh42` |
| Function : 401 | Clé absente ou fausse | Reprendre `$key` (étape 3) |
| Function : 404 sur l'URL | Déploiement pas encore fini | Attendre 2 minutes, vérifier avec `az functionapp function list --resource-group rg-coopshop --name func-coopshop-sh42 -o table` |
| `init_db.py` : `timeout` / `no pg_hba.conf entry` | Ton IP n'est pas autorisée | Refaire la règle de pare-feu (l'IP a peut-être changé) |
| `pip install` : pas assez d'espace | Disque C: plein | Libérer de la place (voir plus haut) |

## À la fin du projet

```powershell
terraform destroy
```
Le plan App Service B1 et PostgreSQL consomment tes crédits même sans visiteurs : détruis tout après la présentation.
