#!/bin/bash

# =====================================================
# Deploy NiFi CDC Service to Snowflake Container Services
# =====================================================

set -e  # Exit on any error

# Load environment variables
if [ -f .env ]; then
    export $(cat .env | grep -v '^#' | xargs)
else
    echo "Error: .env file not found. Copy .env.example to .env and configure it."
    exit 1
fi

echo "=================================================="
echo "Deploying NiFi CDC Service to Snowflake"
echo "=================================================="

# Generate service creation SQL
cat > deploy-service.sql <<EOF
-- Use the correct database and schema
USE DATABASE NIFI_DATABASE;
USE SCHEMA NIFI_SCHEMA;

-- Create or replace the service
CREATE SERVICE IF NOT EXISTS NIFI_CDC_SERVICE
  IN COMPUTE POOL ${SNOWFLAKE_COMPUTE_POOL}
  FROM SPECIFICATION \$\$
$(cat snowflake-service-spec.yaml)
\$\$;

-- Grant permissions on service
GRANT USAGE ON SERVICE NIFI_CDC_SERVICE TO ROLE ${SNOWFLAKE_ROLE};
GRANT MONITOR ON SERVICE NIFI_CDC_SERVICE TO ROLE ${SNOWFLAKE_ROLE};

-- Show service status
SHOW SERVICES;
CALL SYSTEM\$GET_SERVICE_STATUS('NIFI_CDC_SERVICE');
EOF

echo ""
echo "Service deployment SQL generated: deploy-service.sql"
echo ""
echo "To deploy the service, run the following in Snowflake:"
echo "1. Open a Snowflake worksheet"
echo "2. Copy and paste the contents of deploy-service.sql"
echo "3. Execute the SQL"
echo ""
echo "Or use SnowSQL:"
echo "  snowsql -a ${SNOWFLAKE_ACCOUNT} -u ${SNOWFLAKE_USER} -f deploy-service.sql"
echo ""

read -p "Would you like to execute with SnowSQL now? (y/n): " response

if [ "$response" = "y" ] || [ "$response" = "Y" ]; then
    if command -v snowsql &> /dev/null; then
        echo "Executing with SnowSQL..."
        snowsql -a ${SNOWFLAKE_ACCOUNT} -u ${SNOWFLAKE_USER} -f deploy-service.sql
        echo "✓ Service deployment initiated"
    else
        echo "Error: SnowSQL is not installed. Please install it or run the SQL manually."
        exit 1
    fi
else
    echo "Please deploy manually using the deploy-service.sql file."
fi

echo ""
echo "=================================================="
echo "Deployment Script Complete"
echo "=================================================="
echo ""
echo "To check service status:"
echo "  CALL SYSTEM\$GET_SERVICE_STATUS('NIFI_CDC_SERVICE');"
echo ""
echo "To view service logs:"
echo "  CALL SYSTEM\$GET_SERVICE_LOGS('NIFI_CDC_SERVICE', '0', 'nifi-cdc', 100);"
echo ""
echo "To access NiFi UI:"
echo "  SHOW ENDPOINTS IN SERVICE NIFI_CDC_SERVICE;"
echo "  Then open the endpoint URL in your browser"



