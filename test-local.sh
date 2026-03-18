#!/bin/bash

# =====================================================
# Test NiFi CDC Setup Locally with Docker Compose
# =====================================================

set -e  # Exit on any error

echo "=================================================="
echo "Testing NiFi CDC Setup Locally"
echo "=================================================="

# Check if .env exists
if [ ! -f .env ]; then
    echo "Creating .env from .env.example..."
    cp .env.example .env
    echo "⚠ Please update .env with your Snowflake credentials before connecting to Snowflake"
    echo "  For local PostgreSQL testing, the defaults will work."
    echo ""
fi

# Check if docker-compose is available
if ! command -v docker-compose &> /dev/null && ! docker compose version &> /dev/null; then
    echo "Error: docker-compose is not installed"
    exit 1
fi

# Use docker compose (newer) or docker-compose (older)
if docker compose version &> /dev/null 2>&1; then
    DOCKER_COMPOSE="docker compose"
else
    DOCKER_COMPOSE="docker-compose"
fi

echo ""
echo "Step 1: Starting PostgreSQL and NiFi containers..."
$DOCKER_COMPOSE up -d postgres

echo "Waiting for PostgreSQL to be ready..."
sleep 10

# Wait for postgres to be healthy
until docker exec postgres-cdc pg_isready -U postgres > /dev/null 2>&1; do
    echo "Waiting for PostgreSQL..."
    sleep 2
done

echo "✓ PostgreSQL is ready"

echo ""
echo "Step 2: Setting up PostgreSQL for CDC..."
docker exec -i postgres-cdc psql -U postgres -d testdb <<EOF
-- Create CDC user
CREATE USER IF NOT EXISTS cdc_user WITH PASSWORD 'cdc_password';
ALTER USER cdc_user REPLICATION;

-- Grant permissions
GRANT CONNECT ON DATABASE testdb TO cdc_user;
GRANT USAGE ON SCHEMA public TO cdc_user;
GRANT SELECT ON ALL TABLES IN SCHEMA public TO cdc_user;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT SELECT ON TABLES TO cdc_user;

-- Create publication
CREATE PUBLICATION IF NOT EXISTS nifi_publication FOR ALL TABLES;

-- Create test tables
CREATE TABLE IF NOT EXISTS customers (
    customer_id SERIAL PRIMARY KEY,
    first_name VARCHAR(50),
    last_name VARCHAR(50),
    email VARCHAR(100) UNIQUE,
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    updated_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);

-- Insert test data
INSERT INTO customers (first_name, last_name, email)
VALUES 
    ('John', 'Doe', 'john@example.com'),
    ('Jane', 'Smith', 'jane@example.com')
ON CONFLICT (email) DO NOTHING;

-- Show configuration
SELECT name, setting FROM pg_settings 
WHERE name IN ('wal_level', 'max_replication_slots', 'max_wal_senders');

EOF

echo "✓ PostgreSQL CDC setup complete"

echo ""
echo "Step 3: Starting NiFi..."
$DOCKER_COMPOSE up -d nifi

echo "Waiting for NiFi to start (this may take 2-3 minutes)..."
echo "NiFi is starting up..."

# Wait for NiFi to be ready
NIFI_READY=false
for i in {1..60}; do
    if docker exec nifi-cdc curl -sf http://localhost:8080/nifi > /dev/null 2>&1; then
        NIFI_READY=true
        break
    fi
    echo -n "."
    sleep 5
done

echo ""

if [ "$NIFI_READY" = true ]; then
    echo "✓ NiFi is ready"
else
    echo "⚠ NiFi is taking longer than expected to start"
    echo "  Check logs with: $DOCKER_COMPOSE logs -f nifi"
fi

echo ""
echo "=================================================="
echo "✓ Local Test Environment Ready!"
echo "=================================================="
echo ""
echo "Services Status:"
$DOCKER_COMPOSE ps
echo ""
echo "Access NiFi UI:"
echo "  URL: http://localhost:8080/nifi"
echo "  Username: admin"
echo "  Password: adminpassword123"
echo ""
echo "PostgreSQL Connection:"
echo "  Host: localhost"
echo "  Port: 5432"
echo "  Database: testdb"
echo "  User: postgres"
echo "  Password: postgres"
echo ""
echo "Test CDC by making changes to data:"
echo "  docker exec -it postgres-cdc psql -U postgres -d testdb"
echo "  INSERT INTO customers (first_name, last_name, email) VALUES ('Test', 'User', 'test@example.com');"
echo "  UPDATE customers SET first_name = 'Updated' WHERE email = 'test@example.com';"
echo "  DELETE FROM customers WHERE email = 'test@example.com';"
echo ""
echo "View Logs:"
echo "  NiFi: $DOCKER_COMPOSE logs -f nifi"
echo "  PostgreSQL: $DOCKER_COMPOSE logs -f postgres"
echo ""
echo "Stop Services:"
echo "  $DOCKER_COMPOSE down"
echo ""
echo "Stop and Remove Volumes:"
echo "  $DOCKER_COMPOSE down -v"



