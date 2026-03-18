#!/bin/bash
# =====================================================
# Initialize Snowflake OAuth Token for NiFi
# This runs BEFORE NiFi starts
# =====================================================

set -e

echo "=================================================="
echo "Snowflake OAuth Token Initialization"
echo "=================================================="

# Read Snowflake session token
if [ -f "/snowflake/session/token" ]; then
    SNOWFLAKE_TOKEN=$(cat /snowflake/session/token | tr -d '\n\r')
    export SNOWFLAKE_TOKEN
    echo "✓ Snowflake OAuth token loaded (${#SNOWFLAKE_TOKEN} chars)"
    
    # Build JDBC URL - SNOWFLAKE_HOST is auto-set by Snowflake Container Services
    SNOWFLAKE_JDBC_URL="jdbc:snowflake://${SNOWFLAKE_HOST}/"
    SNOWFLAKE_JDBC_URL="${SNOWFLAKE_JDBC_URL}?account=${SNOWFLAKE_ACCOUNT}"
    SNOWFLAKE_JDBC_URL="${SNOWFLAKE_JDBC_URL}&authenticator=oauth"
    SNOWFLAKE_JDBC_URL="${SNOWFLAKE_JDBC_URL}&token=${SNOWFLAKE_TOKEN}"
    SNOWFLAKE_JDBC_URL="${SNOWFLAKE_JDBC_URL}&db=${SNOWFLAKE_DATABASE}"
    SNOWFLAKE_JDBC_URL="${SNOWFLAKE_JDBC_URL}&schema=${SNOWFLAKE_SCHEMA}"
    SNOWFLAKE_JDBC_URL="${SNOWFLAKE_JDBC_URL}&warehouse=${SNOWFLAKE_WAREHOUSE}"
    if [ -n "$SNOWFLAKE_ROLE" ]; then
        SNOWFLAKE_JDBC_URL="${SNOWFLAKE_JDBC_URL}&role=${SNOWFLAKE_ROLE}"
    fi
    
    export SNOWFLAKE_JDBC_URL
    
    # Write to files for NiFi to access
    mkdir -p /tmp/snowflake
    echo "${SNOWFLAKE_TOKEN}" > /tmp/snowflake/token.txt
    echo "${SNOWFLAKE_JDBC_URL}" > /tmp/snowflake/jdbc_url.txt
    chmod 644 /tmp/snowflake/*.txt
    
    # Also write to nifi config directory
    mkdir -p /opt/nifi/nifi-current/conf/snowflake
    echo "${SNOWFLAKE_JDBC_URL}" > /opt/nifi/nifi-current/conf/snowflake/jdbc_url.txt
    chown -R nifi:nifi /opt/nifi/nifi-current/conf/snowflake
    
    echo "✓ JDBC URL written to:"
    echo "  - /tmp/snowflake/jdbc_url.txt"
    echo "  - /opt/nifi/nifi-current/conf/snowflake/jdbc_url.txt"
else
    echo "⚠ No Snowflake token found (normal for local testing)"
fi

echo "✓ Initialization complete"
echo "=================================================="

