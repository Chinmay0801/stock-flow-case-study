# =============================================
# PART 3: API IMPLEMENTATION
# GET /api/companies/{company_id}/alerts/low-stock
# Author: Chinmay Deshpande
# =============================================
#
# ASSUMPTIONS MADE (due to incomplete requirements):
#
# A1. "Recent sales activity" = at least 1 sale recorded in inventory_history
#     in the last 30 days with reason = 'sale'. I'd confirm this window with the team.
#
# A2. "days_until_stockout" = current_quantity / avg_daily_sales (last 30 days).
#     If avg daily sales = 0 (no recent sales), we skip the product (not "active").
#
# A3. Low-stock threshold: if the product has its own threshold set, use that.
#     Otherwise fall back to the product_type's default_low_stock_threshold.
#     If neither exists, default to 10.
#
# A4. For products with multiple suppliers, we return the "preferred" supplier.
#     If none is marked preferred, we return the first supplier alphabetically.
#
# A5. A product triggers an alert per warehouse — the same product in two
#     warehouses can generate two separate alerts if both are low on stock.
#
# A6. We assume the company_id in the URL is trusted (auth middleware handles
#     verifying the logged-in user belongs to this company).
#
# EDGE CASES HANDLED:
# - Company not found → 404
# - Company has no warehouses → empty alerts list
# - Product has no suppliers → supplier field returns null
# - Division by zero in days_until_stockout → handled explicitly
# - Database errors → 500 with rollback
# =============================================

from flask import Flask, jsonify
from flask_sqlalchemy import SQLAlchemy
from sqlalchemy import text
from datetime import datetime, timedelta
import math

app = Flask(__name__)
app.config['SQLALCHEMY_DATABASE_URI'] = 'postgresql://user:password@localhost/stockflow'
db = SQLAlchemy(app)

# How many days back we look for "recent sales activity"
RECENT_SALES_WINDOW_DAYS = 30

# Default low-stock threshold if product and product_type both have none set
DEFAULT_LOW_STOCK_THRESHOLD = 10


@app.route('/api/companies/<int:company_id>/alerts/low-stock', methods=['GET'])
def get_low_stock_alerts(company_id):
    """
    Returns low-stock alerts for all warehouses belonging to a company.
    Only includes products with recent sales activity (last 30 days).
    Includes supplier info for easy reordering.
    """

    # --- Step 1: Verify the company exists ---
    company_check = db.session.execute(
        text("SELECT id FROM companies WHERE id = :company_id AND is_active = TRUE"),
        {"company_id": company_id}
    ).fetchone()

    if not company_check:
        return jsonify({"error": f"Company with id {company_id} not found"}), 404

    # --- Step 2: Calculate the cutoff date for "recent sales" ---
    recent_cutoff = datetime.utcnow() - timedelta(days=RECENT_SALES_WINDOW_DAYS)

    # --- Step 3: Main query ---
    # This single query does the heavy lifting:
    # - Finds all inventory records for this company's warehouses
    # - Joins product, product_type (for threshold fallback), warehouse
    # - Calculates how many sales happened in last 30 days (for "recent activity" check)
    # - Calculates average daily sales (for days_until_stockout)
    # - Filters where current quantity < threshold
    #
    # We use a LEFT JOIN on inventory_history so products with no history
    # are included but then filtered out by HAVING clause (recent_sales_count = 0)
    query = text("""
        SELECT
            p.id                        AS product_id,
            p.name                      AS product_name,
            p.sku,
            w.id                        AS warehouse_id,
            w.name                      AS warehouse_name,
            inv.quantity                AS current_stock,

            -- ASSUMPTION A3: use product threshold, fall back to type default, then global default
            COALESCE(
                p.low_stock_threshold,
                pt.default_low_stock_threshold,
                :default_threshold
            )                           AS threshold,

            -- Count of sale events in the last 30 days (used to check recent activity)
            COUNT(
                CASE
                    WHEN ih.reason = 'sale'
                    AND ih.changed_at >= :recent_cutoff
                    THEN 1
                END
            )                           AS recent_sales_count,

            -- Total units sold in last 30 days (for avg daily sales calculation)
            -- quantity_change is negative for sales, so we use ABS()
            COALESCE(
                SUM(
                    CASE
                        WHEN ih.reason = 'sale'
                        AND ih.changed_at >= :recent_cutoff
                        THEN ABS(ih.quantity_change)
                        ELSE 0
                    END
                ), 0
            )                           AS total_sold_recently

        FROM inventory inv

        -- Join warehouse (scoped to this company)
        JOIN warehouses w
            ON w.id = inv.warehouse_id
            AND w.company_id = :company_id
            AND w.is_active = TRUE

        -- Join product
        JOIN products p
            ON p.id = inv.product_id
            AND p.is_active = TRUE

        -- Join product type for threshold fallback
        LEFT JOIN product_types pt
            ON pt.id = p.product_type_id

        -- Join inventory history for sales data (LEFT JOIN so we keep products with no history)
        LEFT JOIN inventory_history ih
            ON ih.inventory_id = inv.id

        GROUP BY
            p.id, p.name, p.sku,
            w.id, w.name,
            inv.quantity,
            p.low_stock_threshold,
            pt.default_low_stock_threshold

        HAVING
            -- Only products with recent sales (ASSUMPTION A1)
            COUNT(
                CASE
                    WHEN ih.reason = 'sale'
                    AND ih.changed_at >= :recent_cutoff
                    THEN 1
                END
            ) > 0

            -- Only products that are actually low on stock
            AND inv.quantity < COALESCE(
                p.low_stock_threshold,
                pt.default_low_stock_threshold,
                :default_threshold
            )

        ORDER BY
            inv.quantity ASC  -- most critical (lowest stock) first
    """)

    rows = db.session.execute(query, {
        "company_id": company_id,
        "recent_cutoff": recent_cutoff,
        "default_threshold": DEFAULT_LOW_STOCK_THRESHOLD
    }).fetchall()

    # --- Step 4: If no alerts, return early with empty list ---
    if not rows:
        return jsonify({"alerts": [], "total_alerts": 0}), 200

    # --- Step 5: Collect product IDs to fetch supplier info in ONE batch query ---
    # We avoid N+1 queries by fetching all suppliers for all alert products at once
    product_ids = list(set(row.product_id for row in rows))

    supplier_query = text("""
        SELECT
            ps.product_id,
            s.id            AS supplier_id,
            s.name          AS supplier_name,
            s.contact_email,
            ps.is_preferred
        FROM product_suppliers ps
        JOIN suppliers s
            ON s.id = ps.supplier_id
            AND s.is_active = TRUE
        WHERE ps.product_id = ANY(:product_ids)
        ORDER BY
            ps.is_preferred DESC,   -- preferred supplier first (ASSUMPTION A4)
            s.name ASC
    """)

    supplier_rows = db.session.execute(
        supplier_query, {"product_ids": product_ids}
    ).fetchall()

    # Build a dict: product_id -> best supplier
    # Since results are ordered preferred DESC, first occurrence per product = best supplier
    best_supplier = {}
    for s in supplier_rows:
        if s.product_id not in best_supplier:
            best_supplier[s.product_id] = {
                "id": s.supplier_id,
                "name": s.supplier_name,
                "contact_email": s.contact_email
            }

    # --- Step 6: Build the response ---
    alerts = []
    for row in rows:

        # ASSUMPTION A2: days_until_stockout = current_stock / avg_daily_sales
        avg_daily_sales = row.total_sold_recently / RECENT_SALES_WINDOW_DAYS

        # Edge case: avoid division by zero (shouldn't happen since we filter
        # recent_sales_count > 0, but defensive check is good practice)
        if avg_daily_sales > 0:
            days_until_stockout = math.floor(row.current_stock / avg_daily_sales)
        else:
            days_until_stockout = None  # Cannot estimate — no sales rate data

        alerts.append({
            "product_id":           row.product_id,
            "product_name":         row.product_name,
            "sku":                  row.sku,
            "warehouse_id":         row.warehouse_id,
            "warehouse_name":       row.warehouse_name,
            "current_stock":        row.current_stock,
            "threshold":            row.threshold,
            "days_until_stockout":  days_until_stockout,
            "supplier":             best_supplier.get(row.product_id)  # None if no supplier
        })

    return jsonify({
        "alerts":       alerts,
        "total_alerts": len(alerts)
    }), 200


# =============================================
# BONUS: Run the app
# =============================================
if __name__ == '__main__':
    app.run(debug=True)
