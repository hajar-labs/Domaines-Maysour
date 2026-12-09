"""Domaines Maysour - boutique en ligne (Flask, Azure App Service).

Parcours (étapes 1 à 3 du schéma) :
  1. le client passe commande en HTTPS
  2. la commande est enregistrée en base avec le statut PENDING
  3. elle est envoyée dans la file SQS avec un identifiant unique (order_id)

Variables d'environnement (fournies par Terraform / Key Vault) :
  DB_HOST, DB_NAME, DB_USER, DB_PASSWORD, [DB_SSLMODE=require]
  SQS_QUEUE_URL, AWS_DEFAULT_REGION, AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY
  IMAGE_BASE_URL (optionnel) : adresse publique du bucket GCP des images
  ADMIN_TOKEN (optionnel)    : active POST /admin/resend
"""
import hmac
import json
import logging
import os
import re
import uuid
from contextlib import contextmanager

import boto3
import psycopg2
import psycopg2.extras
from botocore.config import Config
from flask import Flask, abort, jsonify, redirect, render_template, request, url_for

app = Flask(__name__)
logging.basicConfig(level=logging.INFO)
log = logging.getLogger("maysour")

EMAIL_RE = re.compile(r"^[^@\s]+@[^@\s]+\.[^@\s]+$")


# --------------------------------------------------------------------------- base de données
@contextmanager
def db():
    """Connexion PostgreSQL : commit si tout va bien, rollback sinon, fermeture toujours."""
    conn = psycopg2.connect(
        host=os.environ["DB_HOST"],
        dbname=os.environ.get("DB_NAME", "coopshop"),
        user=os.environ.get("DB_USER", "coopadmin"),
        password=os.environ["DB_PASSWORD"],
        sslmode=os.environ.get("DB_SSLMODE", "require"),
        connect_timeout=10,
    )
    try:
        yield conn
        conn.commit()
    except Exception:
        conn.rollback()
        raise
    finally:
        conn.close()


def dict_cursor(conn):
    return conn.cursor(cursor_factory=psycopg2.extras.RealDictCursor)


def image_url(image_file):
    base = os.environ.get("IMAGE_BASE_URL", "").strip().rstrip("/")
    return f"{base}/{image_file}" if base and image_file else None


@app.context_processor
def inject_logo():
    return {"logo_url": image_url("logo.jpg")}


def load_products(cur):
    cur.execute(
        "SELECT sku, name, description, price, stock, image_file FROM products ORDER BY name"
    )
    products = cur.fetchall()
    for product in products:
        product["image_url"] = image_url(product["image_file"])
    return products


# --------------------------------------------------------------------------- SQS (étape 3)
def queue_url():
    url = os.environ.get("SQS_QUEUE_URL", "").strip()
    if not url or url == "A-REMPLIR":
        raise RuntimeError("SQS_QUEUE_URL n'est pas encore configurée")
    return url


def send_to_sqs(order_id, lines):
    """Envoie la commande dans SQS. Format convenu avec l'équipe AWS :
    {"order_id": "<uuid>", "lines": [{"product": "<sku>", "qty": 2}]}
    """
    url = queue_url()
    sqs = boto3.client(
        "sqs",
        region_name=os.environ.get("AWS_DEFAULT_REGION", "eu-north-1"),
        config=Config(
            connect_timeout=5,
            read_timeout=10,
            retries={"max_attempts": 3, "mode": "standard"},
        ),
    )
    params = {
        "QueueUrl": url,
        "MessageBody": json.dumps({"order_id": str(order_id), "lines": lines}),
    }
    if url.endswith(".fifo"):  # file FIFO : l'identifiant unique sert aussi de déduplication
        params["MessageGroupId"] = "orders"
        params["MessageDeduplicationId"] = str(order_id)
    sqs.send_message(**params)


def mark_queued(order_id):
    with db() as conn, conn.cursor() as cur:
        cur.execute("UPDATE orders SET queued_at = now() WHERE id = %s", (str(order_id),))


# --------------------------------------------------------------------------- pages
@app.get("/")
def index():
    with db() as conn, dict_cursor(conn) as cur:
        products = load_products(cur)
    return render_template("index.html", products=products, errors=[], form={})


@app.post("/order")
def create_order():
    errors = []
    name = request.form.get("customer_name", "").strip()
    email = request.form.get("customer_email", "").strip()

    if not name:
        errors.append("Merci d'indiquer votre nom.")
    elif len(name) > 100:
        errors.append("Le nom est trop long (100 caractères maximum).")
    if email and (len(email) > 150 or not EMAIL_RE.match(email)):
        errors.append("L'adresse e-mail n'est pas valide.")

    with db() as conn, dict_cursor(conn) as cur:
        products = load_products(cur)

    quantities = {}
    for product in products:
        raw = request.form.get(f"qty_{product['sku']}", "").strip()
        if raw in ("", "0"):
            continue
        try:
            qty = int(raw)
        except ValueError:
            errors.append(f"Quantité invalide pour « {product['name']} ».")
            continue
        if qty < 0:
            errors.append(f"Quantité invalide pour « {product['name']} ».")
        elif qty > product["stock"]:
            errors.append(
                f"Stock insuffisant pour « {product['name']} » (disponible : {product['stock']})."
            )
        else:
            quantities[product["sku"]] = qty

    if not quantities and not errors:
        errors.append("Choisissez au moins un produit.")

    if errors:
        return render_template("index.html", products=products, errors=errors, form=request.form), 400

    # Étape 2 : enregistrement en base, statut PENDING (une seule transaction)
    order_id = uuid.uuid4()
    prices = {p["sku"]: p["price"] for p in products}
    lines = [{"product": sku, "qty": qty} for sku, qty in quantities.items()]

    with db() as conn, conn.cursor() as cur:
        cur.execute(
            "INSERT INTO orders (id, customer_name, customer_email, status) VALUES (%s, %s, %s, 'PENDING')",
            (str(order_id), name, email or None),
        )
        for sku, qty in quantities.items():
            cur.execute(
                "INSERT INTO order_lines (order_id, sku, qty, unit_price) VALUES (%s, %s, %s, %s)",
                (str(order_id), sku, qty, prices[sku]),
            )

    # Étape 3 : envoi dans SQS. Si ça échoue, la commande reste PENDING avec queued_at vide
    # et pourra être renvoyée plus tard (POST /admin/resend).
    try:
        send_to_sqs(order_id, lines)
        mark_queued(order_id)
    except Exception:
        log.exception("Envoi SQS impossible pour la commande %s", order_id)

    return redirect(url_for("order_detail", order_id=order_id))


@app.get("/order/<uuid:order_id>")
def order_detail(order_id):
    with db() as conn, dict_cursor(conn) as cur:
        cur.execute(
            "SELECT id, customer_name, status, queued_at, created_at FROM orders WHERE id = %s",
            (str(order_id),),
        )
        order = cur.fetchone()
        if order is None:
            abort(404)
        cur.execute(
            """SELECT p.name, l.qty, l.unit_price, l.qty * l.unit_price AS total
               FROM order_lines l JOIN products p ON p.sku = l.sku
               WHERE l.order_id = %s ORDER BY p.name""",
            (str(order_id),),
        )
        lines = cur.fetchall()
    total = sum(line["total"] for line in lines)
    return render_template("order.html", order=order, lines=lines, total=total)


@app.get("/orders")
def orders():
    """Dernières commandes (sans données personnelles) : pratique pour la démonstration."""
    with db() as conn, dict_cursor(conn) as cur:
        cur.execute(
            """SELECT o.id, o.status, o.created_at, o.queued_at,
                      COALESCE(SUM(l.qty), 0) AS items,
                      COALESCE(SUM(l.qty * l.unit_price), 0) AS total
               FROM orders o LEFT JOIN order_lines l ON l.order_id = o.id
               GROUP BY o.id ORDER BY o.created_at DESC LIMIT 20"""
        )
        rows = cur.fetchall()
    return render_template("orders.html", orders=rows)


@app.get("/health")
def health():
    try:
        with db() as conn, conn.cursor() as cur:
            cur.execute("SELECT 1")
        return jsonify(status="ok", db=True)
    except Exception:
        log.exception("health: base injoignable")
        return jsonify(status="degraded", db=False), 503


@app.post("/admin/resend")
def resend_pending():
    """Renvoie dans SQS les commandes PENDING qui n'y sont jamais parties.
    Désactivé (404) tant que ADMIN_TOKEN n'est pas défini.
    Appel : POST /admin/resend avec l'en-tête X-Admin-Token.
    """
    token = os.environ.get("ADMIN_TOKEN", "")
    if not token:
        abort(404)
    given = request.headers.get("X-Admin-Token", "")
    if not hmac.compare_digest(given.encode(), token.encode()):
        abort(403)

    with db() as conn, dict_cursor(conn) as cur:
        cur.execute(
            "SELECT id FROM orders WHERE status = 'PENDING' AND queued_at IS NULL "
            "ORDER BY created_at LIMIT 50"
        )
        pending = [row["id"] for row in cur.fetchall()]

    sent, failed = 0, 0
    for order_id in pending:
        with db() as conn, dict_cursor(conn) as cur:
            cur.execute("SELECT sku, qty FROM order_lines WHERE order_id = %s ORDER BY id", (str(order_id),))
            lines = [{"product": r["sku"], "qty": r["qty"]} for r in cur.fetchall()]
        try:
            send_to_sqs(order_id, lines)
            mark_queued(order_id)
            sent += 1
        except Exception:
            log.exception("Renvoi SQS impossible pour la commande %s", order_id)
            failed += 1
    return jsonify(pending=len(pending), sent=sent, failed=failed)


if __name__ == "__main__":
    app.run(host="127.0.0.1", port=int(os.environ.get("PORT", 5000)), debug=False)
