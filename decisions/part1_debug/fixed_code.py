# =============================================
# FIXED CODE - Part 1: Code Review & Debugging
# Author: Chinmay Deshpande
# =============================================
#
# ISSUES FOUND IN ORIGINAL CODE:
#
# ISSUE 1 — No input validation
#   Impact: If any required field is missing, Python throws a raw KeyError
#   and the server returns an unformatted 500 error. Clients get no useful info.
#
# ISSUE 2 — No SKU uniqueness check
#   Impact: Duplicate SKUs get inserted into the DB, violating a core business
#   rule. Queries filtering by SKU will return multiple results causing data corruption.
#
# ISSUE 3 — Two separate db.session.commit() calls (NO TRANSACTION)
#   Impact: If the first commit (product) succeeds but the second (inventory)
#   fails, a product exists in DB with NO inventory record — a broken,
#   inconsistent state that's very hard to debug in production.
#
# ISSUE 4 — No error handling (no try/except)
#   Impact: Any unexpected error (DB down, network issue) crashes the server
#   and exposes internal stack traces to the client — a security risk.
#
# ISSUE 5 — Price not validated as a positive decimal
#   Impact: Negative prices or strings like "free" can be stored.
#
# ISSUE 6 — warehouse_id stored on Product model (wrong design)
#   Impact: Products can exist in MULTIPLE warehouses per requirements.
#   Storing warehouse_id directly on Product makes this impossible.
#   The warehouse link belongs only on the Inventory record.
#
# ISSUE 7 — Wrong HTTP status code returned (200 instead of 201)
#   Impact: REST convention says resource creation = 201 Created.
#   Returning 200 confuses API consumers and violates REST standards.
#
# ISSUE 8 — No handling of optional fields
#   Impact: Fields like description or initial_quantity might be optional,
#   but the code crashes if they are absent.
# =============================================

from flask import Flask, request, jsonify
from flask_sqlalchemy import SQLAlchemy
from decimal import Decimal, InvalidOperation

app = Flask(__name__)
app.config['SQLALCHEMY_DATABASE_URI'] = 'postgresql://user:password@localhost/stockflow'
db = SQLAlchemy(app)


# --- Models (minimal, for context) ---

class Product(db.Model):
    __tablename__ = 'products'
    id = db.Column(db.Integer, primary_key=True)
    name = db.Column(db.String(255), nullable=False)
    sku = db.Column(db.String(100), unique=True, nullable=False)  # UNIQUE enforced at DB level too
    price = db.Column(db.Numeric(10, 2), nullable=False)
    description = db.Column(db.Text, nullable=True)               # Optional field


class Inventory(db.Model):
    __tablename__ = 'inventory'
    id = db.Column(db.Integer, primary_key=True)
    product_id = db.Column(db.Integer, db.ForeignKey('products.id'), nullable=False)
    warehouse_id = db.Column(db.Integer, db.ForeignKey('warehouses.id'), nullable=False)
    quantity = db.Column(db.Integer, nullable=False, default=0)


# --- Fixed Endpoint ---

@app.route('/api/products', methods=['POST'])
def create_product():
    data = request.get_json()

    # FIX 1: Validate that request body exists
    if not data:
        return jsonify({"error": "Request body is required"}), 400

    # FIX 2: Validate all required fields are present
    required_fields = ['name', 'sku', 'price', 'warehouse_id']
    missing = [field for field in required_fields if field not in data]
    if missing:
        return jsonify({"error": f"Missing required fields: {', '.join(missing)}"}), 400

    # FIX 3: Validate price is a positive decimal number
    try:
        price = Decimal(str(data['price']))
        if price < 0:
            return jsonify({"error": "Price must be a positive value"}), 400
    except InvalidOperation:
        return jsonify({"error": "Price must be a valid number"}), 400

    # FIX 4: Validate initial_quantity if provided, default to 0 if not (optional field)
    initial_quantity = data.get('initial_quantity', 0)
    if not isinstance(initial_quantity, int) or initial_quantity < 0:
        return jsonify({"error": "initial_quantity must be a non-negative integer"}), 400

    # FIX 5: Check SKU uniqueness BEFORE inserting
    existing = Product.query.filter_by(sku=data['sku']).first()
    if existing:
        return jsonify({"error": f"SKU '{data['sku']}' already exists. SKUs must be unique."}), 409

    try:
        # FIX 6: Create product WITHOUT warehouse_id (products exist independently)
        # The warehouse relationship is managed through the Inventory table
        product = Product(
            name=data['name'],
            sku=data['sku'],
            price=price,
            description=data.get('description')  # Optional field — use .get() safely
        )
        db.session.add(product)
        db.session.flush()  # Gets product.id without committing yet — keeps transaction open

        # FIX 7: Create inventory record in THE SAME transaction
        # If this fails, the product insert is also rolled back — no orphan records
        inventory = Inventory(
            product_id=product.id,
            warehouse_id=data['warehouse_id'],
            quantity=initial_quantity
        )
        db.session.add(inventory)

        # FIX 8: Single commit — both product + inventory succeed or both fail together
        db.session.commit()

        # FIX 9: Return 201 Created (not 200 OK) for resource creation
        return jsonify({
            "message": "Product created successfully",
            "product_id": product.id,
            "sku": product.sku,
            "inventory_id": inventory.id
        }), 201

    except Exception as e:
        # FIX 10: Roll back the entire transaction on any failure
        db.session.rollback()
        # Log the real error server-side, return generic message to client (security)
        app.logger.error(f"Error creating product: {str(e)}")
        return jsonify({"error": "An internal error occurred. Please try again."}), 500
