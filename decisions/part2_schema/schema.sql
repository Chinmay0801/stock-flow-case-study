-- =============================================
-- PART 2: DATABASE SCHEMA DESIGN
-- StockFlow - B2B Inventory Management System
-- Author: Chinmay Deshpande
-- =============================================
--
-- DESIGN DECISIONS & JUSTIFICATIONS:
--
-- 1. Companies are the top-level tenant — all data is scoped to a company.
-- 2. Products are global (not per-company) since SKUs must be unique platform-wide.
--    Companies access products through inventory records in their warehouses.
-- 3. Inventory is a junction table between Products and Warehouses, storing quantity.
--    This supports "products in multiple warehouses" cleanly.
-- 4. inventory_history tracks every change to stock levels (audit trail).
-- 5. product_bundles is a self-referencing table to support bundle products.
-- 6. product_suppliers is many-to-many: one product can have multiple suppliers,
--    one supplier can supply multiple products.
-- 7. Indexes added on all foreign keys and frequently queried columns.
-- 8. DECIMAL(10,2) used for all prices — never use FLOAT for money.
--
-- QUESTIONS I WOULD ASK THE PRODUCT TEAM (Missing Requirements):
-- Q1. What defines "recent sales activity"? Last 7 days? 30 days?
-- Q2. What is the low-stock threshold per product type? Is it stored per product or
--     is there a global default per type?
-- Q3. Can a product have multiple suppliers? Which one is "preferred" for reorder alerts?
-- Q4. Is price global per product, or can it vary per warehouse/company?
-- Q5. Are bundles nested (a bundle inside another bundle)?
-- Q6. What triggers an inventory change? Sales orders, manual adjustments, returns?
-- Q7. Do companies share a product catalog or does each company have its own?
-- Q8. Is there a concept of "purchase orders" to suppliers that we need to track?
-- Q9. Should deleted products be hard-deleted or soft-deleted (archived)?
-- Q10. What timezone should timestamps use — UTC or per-company timezone?
-- =============================================


-- =============================================
-- COMPANIES (top-level tenant)
-- =============================================
CREATE TABLE companies (
    id          SERIAL PRIMARY KEY,
    name        VARCHAR(255) NOT NULL,
    email       VARCHAR(255) UNIQUE NOT NULL,
    created_at  TIMESTAMP NOT NULL DEFAULT NOW(),
    updated_at  TIMESTAMP NOT NULL DEFAULT NOW(),
    is_active   BOOLEAN NOT NULL DEFAULT TRUE   -- soft delete
);


-- =============================================
-- WAREHOUSES (belong to a company)
-- =============================================
CREATE TABLE warehouses (
    id          SERIAL PRIMARY KEY,
    company_id  INTEGER NOT NULL REFERENCES companies(id) ON DELETE CASCADE,
    name        VARCHAR(255) NOT NULL,
    location    TEXT,                           -- address / city / region
    created_at  TIMESTAMP NOT NULL DEFAULT NOW(),
    is_active   BOOLEAN NOT NULL DEFAULT TRUE
);

CREATE INDEX idx_warehouses_company_id ON warehouses(company_id);


-- =============================================
-- PRODUCT TYPES (defines low-stock threshold rules)
-- =============================================
CREATE TABLE product_types (
    id                      SERIAL PRIMARY KEY,
    name                    VARCHAR(100) NOT NULL UNIQUE,  -- e.g. "Electronics", "Perishable"
    default_low_stock_threshold INTEGER NOT NULL DEFAULT 10
);


-- =============================================
-- PRODUCTS (platform-wide, SKU is globally unique)
-- =============================================
CREATE TABLE products (
    id                  SERIAL PRIMARY KEY,
    sku                 VARCHAR(100) NOT NULL UNIQUE,   -- globally unique per platform
    name                VARCHAR(255) NOT NULL,
    description         TEXT,
    price               DECIMAL(10, 2) NOT NULL CHECK (price >= 0),
    product_type_id     INTEGER REFERENCES product_types(id) ON DELETE SET NULL,
    low_stock_threshold INTEGER,                        -- NULL = use product_type default
    is_bundle           BOOLEAN NOT NULL DEFAULT FALSE,
    created_at          TIMESTAMP NOT NULL DEFAULT NOW(),
    updated_at          TIMESTAMP NOT NULL DEFAULT NOW(),
    is_active           BOOLEAN NOT NULL DEFAULT TRUE   -- soft delete
);

CREATE INDEX idx_products_sku ON products(sku);
CREATE INDEX idx_products_product_type_id ON products(product_type_id);


-- =============================================
-- PRODUCT BUNDLES (self-referencing for bundle products)
-- e.g. "Starter Kit" bundle contains 2x "Widget A" and 1x "Cable B"
-- =============================================
CREATE TABLE product_bundles (
    bundle_product_id       INTEGER NOT NULL REFERENCES products(id) ON DELETE CASCADE,
    component_product_id    INTEGER NOT NULL REFERENCES products(id) ON DELETE CASCADE,
    quantity                INTEGER NOT NULL CHECK (quantity > 0),
    PRIMARY KEY (bundle_product_id, component_product_id),
    -- A product cannot be a component of itself
    CONSTRAINT no_self_bundle CHECK (bundle_product_id != component_product_id)
);

CREATE INDEX idx_product_bundles_component ON product_bundles(component_product_id);


-- =============================================
-- SUPPLIERS
-- =============================================
CREATE TABLE suppliers (
    id              SERIAL PRIMARY KEY,
    name            VARCHAR(255) NOT NULL,
    contact_email   VARCHAR(255),
    contact_phone   VARCHAR(50),
    address         TEXT,
    created_at      TIMESTAMP NOT NULL DEFAULT NOW(),
    is_active       BOOLEAN NOT NULL DEFAULT TRUE
);


-- =============================================
-- PRODUCT <-> SUPPLIER (many-to-many)
-- A product can have multiple suppliers; one is marked as preferred for alerts
-- =============================================
CREATE TABLE product_suppliers (
    product_id      INTEGER NOT NULL REFERENCES products(id) ON DELETE CASCADE,
    supplier_id     INTEGER NOT NULL REFERENCES suppliers(id) ON DELETE CASCADE,
    is_preferred    BOOLEAN NOT NULL DEFAULT FALSE,   -- preferred supplier for reorder alerts
    unit_cost       DECIMAL(10, 2),                   -- cost from this specific supplier
    lead_time_days  INTEGER,                          -- how many days to restock from this supplier
    PRIMARY KEY (product_id, supplier_id)
);

CREATE INDEX idx_product_suppliers_supplier_id ON product_suppliers(supplier_id);


-- =============================================
-- INVENTORY (junction: product <-> warehouse, with quantity)
-- This allows the same product to exist in multiple warehouses
-- =============================================
CREATE TABLE inventory (
    id              SERIAL PRIMARY KEY,
    product_id      INTEGER NOT NULL REFERENCES products(id) ON DELETE CASCADE,
    warehouse_id    INTEGER NOT NULL REFERENCES warehouses(id) ON DELETE CASCADE,
    quantity        INTEGER NOT NULL DEFAULT 0 CHECK (quantity >= 0),
    updated_at      TIMESTAMP NOT NULL DEFAULT NOW(),
    UNIQUE (product_id, warehouse_id)               -- one record per product per warehouse
);

CREATE INDEX idx_inventory_product_id ON inventory(product_id);
CREATE INDEX idx_inventory_warehouse_id ON inventory(warehouse_id);
-- Composite index for the most common query: "all products in a warehouse"
CREATE INDEX idx_inventory_warehouse_product ON inventory(warehouse_id, product_id);


-- =============================================
-- INVENTORY HISTORY (audit log of every stock change)
-- =============================================
CREATE TABLE inventory_history (
    id              SERIAL PRIMARY KEY,
    inventory_id    INTEGER NOT NULL REFERENCES inventory(id) ON DELETE CASCADE,
    quantity_change INTEGER NOT NULL,               -- positive = stock in, negative = stock out
    quantity_after  INTEGER NOT NULL,               -- snapshot of quantity after this change
    reason          VARCHAR(100),                   -- e.g. 'sale', 'manual_adjustment', 'return', 'restock'
    reference_id    INTEGER,                        -- optional: link to a sales order or purchase order
    changed_by      INTEGER REFERENCES companies(id),  -- which company made the change
    changed_at      TIMESTAMP NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_inventory_history_inventory_id ON inventory_history(inventory_id);
-- Index for "recent sales" queries used in low-stock alerts
CREATE INDEX idx_inventory_history_changed_at ON inventory_history(changed_at);
CREATE INDEX idx_inventory_history_reason ON inventory_history(reason);
