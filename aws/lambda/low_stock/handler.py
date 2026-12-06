"""Lambda "alerte stock bas" : appelée par Odoo, envoie un email via SES."""
import logging
import os

import boto3

logger = logging.getLogger()
logger.setLevel(logging.INFO)

SENDER = os.environ["ALERT_SENDER"]
RECIPIENT = os.environ["ALERT_RECIPIENT"]

ses = boto3.client("sesv2")


def lambda_handler(event, context):
    sku = event["product"]
    name = event.get("name") or sku
    stock = int(event["stock"])
    threshold = int(event["threshold"])

    subject = f"[Domaines Maysour] Stock bas : {name} ({stock} restants)"
    body = (
        "Bonjour,\n\n"
        f"Le stock du produit « {name} » ({sku}) est passé à {stock} unité(s), "
        f"sous le seuil d'alerte de {threshold}.\n\n"
        "Pensez à planifier un réapprovisionnement.\n\n"
        "Message automatique - Domaines Maysour (Odoo)"
    )

    ses.send_email(
        FromEmailAddress=SENDER,
        Destination={"ToAddresses": [RECIPIENT]},
        Content={
            "Simple": {
                "Subject": {"Data": subject, "Charset": "UTF-8"},
                "Body": {"Text": {"Data": body, "Charset": "UTF-8"}},
            }
        },
    )
    logger.info("Alerte envoyée pour %s (stock %s < %s)", sku, stock, threshold)
    return {"sent": True, "product": sku}
