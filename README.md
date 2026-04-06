# StockFlow Case Study — Chinmay Deshpande

Backend Engineering Intern Case Study submission for the StockFlow B2B Inventory Management Platform.

---

## Repository Structure

```
stockflow-case-study/
├── README.md
├── part1_debug/
│   ├── buggy_code.py
│   └── fixed_code.py
├── part2_schema/
│   └── schema.sql
└── part3_api/
    └── app.js
```

---

## Part 1: Code Review & Debugging

### Issues Found

| # | Issue                        | Impact                        |
| - | ---------------------------- | ----------------------------- |
| 1 | No input validation          | Raw crashes on missing fields |
| 2 | No SKU uniqueness check      | Duplicate SKUs inserted       |
| 3 | Two commits (no transaction) | Inconsistent data             |
| 4 | No error handling            | Server crashes                |
| 5 | Price not validated          | Invalid values stored         |
| 6 | warehouse_id on Product      | Breaks multi-warehouse logic  |
| 7 | Wrong HTTP status            | Violates REST conventions     |
| 8 | No optional field handling   | Crashes on missing data       |

### Key Fix

Used a **single transaction** so product + inventory either both succeed or fail together.

---

## Part 2: Database Schema

### Tables

* companies
* warehouses
* product_types
* products
* product_bundles
* suppliers
* product_suppliers
* inventory
* inventory_history

---

### Key Design Decisions

* Inventory is a **junction table** (product ↔ warehouse)
* SKU is **globally unique**
* Used **DECIMAL for price (not FLOAT)**
* Added **indexes for performance**
* Used **soft deletes (is_active)**

---

### Questions for Product Team

* What defines “recent sales”? (7 vs 30 days)
* How is threshold defined?
* Can products have multiple suppliers?
* Are bundles nested?
* Is product catalog shared or per company?

---

## Part 3: API Implementation

### Endpoint

```
GET /api/companies/{company_id}/alerts/low-stock
```

---

### Approach

1. Validate company exists
2. Fetch inventory across warehouses
3. Filter low stock + recent sales
4. Batch-fetch suppliers (avoid N+1 queries)
5. Calculate days_until_stockout
6. Return sorted alerts

---

### Key Design Choices

* Used **single SQL query** for performance
* Avoided **N+1 queries** using batch supplier fetch
* Used **COALESCE** for threshold fallback
* Kept logic **modular and scalable**

---

### Assumptions

* Recent sales = last 30 days
* Threshold priority: product → type → default
* One alert per warehouse
* Preferred supplier returned

---

### Edge Cases

* Company not found → 404
* No warehouses → empty response
* No supplier → null
* Zero sales → avoid division by zero
* DB failure → 500

---

## Tech Stack

* **Language:** JavaScript (Node.js)
* **Framework:** Express.js
* **Database:** PostgreSQL
* **Query Style:** Raw SQL (for performance & clarity)

> Note: Implementation is framework-agnostic. Node.js was chosen based on familiarity with backend development.

---

## Running Locally

```bash
# Install dependencies
npm install express pg

# Run server
node part3_api/app.js

# Test endpoint
curl http://localhost:3000/api/companies/1/alerts/low-stock
```

---

## Final Notes

This solution focuses on:

* Data consistency (transactions)
* Scalability (indexes, joins)
* Clean API design
* Real-world business constraints

The goal was not just correctness, but building a system that can scale and handle incomplete requirements effectively.
