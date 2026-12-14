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

Requires JDK 21+, Maven 3.9+, and a MySQL 8 instance on `localhost:3306` (root/root).
Each service creates its own schema on first start (Flyway manages tables).

```bash
# terminal 1
cd customer-service && mvn spring-boot:run
# terminal 2
cd order-service && mvn spring-boot:run
# terminal 3
cd notification-service && mvn spring-boot:run
```

## Contract checks: a change in one service is an error in the others

Every service publishes its live API at `GET /contract` (each endpoint with its request and
response fields), generated from its controllers, so it always matches the code.
The services that call it declare what they use (`contract/ContractConfig.java`) and compare:

| Service | Checks | Health key |
|---|---|---|
| order-service | customer-service `GET /api/v1/customers/{id}` reads `id, fullName, email`; notification-service `POST /api/v1/notifications/send` sends `customerId, email, subject, body` | `customerServiceContract`, `notificationServiceContract` |
| notification-service | customer-service `GET /api/v1/customers/{id}/contact` reads `id, email` | `customerServiceContract` |

If a field they use is renamed or removed, an endpoint moves, or a request now needs a field
they don't send:
- their `/actuator/health` turns **DOWN** and lists each difference, and the startup log shows `CONTRACT BROKEN`;
- the affected API call returns **502** with the reason instead of saving `null`;
- `run-all.ps1` stops all three services; `check-services.ps1` reports it.

When you change a client on purpose, update its `ContractConfig` in the same commit.

## Run all three together, or none (Windows)

Keep the three service folders next to this one (e.g. `C:\React-Project\customer-service`).

```powershell
.\run-all.ps1              # build, start customer -> notification -> order, then watch
.\run-all.ps1 -SkipBuild   # reuse the jars already in each target\ folder
```

- Before starting anything it checks that MySQL is reachable and ports 8081-8083 are free.
- Each service must report `UP` on `/actuator/health` before the next one starts.
- If any service fails to start, or later stops or stays unhealthy for 3 checks (15 s),
  **all three are stopped** and the last lines of the failing service's log are shown.
- Ctrl+C stops all three. Output of each service: `logs\<service>.log`.

If PowerShell refuses to run scripts, use
`powershell -ExecutionPolicy Bypass -File .\run-all.ps1`.

## Check that everything is running correctly

```powershell
.\check-services.ps1
```

Works however the services were started (IntelliJ, `run-all.ps1`, Maven, Docker). It checks
MySQL, each service's health (including its database), and the calls between services
(notification -> customer, order -> customer). Exit code `0` = all passed.

Single service by hand: open `http://localhost:8081/actuator/health` (8082, 8083 for the others);
`"status":"UP"` means the service and its database connection are fine.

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
