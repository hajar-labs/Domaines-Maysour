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

-- Produits de départ. Les codes (sku) doivent être les mêmes dans Odoo.
INSERT INTO products (sku, name, description, price, stock, image_file) VALUES
    ('LAIT-1L',       'Lait frais 1 L',            'Lait entier de la coopérative, bouteille 1 L',       8.50, 120, 'lait-1l.jpg'),
    ('LBEN-1L',       'Lben 1 L',                  'Lait fermenté traditionnel, bouteille 1 L',          7.00,  80, 'lben-1l.jpg'),
    ('YAOURT-NAT',    'Yaourt nature',             'Pot de 125 g, sans sucre ajouté',                    2.50, 200, 'yaourt-nature.jpg'),
    ('YAOURT-FRAISE', 'Yaourt à la fraise',        'Pot de 125 g, morceaux de fraise',                   3.00, 150, 'yaourt-fraise.jpg'),
    ('FROM-FRAIS',    'Fromage frais (jben) 250 g','Fromage frais fermier, barquette de 250 g',         14.00,  60, 'fromage-frais.jpg'),
    ('FROM-CHEVRE',   'Fromage de chèvre 200 g',   'Fromage de chèvre affiné, 200 g',                   28.00,  40, 'fromage-chevre.jpg'),
    ('FROM-PRESSE',   'Fromage à pâte pressée 300 g','Fromage à pâte pressée, portion de 300 g',        32.00,  35, 'fromage-presse.jpg')
ON CONFLICT (sku) DO NOTHING;
