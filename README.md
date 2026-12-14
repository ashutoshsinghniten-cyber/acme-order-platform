> **Monorepo-style demo bundle.** The three services live in their own repos:
> [customer-service](https://github.com/Saanvitechs/customer-service),
> [order-service](https://github.com/Saanvitechs/order-service),
> [notification-service](https://github.com/Saanvitechs/notification-service).
> This repo holds the orchestration (`docker-compose.yml`), the database setup
> (`db-setup.sql`) and the demo guide (`DEMO-RUNBOOK.md`).
>
> **First-time setup:** clone the services next to these files, then start them.
> ```bash
> ./clone-all.sh          # clones the 3 service repos here
> docker compose up --build
> ```

# ACME Order Platform

Microservices for the ACME order platform.

| Service | Port | Schema | Responsibility |
|---|---|---|---|
| customer-service | 8081 | `customer_db` | Customer master data (source of truth) |
| order-service | 8082 | `order_db` | Order processing & invoicing |
| notification-service | 8083 | `notification_db` | Customer notification dispatch |

## Service dependencies

```
order-service ──(REST v1)──▶ customer-service
order-service ──(REST v1)──▶ notification-service
notification-service ──(REST v1)──▶ customer-service
```

All inter-service calls use `RestTemplate` against the customer-service **API v1** contract.

## Run locally

Requires JDK 17+, Maven 3.9+, and a MySQL 8 instance on `localhost:3306` (root/root).
Each service creates its own schema on first start (Flyway manages tables).

```bash
# terminal 1
cd customer-service && mvn spring-boot:run
# terminal 2
cd order-service && mvn spring-boot:run
# terminal 3
cd notification-service && mvn spring-boot:run
```

## Run with Docker

```bash
docker compose up --build
```

## Smoke test

```bash
# create a customer
curl -s -XPOST localhost:8081/api/v1/customers \
  -H 'Content-Type: application/json' \
  -d '{"fullName":"Jane Doe","email":"jane@acme.io","phone":"555-0100","address":"1 Market St"}'

# create an order (calls customer-service + notification-service)
curl -s -XPOST localhost:8082/api/v1/orders \
  -H 'Content-Type: application/json' \
  -d '{"customerId":1,"totalAmount":249.99}'

# invoice (re-fetches customer billing)
curl -s localhost:8082/api/v1/orders/1/invoice

# notification history (enriched from customer-service)
curl -s localhost:8083/api/v1/notifications/customer/1
```
