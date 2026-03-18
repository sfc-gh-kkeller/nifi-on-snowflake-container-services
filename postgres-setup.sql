-- =====================================================
-- PostgreSQL Setup for NiFi Data Replication
-- =====================================================

-- Create a user for NiFi to query data
CREATE USER cdc_user WITH PASSWORD 'CHANGE_ME_CDC_PASSWORD';

-- Grant permissions on your database
\c your_database

GRANT CONNECT ON DATABASE your_database TO cdc_user;
GRANT USAGE ON SCHEMA public TO cdc_user;
GRANT SELECT ON ALL TABLES IN SCHEMA public TO cdc_user;
ALTER DEFAULT PRIVILEGES IN SCHEMA public
  GRANT SELECT ON TABLES TO cdc_user;

-- =====================================================
-- Example Tables for Testing
-- =====================================================

CREATE TABLE IF NOT EXISTS customers (
    customer_id SERIAL PRIMARY KEY,
    first_name VARCHAR(50),
    last_name VARCHAR(50),
    email VARCHAR(100) UNIQUE,
    phone VARCHAR(20),
    address TEXT,
    city VARCHAR(50),
    state VARCHAR(2),
    zip_code VARCHAR(10),
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    updated_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);

CREATE TABLE IF NOT EXISTS orders (
    order_id SERIAL PRIMARY KEY,
    customer_id INTEGER REFERENCES customers(customer_id),
    order_date TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    total_amount DECIMAL(10, 2),
    status VARCHAR(20),
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    updated_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);

INSERT INTO customers (first_name, last_name, email, phone, city, state, zip_code)
VALUES
    ('John', 'Doe', 'john.doe@example.com', '555-0101', 'New York', 'NY', '10001'),
    ('Jane', 'Smith', 'jane.smith@example.com', '555-0102', 'Los Angeles', 'CA', '90001'),
    ('Bob', 'Johnson', 'bob.johnson@example.com', '555-0103', 'Chicago', 'IL', '60601');

INSERT INTO orders (customer_id, total_amount, status)
VALUES
    (1, 99.99, 'completed'),
    (2, 149.99, 'pending'),
    (1, 299.99, 'completed');

CREATE OR REPLACE FUNCTION update_updated_at_column()
RETURNS TRIGGER AS $$
BEGIN
    NEW.updated_at = CURRENT_TIMESTAMP;
    RETURN NEW;
END;
$$ language 'plpgsql';

CREATE TRIGGER update_customers_updated_at BEFORE UPDATE ON customers
    FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

CREATE TRIGGER update_orders_updated_at BEFORE UPDATE ON orders
    FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

GRANT SELECT ON customers TO cdc_user;
GRANT SELECT ON orders TO cdc_user;
