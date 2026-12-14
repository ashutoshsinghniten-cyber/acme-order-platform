# Demo Runbook — Reproducing the Cross-Service Break

This walks through the full demo: **green state → apply the breaking change → see 2–3 APIs fail**.

Follow it top to bottom. Steps 1–5 get everything working. Step 6 breaks it. Step 7 shows the errors.

---

## Prerequisites

- JDK 21+ and Maven 3.9+ installed (`java -version`, `mvn -version`), **or** Docker.
- MySQL 8 running on `localhost:3306` with user `root` / password `root`.
  (Change credentials via env vars `DB_USER` / `DB_PASSWORD` if different.)

---

## 1. Start MySQL

Local MySQL already running is fine. Or with Docker:

```bash
docker run --name acme-mysql -e MYSQL_ROOT_PASSWORD=root -p 3306:3306 -d mysql:8.0
```

The services create their own schemas (`customer_db`, `order_db`, `notification_db`) and tables
automatically on first start via Flyway — you do **not** create them by hand.

---

## 2. Start the three services

Three separate terminals:

```bash
# terminal 1 — MAIN
cd ~/microservices-demo/customer-service && mvn spring-boot:run

# terminal 2 — downstream
cd ~/microservices-demo/order-service && mvn spring-boot:run

# terminal 3 — downstream
cd ~/microservices-demo/notification-service && mvn spring-boot:run
```

Wait until each logs `Started ...Application`. Ports: 8081, 8082, 8083.

Health check:

```bash
curl -s localhost:8081/actuator/health
curl -s localhost:8082/actuator/health
curl -s localhost:8083/actuator/health
```

---

## 3. Add data

Create a customer through the API (recommended — it writes the row for you):

```bash
curl -s -XPOST localhost:8081/api/v1/customers \
  -H 'Content-Type: application/json' \
  -d '{"fullName":"Jane Doe","email":"jane@acme.io","phone":"555-0100","address":"1 Market St"}'
```

> Or insert rows manually in MySQL:
> ```sql
> INSERT INTO customer_db.customers (full_name, email, phone, address, status)
> VALUES ('Jane Doe', 'jane@acme.io', '555-0100', '1 Market St', 'ACTIVE');
> ```

---

## 4. Verify the GREEN state (everything works)

```bash
# order-service calls customer-service AND notification-service
curl -s -XPOST localhost:8082/api/v1/orders \
  -H 'Content-Type: application/json' \
  -d '{"customerId":1,"totalAmount":249.99}'
# => 201, JSON with customerName "Jane Doe", customerEmail "jane@acme.io"

# invoice (order-service re-fetches customer billing from customer-service)
curl -s localhost:8082/api/v1/orders/1/invoice
# => billedToName + billedToEmail populated

# notification history (notification-service calls customer-service)
curl -s localhost:8083/api/v1/notifications/customer/1
# => currentEmail populated, 1 notification listed
```

All three return populated data. **This is the "before" state you show the client.**

---

## 5. (Optional) Record the green state

Save these responses — you'll contrast them against the broken ones in step 7.

---

## 6. Apply the breaking change — customer-service ONLY

This is the change "another team" ships. Make ALL of these edits in
`customer-service` and **do not touch** order-service or notification-service.

### 6a. `customer-service/.../domain/Customer.java`
- Rename field `email` → `emailAddress` (and its getter/setter + `@Column(name = "email_address")`).
- Replace field `fullName` with `firstName` + `lastName`.

### 6b. `customer-service/.../dto/CustomerResponse.java` and `ContactResponse.java`
- `email` → `emailAddress`
- `fullName` → `firstName` + `lastName`

### 6c. `customer-service/.../mapper/CustomerMapper.java`
- Map the new field names.

### 6d. `customer-service/.../controller/CustomerController.java`
- Change `@RequestMapping("/api/v1/customers")` → `@RequestMapping("/api/v2/customers")`.

### 6e. `customer-service/.../db/migration/V2__rename_customer_fields.sql` (new file)
```sql
ALTER TABLE customers CHANGE COLUMN email email_address VARCHAR(180) NOT NULL;
ALTER TABLE customers ADD COLUMN first_name VARCHAR(80);
ALTER TABLE customers ADD COLUMN last_name  VARCHAR(80);
UPDATE customers SET first_name = SUBSTRING_INDEX(full_name, ' ', 1),
                     last_name  = SUBSTRING_INDEX(full_name, ' ', -1);
ALTER TABLE customers DROP COLUMN full_name;
```

Restart **customer-service only** (the other two keep running, unchanged):

```bash
cd ~/microservices-demo/customer-service && mvn spring-boot:run
```

> One shortcut: hand this whole step 6 to Claude Code as a single instruction and let it
> make the edits. The point of the demo is that NOBODY updates the downstream repos.

---

## 7. Reproduce the ERRORS (the "after" state)

Now the old endpoints the downstream services still call are gone/changed.

### Error 1 + 2 — order-service (order + invoice)

```bash
curl -i -XPOST localhost:8082/api/v1/orders \
  -H 'Content-Type: application/json' \
  -d '{"customerId":1,"totalAmount":99.00}'
```
**Result:** `502 Bad Gateway` — order-service's `CustomerClient` hit `/api/v1/customers/1`
which is now `404` (path moved to `/api/v2`). Log in order-service:
```
customer-service reported customer id=1 not found
Downstream dependency failure: Customer not found: 1
```

```bash
curl -i localhost:8082/api/v1/orders/1/invoice
```
**Result:** same `502` — the invoice flow makes the same broken call.

With the contract checks, the message names the real cause, e.g.
`customer-service API changed: GET /api/v1/customers/{id} no longer exists`.

> **Fields renamed but path kept** (`/api/v1`): before the contract checks this was silent data
> corruption (orders saved with `customerName=null`, `customerEmail=null`). Now the call fails:
> `502 customer-service contract changed: response is missing [fullName, email]`, and nothing is saved.

### Error 3 — order-service health and startup log (contract check)

Every service publishes its live API at `GET /contract`; the services that call it compare that
with what they use. After the customer-service change:
```
curl -i localhost:8082/actuator/health     # => 503, status DOWN
  "customerServiceContract": { "status": "DOWN", "details": { "problems": [
    "GET /api/v1/customers/{id}: response field 'email' is missing (renamed or removed)" ] } }
```
The same appears in the order-service and notification-service logs as `CONTRACT BROKEN with customer-service`
(on their next start), and in `.\check-services.ps1`. Started with `.\run-all.ps1`, all three services stop.

### Error 4 — notification-service (its own customer call)

```bash
curl -i localhost:8083/api/v1/notifications/customer/1
```
**Result:** `502 Bad Gateway` — notification-service's `CustomerClient` called
`/api/v1/customers/1/contact`, now `404`. Log:
```
customer-service reported customer id=1 not found
Downstream dependency failure: Customer not found: 1
```

---

## Summary — one field, the blast radius

| # | Broken endpoint | Service | Symptom |
|---|---|---|---|
| 1 | `POST /api/v1/orders` | order-service | 502 — "API changed" (path) / "contract changed: response is missing [...]" (fields) |
| 2 | `GET /api/v1/orders/{id}/invoice` | order-service | 502, same messages |
| 3 | `GET /actuator/health` | order-service | 503 DOWN — `customerServiceContract` lists each difference |
| 4 | `GET /api/v1/notifications/customer/{id}` | notification-service | 502, same messages; its health is DOWN too |

**This is the state your product analyzes** — it scans the customer-service change, finds every
downstream reference to the old field/path, and raises one PR per downstream repo to fix them.

---

## Reset back to green

```sql
-- in customer-service, revert V2 (or drop schema and let Flyway rebuild)
DROP DATABASE customer_db;
```
Revert the step-6 code edits (or `git checkout` them), restart customer-service, re-run step 3.
