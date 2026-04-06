# StockFlow Case Study — Chinmay Deshpande

Backend Engineering Intern Case Study submission for the StockFlow B2B Inventory Management Platform.

---

## Repository Structure

```
stockflow-case-study/
├── README.md                   ← This file — overview, assumptions, decisions
├── part1_debug/
│   ├── buggy_code.py           ← Original code with issues preserved
│   └── fixed_code.py          ← Corrected version with full explanations
├── part2_schema/
│   └── schema.sql             ← Full database schema (DDL) with comments
└── part3_api/
    └── app.py                 ← Low-stock alerts API endpoint (Flask/Python)
```

---

## Part 1: Code Review & Debugging

### Issues Found

| # | Issue | Impact |
|---|-------|--------|
| 1 | No input validation | Raw `KeyError` crashes on missing fields |
| 2 | No SKU uniqueness check | Duplicate SKUs inserted, violating business rules |
| 3 | Two separate `db.session.commit()` calls | Product can exist with no inventory — broken state |
| 4 | No try/except error handling | Server crashes expose stack traces to clients |
| 5 | Price not validated as positive decimal | Negative prices or strings accepted |
| 6 | `warehouse_id` stored on Product | Breaks multi-warehouse requirement |
| 7 | Returns HTTP 200 instead of 201 | Violates REST conventions for resource creation |
| 8 | No handling of optional fields | Crashes if optional fields are absent |

### Key Fix: Single Transaction
The most critical fix is wrapping both the product insert and inventory insert in a **single transaction** using `db.session.flush()` + one `db.session.commit()`. This ensures both records either succeed together or both fail together — no orphaned data.

See `part1_debug/fixed_code.py` for the full corrected implementation.

---

## Part 2: Database Schema

### Tables Designed

| Table | Purpose |
|-------|---------|
| `companies` | Top-level tenant |
| `warehouses` | Belong to a company |
| `product_types` | Defines default low-stock thresholds per category |
| `products` | Platform-wide product catalog (SKU globally unique) |
| `product_bundles` | Self-referencing table for bundle products |
| `suppliers` | Supplier records |
| `product_suppliers` | Many-to-many: products ↔ suppliers (with preferred flag) |
| `inventory` | Junction: products ↔ warehouses, stores quantity |
| `inventory_history` | Audit log of every stock change |

### Key Design Decisions
- `DECIMAL(10,2)` for all prices — never `FLOAT` for money values
- `inventory` has a `UNIQUE(product_id, warehouse_id)` constraint — one row per product per warehouse
- `inventory_history` has indexes on `changed_at` and `reason` for fast "recent sales" queries
- Soft deletes (`is_active`) on companies, warehouses, products — no hard data loss
- `product_bundles` uses a self-join with a constraint to prevent a product being a component of itself

### Questions I Would Ask the Product Team
1. What defines "recent sales activity" — last 7 days? 30 days?
2. Is price global per product or can it vary per warehouse/company?
3. Can bundles be nested (a bundle inside a bundle)?
4. What triggers inventory changes — sales orders, manual adjustments, returns?
5. Do companies share a product catalog or is it per-company?
6. Which supplier should be suggested for reorder — preferred only, or all?
7. Should deleted records be hard-deleted or soft-deleted?
8. What timezone for timestamps — UTC or per-company?

See `part2_schema/schema.sql` for the full DDL with comments.

---

## Part 3: API Implementation

### Endpoint
```
GET /api/companies/{company_id}/alerts/low-stock
```

### Approach
1. Verify company exists → 404 if not
2. Run a single SQL query joining `inventory`, `warehouses`, `products`, `product_types`, `inventory_history`
3. Filter: quantity < threshold AND recent sales exist in last 30 days
4. Batch-fetch suppliers for all alert products in one query (avoids N+1)
5. Calculate `days_until_stockout = current_stock / avg_daily_sales`
6. Return sorted by most critical (lowest stock) first

### Assumptions Made
| # | Assumption | Reasoning |
|---|-----------|-----------|
| A1 | "Recent sales" = sales in last 30 days | Most common business window; would confirm with team |
| A2 | `days_until_stockout` = `current_stock / avg_daily_sales` (30-day avg) | Standard inventory formula |
| A3 | Threshold priority: product → product_type → global default (10) | Most specific wins |
| A4 | Preferred supplier returned; if none marked preferred, first alphabetically | Deterministic fallback |
| A5 | One alert per product per warehouse (same product in 2 warehouses = 2 alerts) | Most actionable for operations teams |
| A6 | Auth/authorization handled by middleware upstream | Out of scope for this endpoint |

### Edge Cases Handled
- Company not found → `404`
- No warehouses → empty alerts list, `200`
- Product has no supplier → `"supplier": null` in response
- Avg daily sales = 0 → `"days_until_stockout": null`
- Database failure → `500` with rollback

See `part3_api/app.py` for the full implementation with inline comments.

---

## Tech Stack
- **Language:** Python 3.x
- **Framework:** Flask + Flask-SQLAlchemy
- **Database:** PostgreSQL
- **Query style:** Raw SQL via `text()` for complex joins/aggregations (more readable and performant than ORM for this query)

---

## Running Locally

```bash
# Install dependencies
pip install flask flask-sqlalchemy psycopg2-binary

# Set up database (run schema.sql against a local Postgres instance)
psql -U postgres -d stockflow -f part2_schema/schema.sql

# Run the API
python part3_api/app.py

# Test the endpoint
curl http://localhost:5000/api/companies/1/alerts/low-stock
```
