# Domaines Maysour : contrat d'interface (A ↔ B)

> **À quoi sert ce fichier ?** C'est l'accord écrit entre vous deux sur ce que chacun envoie et reçoit.
> Tant que le format ne change pas, A et B peuvent travailler chacun de leur côté sans se bloquer.
> À placer dans le dépôt Git sous `docs/contrat.md`.
>
> **Règle absolue : ne jamais écrire de clé, mot de passe ou URL secrète dans ce fichier.**
> Les valeurs marquées `[HORS GIT]` s'échangent par message privé, puis se stockent dans Key Vault (Azure) ou SSM Parameter Store (AWS).

---

## 1. Valeurs communes

| Élément | Valeur |
|---|---|
| Région AWS | `eu-north-1` (Stockholm) |
| Région Azure | `francecentral` |
| Région GCP | `europe-west9` (Paris) |
| Préfixe des ressources | `domaines-maysour` (ex. `domaines-maysour-orders`, `domaines-maysour-backups`) |
| Format des dates | ISO 8601, UTC (ex. `2026-12-05T14:30:00Z`) |
| Encodage | UTF-8 |

---

## 2. Références produits (SKU)

**Principe :** les deux côtés identifient un produit par le même code interne, jamais par son nom affiché.

- Dans PostgreSQL (boutique) : colonne `products.sku`
- Dans Odoo : champ **Référence interne** (`default_code`)

Les deux valeurs doivent être **identiques, en majuscules, sans espace**.

| SKU | Produit | Stock initial | Seuil d'alerte |
|---|---|---|---|
| `LAIT-1L` | Lait entier 1 L | 100 | 20 |
| `YAOURT-NAT` | Yaourt nature | 150 | 30 |
| `CAMEMBERT` | Camembert fermier | 60 | 10 |
| `COMTE-12M` | Comté 12 mois | 40 | 8 |
| `CHEVRE-BUCHE` | Bûche de chèvre | 30 | 6 |

> Modifiez la liste si vous voulez, mais gardez-la **identique dans les deux systèmes**.

---

## 3. Contrat n° 1 : message SQS (A envoie → B reçoit) : étape ③

**Qui envoie :** la boutique (App Service), avec `boto3`.
**Qui reçoit :** la Lambda « commande Odoo » (déclenchée par la file).

### Corps du message (JSON)

```json
{
  "order_id": "3f6c9d52-8a1e-4c1b-9b7d-2e5a6f0c1a44",
  "created_at": "2026-12-05T14:30:00Z",
  "lines": [
    { "product": "CAMEMBERT", "qty": 2 },
    { "product": "LAIT-1L", "qty": 6 }
  ]
}
```

### Règles

| Champ | Type | Obligatoire | Règle |
|---|---|---|---|
| `order_id` | texte (UUID v4) | oui | Généré par la boutique. **Unique.** Sert d'identifiant d'idempotence. |
| `created_at` | texte (ISO 8601) | non | Pour les logs. |
| `lines` | liste | oui | Au moins 1 ligne. |
| `lines[].product` | texte | oui | Un SKU de la section 2. |
| `lines[].qty` | entier | oui | Strictement supérieur à 0. |

### Comportement attendu côté B

- La Lambda cherche dans Odoo une commande dont `client_order_ref` = `order_id`.
  - Elle existe déjà → **ne rien recréer**, terminer en succès (le message était un doublon).
  - Elle n'existe pas → créer la commande, la confirmer, valider la livraison.
- Erreur (Odoo injoignable, SKU inconnu…) → **lever une exception** : SQS réessaie, et après **3 échecs** le message part dans la DLQ.

### Paramètres de la file (côté B)

| Paramètre | Valeur |
|---|---|
| Nom file principale | `domaines-maysour-orders` |
| Nom DLQ | `domaines-maysour-orders-dlq` |
| `maxReceiveCount` | `3` |
| Visibility timeout | au moins 6 × le timeout de la Lambda (ex. Lambda 30 s → 180 s) |
| Type | Standard (donc un message peut arriver 2 fois : d'où l'idempotence) |

### Accès de la boutique à la file

- B crée un utilisateur IAM `domaines-maysour-shop-sender` avec **uniquement** la permission `sqs:SendMessage` sur la file `domaines-maysour-orders`.
- B transmet à A : l'URL de la file et la clé d'accès `[HORS GIT]`.
- A les stocke dans Key Vault, secrets `aws-sqs-queue-url`, `aws-access-key-id`, `aws-secret-access-key`.

---

## 4. Contrat n° 2 : webhook de stock (B envoie → A reçoit) : étape ⑥

**Qui envoie :** Odoo (EC2), à chaque changement de stock d'un produit.
**Qui reçoit :** l'Azure Function.

### Requête

```
POST https://<nom-function>.azurewebsites.net/api/stock
Content-Type: application/json
x-functions-key: <clé>
```

```json
{
  "product": "CAMEMBERT",
  "stock": 40,
  "version": 12
}
```

### Règles

| Champ | Type | Obligatoire | Règle |
|---|---|---|---|
| `product` | texte | oui | Un SKU de la section 2. |
| `stock` | entier | oui | Quantité disponible, supérieure ou égale à 0. |
| `version` | entier | oui | **Augmente à chaque changement de stock de ce produit.** Produite par Odoo (champ `x_stock_version`). |

### Réponses de la Function

| Cas | Code | Corps |
|---|---|---|
| Stock mis à jour | `200` | `{"updated": true}` |
| Version ancienne ou identique (ignorée) | `200` | `{"updated": false}` |
| Corps invalide ou champ manquant | `400` | `{"error": "message"}` |
| Clé absente ou fausse | `401` | (géré par Azure) |

> Une version ignorée renvoie bien `200` : Odoo ne doit pas réessayer.

### Requête SQL côté A (étape ⑦)

```sql
UPDATE products
SET stock = %s, stock_version = %s
WHERE sku = %s AND stock_version < %s;
```

### À échanger

- A → B : URL complète de la Function et clé `[HORS GIT]`.
- B stocke la clé dans le module Odoo (paramètre système), pas dans le code.

### Test sans Odoo (mock)

```bash
# mise à jour acceptée
curl -X POST "https://<nom-function>.azurewebsites.net/api/stock" \
  -H "Content-Type: application/json" \
  -H "x-functions-key: <clé>" \
  -d '{"product":"CAMEMBERT","stock":40,"version":12}'

# version plus ancienne : doit renvoyer {"updated": false}
curl -X POST "https://<nom-function>.azurewebsites.net/api/stock" \
  -H "Content-Type: application/json" \
  -H "x-functions-key: <clé>" \
  -d '{"product":"CAMEMBERT","stock":55,"version":11}'
```

---

## 5. Contrat n° 3 : sauvegardes (B → S3 → A / GCP) : étapes ⑨ et ⑩

| Élément | Qui fournit | Valeur |
|---|---|---|
| Nom du bucket S3 | B | `domaines-maysour-backups-232218573648` (région `eu-north-1`) |
| Accès en lecture seule sur ce bucket pour le Storage Transfer | B | rôle IAM ou utilisateur dédié `[HORS GIT]` |
| Nom du bucket GCP de copie | A | `domaines-maysour-backups-copy-<suffixe>` |
| Compte de service / droits sur le bucket GCP | A | rôle donné au compte géré par Google (Storage Transfer) |

### Horaires

| Heure (Paris) | Action | Responsable |
|---|---|---|
| 02:00 (UTC) | `pg_dump` + archive du filestore → S3 | B |
| 03:00 (UTC) | Storage Transfer S3 → Cloud Storage | A |

> Pour la démo : prévoir un lancement manuel de chacune des deux étapes.

---

## 6. Variables et secrets : qui garde quoi

| Secret | Créé par | Stocké chez | Utilisé par |
|---|---|---|---|
| URL de la file SQS | B | Key Vault (A) | Boutique |
| Clé IAM `shop-sender` | B | Key Vault (A) | Boutique |
| Clé de l'Azure Function | A | Paramètre Odoo (B) | Odoo (webhook) |
| Mot de passe PostgreSQL | A | Key Vault | Boutique, Function |
| Clé API Odoo (utilisateur « api ») | B | SSM Parameter Store (SecureString) | Lambda commande |
| Accès lecture S3 pour le transfert | B | Configuration du job GCP (A) | Storage Transfer |

---

## 7. Définition de « terminé » pour chaque contrat

- [ ] **SQS :** un message de test envoyé par A est reçu par la Lambda de B, la commande apparaît dans Odoo, et un doublon ne crée pas de seconde commande.
- [ ] **DLQ :** un message invalide envoyé 3 fois arrive dans `domaines-maysour-orders-dlq`.
- [ ] **Webhook :** un `curl` de B met à jour PostgreSQL, et une version plus ancienne est ignorée.
- [ ] **Sauvegarde :** un fichier présent dans S3 est retrouvé dans le bucket GCP.

---

## 8. Journal des changements

Toute modification de format se note ici, avec la date et l'accord des deux.

| Date | Changement | Validé par |
|---|---|---|
| | Version initiale | A + B |
