#!/bin/bash

# =====================================================
# Monitor NiFi CDC Service in Snowflake
# =====================================================

# Load environment variables
if [ -f .env ]; then
    export $(cat .env | grep -v '^#' | xargs)
else
    echo "Error: .env file not found."
    exit 1
fi

echo "=================================================="
echo "NiFi CDC Service Monitoring"
echo "=================================================="

# Generate monitoring SQL
cat > monitor.sql <<EOF
-- Use the correct database and schema
USE DATABASE NIFI_DATABASE;
USE SCHEMA NIFI_SCHEMA;

-- Show all services
SHOW SERVICES;

-- Get service status
CALL SYSTEM\$GET_SERVICE_STATUS('NIFI_CDC_SERVICE');

-- Get service endpoints
SHOW ENDPOINTS IN SERVICE NIFI_CDC_SERVICE;

-- Get recent service logs (last 100 lines)
CALL SYSTEM\$GET_SERVICE_LOGS('NIFI_CDC_SERVICE', '0', 'nifi-cdc', 100);

-- Check compute pool status
SHOW COMPUTE POOLS;
CALL SYSTEM\$GET_COMPUTE_POOL_STATUS('${SNOWFLAKE_COMPUTE_POOL}');

-- Monitor CDC data ingestion
USE DATABASE ${SNOWFLAKE_DATABASE};
USE SCHEMA ${SNOWFLAKE_SCHEMA};

-- Check recent CDC records (if using example table)
-- SELECT 
--   DATE_TRUNC('MINUTE', ingestion_timestamp) as minute,
--   operation,
--   COUNT(*) as record_count
-- FROM EXAMPLE_CDC_TABLE
-- WHERE ingestion_timestamp >= DATEADD(HOUR, -1, CURRENT_TIMESTAMP())
-- GROUP BY 1, 2
-- ORDER BY 1 DESC;

-- Check stage contents
LIST @CDC_STAGE;
EOF

echo ""
echo "Monitoring SQL generated: monitor.sql"
echo ""

if command -v snowsql &> /dev/null; then
    read -p "Execute monitoring queries with SnowSQL? (y/n): " response
    
    if [ "$response" = "y" ] || [ "$response" = "Y" ]; then
        echo ""
        echo "Executing monitoring queries..."
        snowsql -a ${SNOWFLAKE_ACCOUNT} -u ${SNOWFLAKE_USER} -f monitor.sql
    else
        echo "Please run monitor.sql manually in Snowflake."
    fi
else
    echo "SnowSQL not found. Please run monitor.sql manually in Snowflake."
fi

echo ""
echo "=================================================="
echo "Quick Commands Reference"
echo "=================================================="
echo ""
echo "Get service status:"
echo "  CALL SYSTEM\$GET_SERVICE_STATUS('NIFI_CDC_SERVICE');"
echo ""
echo "View logs:"
echo "  CALL SYSTEM\$GET_SERVICE_LOGS('NIFI_CDC_SERVICE', '0', 'nifi-cdc', 100);"
echo ""
echo "Show endpoints:"
echo "  SHOW ENDPOINTS IN SERVICE NIFI_CDC_SERVICE;"
echo ""
echo "Suspend service:"
echo "  ALTER SERVICE NIFI_CDC_SERVICE SUSPEND;"
echo ""
echo "Resume service:"
echo "  ALTER SERVICE NIFI_CDC_SERVICE RESUME;"
echo ""
echo "Drop service:"
echo "  DROP SERVICE NIFI_CDC_SERVICE;"



