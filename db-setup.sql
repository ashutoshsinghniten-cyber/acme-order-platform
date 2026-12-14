-- =====================================================================
-- ACME Order Platform — full DB setup for MySQL Workbench
-- Creates all 3 schemas, tables, and seed data in one run.
-- Open in MySQL Workbench and execute the whole script (lightning bolt).
--
-- Table definitions MATCH each service's Flyway V1 migration exactly, so
-- the apps start cleanly (Flyway is set to baseline-on-migrate=true and
-- will treat V1 as already applied).
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1. CUSTOMER SERVICE  (schema: customer_db)
-- ---------------------------------------------------------------------
CREATE DATABASE IF NOT EXISTS customer_db
    CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci;
USE customer_db;

CREATE TABLE IF NOT EXISTS customers (
    id          BIGINT       NOT NULL AUTO_INCREMENT,
    full_name   VARCHAR(150) NOT NULL,
    email       VARCHAR(180) NOT NULL,
    phone       VARCHAR(40),
    address     VARCHAR(255),
    status      VARCHAR(30)  NOT NULL DEFAULT 'ACTIVE',
    created_at  TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at  TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
    PRIMARY KEY (id),
    UNIQUE KEY uk_customers_email (email),
    KEY idx_customers_status (status)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

INSERT INTO customers (id, full_name, email, phone, address, status) VALUES
    (1, 'Jane Doe',        'jane.doe@acme.io',       '555-0100', '1 Market St, San Francisco',   'ACTIVE'),
    (2, 'Rajesh Kumar',    'rajesh.kumar@acme.io',   '555-0101', '42 MG Road, Bengaluru',        'ACTIVE'),
    (3, 'Maria Garcia',    'maria.garcia@acme.io',   '555-0102', '18 Gran Via, Madrid',          'ACTIVE'),
    (4, 'Chen Wei',        'chen.wei@acme.io',       '555-0103', '77 Nanjing Rd, Shanghai',      'ACTIVE'),
    (5, 'Aisha Khan',      'aisha.khan@acme.io',     '555-0104', '9 Sheikh Zayed Rd, Dubai',     'ACTIVE'),
    (6, 'Tom Becker',      'tom.becker@acme.io',     '555-0105', '21 Kurfurstendamm, Berlin',    'ACTIVE'),
    (7, 'Olivia Smith',    'olivia.smith@acme.io',   '555-0106', '5 Oxford St, London',          'SUSPENDED'),
    (8, 'Liam Murphy',     'liam.murphy@acme.io',    '555-0107', '14 Grafton St, Dublin',        'ACTIVE')
AS new ON DUPLICATE KEY UPDATE
    full_name = new.full_name, phone = new.phone, address = new.address, status = new.status;

-- ---------------------------------------------------------------------
-- 2. ORDER SERVICE  (schema: order_db)
--    customer_name / customer_email are snapshots taken at order time.
-- ---------------------------------------------------------------------
CREATE DATABASE IF NOT EXISTS order_db
    CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci;
USE order_db;

CREATE TABLE IF NOT EXISTS orders (
    id              BIGINT         NOT NULL AUTO_INCREMENT,
    customer_id     BIGINT         NOT NULL,
    customer_name   VARCHAR(150),
    customer_email  VARCHAR(180),
    total_amount    DECIMAL(12, 2) NOT NULL,
    status          VARCHAR(30)    NOT NULL DEFAULT 'CREATED',
    created_at      TIMESTAMP      NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at      TIMESTAMP      NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
    PRIMARY KEY (id),
    KEY idx_orders_customer_id (customer_id),
    KEY idx_orders_status (status)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

INSERT INTO orders (id, customer_id, customer_name, customer_email, total_amount, status) VALUES
    (1, 1, 'Jane Doe',     'jane.doe@acme.io',     249.99,  'CONFIRMED'),
    (2, 1, 'Jane Doe',     'jane.doe@acme.io',     19.50,   'SHIPPED'),
    (3, 2, 'Rajesh Kumar', 'rajesh.kumar@acme.io', 1299.00, 'CONFIRMED'),
    (4, 3, 'Maria Garcia', 'maria.garcia@acme.io', 89.95,   'CREATED'),
    (5, 4, 'Chen Wei',     'chen.wei@acme.io',     450.00,  'CANCELLED'),
    (6, 5, 'Aisha Khan',   'aisha.khan@acme.io',   75.25,   'SHIPPED')
AS new ON DUPLICATE KEY UPDATE
    customer_name = new.customer_name, customer_email = new.customer_email,
    total_amount = new.total_amount, status = new.status;

-- ---------------------------------------------------------------------
-- 3. NOTIFICATION SERVICE  (schema: notification_db)
-- ---------------------------------------------------------------------
CREATE DATABASE IF NOT EXISTS notification_db
    CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci;
USE notification_db;

CREATE TABLE IF NOT EXISTS notifications (
    id              BIGINT       NOT NULL AUTO_INCREMENT,
    customer_id     BIGINT       NOT NULL,
    recipient_email VARCHAR(180) NOT NULL,
    channel         VARCHAR(20)  NOT NULL DEFAULT 'EMAIL',
    subject         VARCHAR(200),
    body            TEXT,
    status          VARCHAR(30)  NOT NULL DEFAULT 'SENT',
    created_at      TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY (id),
    KEY idx_notifications_customer_id (customer_id),
    KEY idx_notifications_status (status)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

INSERT INTO notifications (id, customer_id, recipient_email, channel, subject, body, status) VALUES
    (1, 1, 'jane.doe@acme.io',     'EMAIL', 'Order #1 confirmed', 'Hi Jane Doe, your order has been received.',     'SENT'),
    (2, 1, 'jane.doe@acme.io',     'EMAIL', 'Order #2 confirmed', 'Hi Jane Doe, your order has been received.',     'SENT'),
    (3, 2, 'rajesh.kumar@acme.io', 'EMAIL', 'Order #3 confirmed', 'Hi Rajesh Kumar, your order has been received.', 'SENT'),
    (4, 3, 'maria.garcia@acme.io', 'EMAIL', 'Order #4 confirmed', 'Hi Maria Garcia, your order has been received.', 'SENT'),
    (5, 5, 'aisha.khan@acme.io',   'EMAIL', 'Order #6 confirmed', 'Hi Aisha Khan, your order has been received.',   'SENT')
AS new ON DUPLICATE KEY UPDATE
    recipient_email = new.recipient_email, subject = new.subject, body = new.body, status = new.status;

-- =====================================================================
-- Verify
-- =====================================================================
SELECT 'customers'     AS table_name, COUNT(*) AS rows FROM customer_db.customers
UNION ALL
SELECT 'orders',        COUNT(*) FROM order_db.orders
UNION ALL
SELECT 'notifications', COUNT(*) FROM notification_db.notifications;
