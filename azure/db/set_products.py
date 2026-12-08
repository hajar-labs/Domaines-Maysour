"""Aligne le catalogue CoopShop sur les produits réels d'Odoo (liste fournie par l'équipe AWS).

- ajoute ou met à jour les 6 produits ci-dessous (stock remis au stock initial, version remise à 0
  pour que le prochain webhook d'Odoo reprenne la main) ;
- supprime les produits qui ne sont pas dans la liste, ainsi que les commandes de test qui les
  contiennent (sinon la Lambda d'Odoo les rejetterait : « SKU inconnu »).

Demande une confirmation avant de modifier quoi que ce soit (option --yes pour la passer).
Rejouable sans risque.

Variables d'environnement : DB_HOST et DB_PASSWORD (obligatoires),
DB_NAME (coopshop), DB_USER (coopadmin), DB_SSLMODE (require).
"""
import os
import sys

import psycopg2

PRODUCTS = [
    # sku, nom, description, prix (DH), stock initial, image dans le bucket GCP
    ("BEURRE-250G", "Beurre doux 250 g", "Beurre doux de la coopérative, plaquette de 250 g", 70.00, 100, "beurre-250g.jpg"),
    ("CAMEMBERT-250G", "Camembert 250 g", "Camembert fermier, boîte de 250 g", 80.00, 350, "camembert-250g.jpg"),
    ("CREME-200ML", "Crème fraîche 200 ml", "Crème fraîche épaisse, pot de 200 ml", 30.00, 200, "creme-200ml.jpg"),
    ("FROMAGE-FRAIS-200G", "Fromage frais 200 g", "Fromage frais fermier, barquette de 200 g", 30.00, 450, "fromage-frais-200g.jpg"),
    ("LAIT-DEMI-1L", "Lait demi-écrémé 1 L", "Lait demi-écrémé, bouteille de 1 L", 29.79, 80, "lait-demi-1l.jpg"),
    ("LAIT-1L", "Lait entier 1 L", "Lait entier de la coopérative, bouteille de 1 L", 10.00, 500, "lait-1l.jpg"),
]


def main() -> None:
    try:
        host = os.environ["DB_HOST"]
        password = os.environ["DB_PASSWORD"]
    except KeyError as missing:
        sys.exit(f"Variable d'environnement manquante : {missing}")

    conn = psycopg2.connect(
        host=host,
        dbname=os.environ.get("DB_NAME", "coopshop"),
        user=os.environ.get("DB_USER", "coopadmin"),
        password=password,
        sslmode=os.environ.get("DB_SSLMODE", "require"),
        connect_timeout=15,
    )
    keep = [p[0] for p in PRODUCTS]

    with conn, conn.cursor() as cur:
        cur.execute("SELECT sku FROM products WHERE sku <> ALL(%s) ORDER BY sku", (keep,))
        old_skus = [r[0] for r in cur.fetchall()]
        cur.execute(
            "SELECT o.id, o.customer_name, o.status, o.queued_at IS NOT NULL "
            "FROM orders o WHERE EXISTS (SELECT 1 FROM order_lines l WHERE l.order_id = o.id AND l.sku <> ALL(%s)) "
            "ORDER BY o.created_at",
            (keep,),
        )
        doomed = cur.fetchall()

        print(f"Produits à ajouter ou mettre à jour : {', '.join(keep)}")
        print(f"Produits à supprimer               : {', '.join(old_skus) or 'aucun'}")
        print(f"Commandes supprimées avec eux      : {len(doomed)}")
        for order_id, name, status, sent in doomed:
            print(f"   - {order_id}  ({name}, {status}, {'déjà envoyée à SQS' if sent else 'jamais envoyée'})")
        if any(sent for *_, sent in doomed):
            print("ATTENTION : certaines de ces commandes sont déjà parties dans SQS.")

        if "--yes" not in sys.argv:
            if input("Tape OUI pour continuer : ").strip() != "OUI":
                conn.rollback()
                sys.exit("Annulé, rien n'a été modifié.")

        if doomed:
            cur.execute("DELETE FROM orders WHERE id = ANY(%s::uuid[])", ([str(d[0]) for d in doomed],))
        if old_skus:
            cur.execute("DELETE FROM products WHERE sku = ANY(%s)", (old_skus,))
        for sku, name, description, price, stock, image in PRODUCTS:
            cur.execute(
                """INSERT INTO products (sku, name, description, price, stock, version, image_file)
                   VALUES (%s, %s, %s, %s, %s, 0, %s)
                   ON CONFLICT (sku) DO UPDATE SET
                       name = EXCLUDED.name, description = EXCLUDED.description, price = EXCLUDED.price,
                       stock = EXCLUDED.stock, version = 0, image_file = EXCLUDED.image_file, updated_at = now()""",
                (sku, name, description, price, stock, image),
            )
        cur.execute("SELECT sku, name, price, stock, version FROM products ORDER BY sku")
        rows = cur.fetchall()
    conn.close()

    print(f"\nOK : {len(rows)} produits en base :")
    for sku, name, price, stock, version in rows:
        print(f"  {sku:<20} {name:<24} {price:>7} DH  stock={stock:<4} version={version}")


if __name__ == "__main__":
    main()
