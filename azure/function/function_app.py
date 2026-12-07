"""CoopShop - Azure Function « stock-update » (étapes 6 et 7 du schéma).

Odoo (AWS) appelle cette fonction en webhook quand le stock d'un produit change :

    POST https://<function>.azurewebsites.net/api/stock-update?code=<clé>
    {"product": "LAIT-1L", "stock": 40, "version": 12}

Le stock n'est mis à jour que si `version` est plus récente que celle déjà en base.
Les notifications anciennes ou en double sont ignorées (réponse 200, updated=false).

Codes de réponse :
  200  traité (updated true/false)
  400  corps invalide
  404  produit inconnu
  503  base de données indisponible (Odoo peut réessayer)
"""
import json
import logging
import os

import azure.functions as func
import psycopg2

app = func.FunctionApp(http_auth_level=func.AuthLevel.FUNCTION)


def _connect():
    return psycopg2.connect(
        host=os.environ["DB_HOST"],
        dbname=os.environ.get("DB_NAME", "coopshop"),
        user=os.environ.get("DB_USER", "coopadmin"),
        password=os.environ["DB_PASSWORD"],
        sslmode=os.environ.get("DB_SSLMODE", "require"),
        connect_timeout=10,
    )


def _as_int(value):
    """Accepte 40 ou 40.0 (Odoo envoie souvent des flottants), refuse le reste."""
    if isinstance(value, bool):
        return None
    if isinstance(value, int):
        return value
    if isinstance(value, float) and value.is_integer():
        return int(value)
    return None


def validate(payload):
    """Retourne (product, stock, version, erreur)."""
    if not isinstance(payload, dict):
        return None, None, None, "Le corps doit être un objet JSON."
    product = payload.get("product")
    if not isinstance(product, str) or not product.strip():
        return None, None, None, "Champ 'product' manquant ou invalide."
    stock = _as_int(payload.get("stock"))
    if stock is None:
        return None, None, None, "Champ 'stock' manquant ou non entier."
    version = _as_int(payload.get("version"))
    if version is None or version < 1:
        return None, None, None, "Champ 'version' manquant ou invalide (entier >= 1)."
    return product.strip(), max(stock, 0), version, None


def process(conn, payload):
    """Logique métier, séparée de HTTP pour rester testable. Retourne (code HTTP, corps)."""
    product, stock, version, error = validate(payload)
    if error:
        return 400, {"error": error}

    with conn, conn.cursor() as cur:
        # Étape 7 : UPDATE seulement si la version reçue est plus récente (atomique)
        cur.execute(
            "UPDATE products SET stock = %s, version = %s, updated_at = now() "
            "WHERE sku = %s AND version < %s",
            (stock, version, product, version),
        )
        if cur.rowcount == 1:
            return 200, {"product": product, "stock": stock, "version": version, "updated": True}

        cur.execute("SELECT version FROM products WHERE sku = %s", (product,))
        row = cur.fetchone()
        if row is None:
            return 404, {"error": f"Produit inconnu : {product}"}
        return 200, {
            "product": product,
            "updated": False,
            "reason": "version ancienne ou déjà appliquée",
            "current_version": row[0],
        }


def _json(status, body):
    return func.HttpResponse(json.dumps(body), status_code=status, mimetype="application/json")


@app.route(route="stock-update", methods=["POST"])
def stock_update(req: func.HttpRequest) -> func.HttpResponse:
    try:
        payload = req.get_json()
    except ValueError:
        return _json(400, {"error": "Corps JSON invalide."})

    try:
        conn = _connect()
        try:
            status, body = process(conn, payload)
        finally:
            conn.close()
    except psycopg2.Error:
        logging.exception("stock-update : erreur base de données")
        return _json(503, {"error": "Base de données indisponible, réessayez."})

    logging.info("stock-update %s -> %s", payload, body)
    return _json(status, body)
