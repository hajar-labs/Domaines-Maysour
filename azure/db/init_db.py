"""Crée les tables CoopShop et charge les produits de départ.

Variables d'environnement :
  DB_HOST (obligatoire), DB_PASSWORD (obligatoire),
  DB_NAME (défaut : coopshop), DB_USER (défaut : coopadmin),
  DB_SSLMODE (défaut : require)
"""
import os
import pathlib
import sys

import psycopg2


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
    sql = (pathlib.Path(__file__).parent / "schema.sql").read_text(encoding="utf-8")

    with conn, conn.cursor() as cur:
        cur.execute(sql)
        cur.execute("SELECT sku, name, stock, version FROM products ORDER BY sku")
        rows = cur.fetchall()
    conn.close()

    print(f"OK : tables créées, {len(rows)} produits en base :")
    for sku, name, stock, version in rows:
        print(f"  {sku:<14} {name:<32} stock={stock:<4} version={version}")


if __name__ == "__main__":
    main()
