"""Lambda "commande Odoo" : SQS -> Odoo (XML-RPC).

Idempotente : order_id est stocké dans sale.order.client_order_ref.
Toute erreur lève une exception -> SQS réessaie, puis envoie en DLQ (3 échecs).
"""
import json
import logging
import os
import socket
import ssl
import xmlrpc.client
import boto3

logger = logging.getLogger()
logger.setLevel(logging.INFO)

ODOO_URL = os.environ["ODOO_URL"].rstrip("/")
ODOO_DB = os.environ["ODOO_DB"]
ODOO_LOGIN = os.environ["ODOO_LOGIN"]
API_KEY_PARAM = os.environ["API_KEY_PARAM"]
CUSTOMER_NAME = os.environ.get("CUSTOMER_NAME", "La Grande Table Marocaine")

socket.setdefaulttimeout(25)

# Certificat auto-signé (pas de nom de domaine) : vérification désactivée
# pour cet appel uniquement. En production : domaine + certificat valide.
_SSL_CTX = ssl._create_unverified_context()

_cache = {"uid": None, "key": None}


def _proxy(path):
    return xmlrpc.client.ServerProxy(
        f"{ODOO_URL}/xmlrpc/2/{path}", context=_SSL_CTX, allow_none=True
    )


def _connect():
    if _cache["uid"]:
        return _cache["uid"], _cache["key"]
    ssm = boto3.client("ssm")
    key = ssm.get_parameter(Name=API_KEY_PARAM, WithDecryption=True)["Parameter"]["Value"]
    uid = _proxy("common").authenticate(ODOO_DB, ODOO_LOGIN, key, {})
    if not uid:
        raise RuntimeError("Authentification Odoo refusée (base, login ou clé API)")
    _cache["uid"], _cache["key"] = uid, key
    return uid, key


def call(model, method, args, kwargs=None):
    uid, key = _connect()
    return _proxy("object").execute_kw(ODOO_DB, uid, key, model, method, args, kwargs or {})


def validate_message(msg):
    if not isinstance(msg, dict) or not msg.get("order_id"):
        raise ValueError("order_id manquant")
    lines = msg.get("lines")
    if not lines:
        raise ValueError("lines vide")
    for line in lines:
        if not line.get("product"):
            raise ValueError("product manquant")
        if int(line.get("qty", 0)) <= 0:
            raise ValueError(f"qty invalide pour {line.get('product')}")


def get_partner():
    found = call("res.partner", "search", [[("name", "=", CUSTOMER_NAME)]], {"limit": 1})
    if found:
        return found[0]
    return call("res.partner", "create", [{"name": CUSTOMER_NAME}])


def get_product_id(sku):
    found = call("product.product", "search", [[("default_code", "=", sku)]], {"limit": 1})
    if not found:
        raise ValueError(f"SKU inconnu dans Odoo : {sku}")
    return found[0]


def get_or_create_order(msg):
    order_id = msg["order_id"]
    existing = call(
        "sale.order", "search_read",
        [[("client_order_ref", "=", order_id)]],
        {"fields": ["id", "name", "state"], "limit": 1},
    )
    if existing:
        logger.info("Commande deja presente : %s", existing[0]["name"])
        return existing[0]

    partner_id = get_partner()
    order_lines = [
        (0, 0, {"product_id": get_product_id(l["product"]), "product_uom_qty": int(l["qty"])})
        for l in msg["lines"]
    ]
    so_id = call("sale.order", "create", [{
        "partner_id": partner_id,
        "client_order_ref": order_id,
        "order_line": order_lines,
    }])
    return call("sale.order", "read", [[so_id]], {"fields": ["id", "name", "state"]})[0]


def deliver(order):
    """Confirme la commande puis valide les livraisons : le stock baisse."""
    if order["state"] in ("draft", "sent"):
        call("sale.order", "action_confirm", [[order["id"]]])

    pickings = call(
        "stock.picking", "search_read",
        [[("origin", "=", order["name"]), ("state", "not in", ["done", "cancel"])]],
        {"fields": ["id", "name", "state"]},
    )
    for picking in pickings:
        if picking["state"] != "assigned":
            call("stock.picking", "action_assign", [[picking["id"]]])
            state = call("stock.picking", "read", [[picking["id"]]], {"fields": ["state"]})[0]["state"]
            if state != "assigned":
                raise RuntimeError(f"Stock insuffisant pour la livraison {picking['name']} (etat {state})")

        result = call(
            "stock.picking", "button_validate", [[picking["id"]]],
            {"context": {"skip_immediate": True, "skip_backorder": True, "skip_sms": True}},
        )
        if isinstance(result, dict):
            raise RuntimeError(f"Validation bloquee, assistant Odoo requis : {result.get('res_model')}")

        state = call("stock.picking", "read", [[picking["id"]]], {"fields": ["state"]})[0]["state"]
        if state != "done":
            raise RuntimeError(f"Livraison {picking['name']} non terminee (etat {state})")
        logger.info("Livraison validee : %s", picking["name"])


def lambda_handler(event, context):
    for record in event["Records"]:
        msg = json.loads(record["body"])
        validate_message(msg)
        order = get_or_create_order(msg)
        deliver(order)
        logger.info("Commande traitee : %s (%s)", msg["order_id"], order["name"])
    return {"processed": len(event["Records"])}
