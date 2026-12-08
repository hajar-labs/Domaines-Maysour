-- CoopShop : schéma PostgreSQL (catalogue + commandes)
-- Rejouable sans risque : CREATE ... IF NOT EXISTS et INSERT ... ON CONFLICT DO NOTHING.

CREATE TABLE IF NOT EXISTS products (
    sku         TEXT PRIMARY KEY,                      -- code produit, identique au code article dans Odoo
    name        TEXT NOT NULL,
    description TEXT,
    price       NUMERIC(10,2) NOT NULL CHECK (price >= 0),
    stock       INTEGER NOT NULL DEFAULT 0 CHECK (stock >= 0),
    version     BIGINT  NOT NULL DEFAULT 0,            -- numéro de version envoyé par Odoo (étapes 6 et 7)
    image_file  TEXT,                                  -- nom du fichier dans le bucket GCP
    updated_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS orders (
    id             UUID PRIMARY KEY,                   -- identifiant unique envoyé dans SQS
    customer_name  TEXT NOT NULL,
    customer_email TEXT,
    status         TEXT NOT NULL DEFAULT 'PENDING',
    queued_at      TIMESTAMPTZ,                        -- NULL tant que le message n'est pas parti dans SQS
    created_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS order_lines (
    id         SERIAL PRIMARY KEY,
    order_id   UUID NOT NULL REFERENCES orders(id) ON DELETE CASCADE,
    sku        TEXT NOT NULL REFERENCES products(sku),
    qty        INTEGER NOT NULL CHECK (qty > 0),
    unit_price NUMERIC(10,2) NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_orders_created_at ON orders (created_at DESC);
CREATE INDEX IF NOT EXISTS idx_order_lines_order ON order_lines (order_id);

-- Produits de départ : les produits réels d'Odoo (codes identiques, en majuscules).
-- Pour réaligner une base existante sur cette liste : python db\set_products.py
INSERT INTO products (sku, name, description, price, stock, image_file) VALUES
    ('BEURRE-250G',        'Beurre doux 250 g',     'Beurre doux de la coopérative, plaquette de 250 g', 70.00, 100, 'beurre-250g.jpg'),
    ('CAMEMBERT-250G',     'Camembert 250 g',       'Camembert fermier, boîte de 250 g',                 80.00, 350, 'camembert-250g.jpg'),
    ('CREME-200ML',        'Crème fraîche 200 ml',  'Crème fraîche épaisse, pot de 200 ml',              30.00, 200, 'creme-200ml.jpg'),
    ('FROMAGE-FRAIS-200G', 'Fromage frais 200 g',   'Fromage frais fermier, barquette de 200 g',         30.00, 450, 'fromage-frais-200g.jpg'),
    ('LAIT-DEMI-1L',       'Lait demi-écrémé 1 L',  'Lait demi-écrémé, bouteille de 1 L',                29.79,  80, 'lait-demi-1l.jpg'),
    ('LAIT-1L',            'Lait entier 1 L',       'Lait entier de la coopérative, bouteille de 1 L',   10.00, 500, 'lait-1l.jpg')
ON CONFLICT (sku) DO NOTHING;
