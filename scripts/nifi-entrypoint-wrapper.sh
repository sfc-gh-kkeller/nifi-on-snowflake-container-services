#!/bin/bash
# =====================================================
# NiFi Entrypoint Wrapper for Snowflake OAuth Token
# =====================================================
# Sets up OAuth token and JDBC URL, then calls original startup
#
# IMPORTANT: The token at /snowflake/session/token is REFRESHED by Snowflake
# every few minutes and valid for up to 1 hour. Always read the LATEST version!
#
# Environment variables available in NiFi:
#   ${SNOWFLAKE_TOKEN}    - Service OAuth token (read fresh from file!)
#   ${SNOWFLAKE_JDBC_URL} - Complete JDBC URL with token
#   ${SNOWFLAKE_HOST}     - Snowflake host (auto-set by SCS)
#   ${SNOWFLAKE_ACCOUNT}  - Account identifier (auto-set by SCS)
#
# Files (ALWAYS contain latest token - Snowflake refreshes automatically):
#   /snowflake/session/token     - Raw service token (auto-refreshed by Snowflake)
#   /tmp/snowflake_jdbc_url.txt  - JDBC URL (updated by token-refresh background job)
#   /tmp/sf_user_token.txt       - User token from headers (after visiting /refresh)
#   /tmp/sf_combined_token.txt   - Combined token for caller's rights

echo "=================================================="
echo "NiFi CDC with Snowflake OAuth Token"
echo "=================================================="
echo ""
echo "ℹ️  Token at /snowflake/session/token is AUTO-REFRESHED by Snowflake!"
echo "   Each token is valid for up to 1 hour."
echo "   Always read the LATEST version from the file."
echo ""

# Show Snowflake env vars (auto-set by Snowflake Container Services)
echo "📝 Snowflake Environment Variables:"
echo "   SNOWFLAKE_HOST     = $SNOWFLAKE_HOST"
echo "   SNOWFLAKE_ACCOUNT  = $SNOWFLAKE_ACCOUNT"
echo "   SNOWFLAKE_DATABASE = $SNOWFLAKE_DATABASE"
echo "   SNOWFLAKE_SCHEMA   = $SNOWFLAKE_SCHEMA"
echo "   SNOWFLAKE_WAREHOUSE= $SNOWFLAKE_WAREHOUSE"
echo "   SNOWFLAKE_ROLE     = $SNOWFLAKE_ROLE"
echo ""

# Validate required env vars (SNOWFLAKE_HOST and SNOWFLAKE_ACCOUNT should be auto-set by SCS)
if [ -z "$SNOWFLAKE_HOST" ]; then
    echo "⚠ WARNING: SNOWFLAKE_HOST is not set!"
    echo "  This should be auto-provided by Snowflake Container Services."
fi
if [ -z "$SNOWFLAKE_ACCOUNT" ]; then
    echo "⚠ WARNING: SNOWFLAKE_ACCOUNT is not set!"
    echo "  This should be auto-provided by Snowflake Container Services."
fi

# URL-encode a token for JDBC URLs (per Snowflake docs)
url_encode() {
    python3 -c "import urllib.parse; print(urllib.parse.quote('$1', safe=''))"
}

# Read initial Snowflake session token
if [ -f "/snowflake/session/token" ]; then
    SNOWFLAKE_TOKEN=$(cat /snowflake/session/token | tr -d '\n\r')
    export SNOWFLAKE_TOKEN
    echo "✓ Initial OAuth token loaded (${#SNOWFLAKE_TOKEN} chars)"
    echo ""
    
    # Build initial JDBC URL with URL-encoded token
    # Note: account= and user= removed per Snowflake OAuth docs
    if [ -n "$SNOWFLAKE_HOST" ]; then
        ENCODED_TOKEN=$(url_encode "$SNOWFLAKE_TOKEN")
        SNOWFLAKE_JDBC_URL="jdbc:snowflake://${SNOWFLAKE_HOST}/?authenticator=oauth&token=${ENCODED_TOKEN}&db=${SNOWFLAKE_DATABASE}&schema=${SNOWFLAKE_SCHEMA}&warehouse=${SNOWFLAKE_WAREHOUSE}"
        if [ -n "$SNOWFLAKE_ROLE" ]; then
            SNOWFLAKE_JDBC_URL="${SNOWFLAKE_JDBC_URL}&role=${SNOWFLAKE_ROLE}"
        fi
        export SNOWFLAKE_JDBC_URL
        
        # Write initial files (raw token + URL-encoded JDBC URL)
        echo "${SNOWFLAKE_TOKEN}" > /tmp/snowflake_token.txt
        echo "${SNOWFLAKE_JDBC_URL}" > /tmp/snowflake_jdbc_url.txt
        chmod 644 /tmp/snowflake_token.txt /tmp/snowflake_jdbc_url.txt
        
        echo "✓ Initial JDBC URL configured (token URL-encoded)"
        echo "✓ Files: /tmp/snowflake_token.txt, /tmp/snowflake_jdbc_url.txt"
    else
        echo "⚠ Cannot build JDBC URL - SNOWFLAKE_HOST not set"
    fi
else
    echo "⚠ No Snowflake token found at /snowflake/session/token"
    echo "  (Normal for local testing)"
fi

echo "=================================================="
echo ""

# Start token refresh daemon in background (keeps token files updated)
if [ -f "/opt/nifi/scripts/token-refresh-daemon.sh" ]; then
    echo "🔄 Starting token refresh daemon..."
    chmod +x /opt/nifi/scripts/token-refresh-daemon.sh
    /opt/nifi/scripts/token-refresh-daemon.sh &
    echo "   Monitors /snowflake/session/token for changes"
    echo ""
fi

# Start token refresh server in background (for user token from ingress headers)
if [ -f "/opt/nifi/scripts/token-refresh-server.py" ]; then
    echo "🔄 Starting token debug server on port 8081..."
    cd /opt/nifi/scripts && pixi run python token-refresh-server.py &
    echo "   Visit /debug endpoint to see all tokens and env vars"
    echo ""
fi

# Start ttyd web terminal in background (for debugging)
if command -v ttyd >/dev/null 2>&1; then
    echo "🖥️  Starting web terminal (ttyd) on port 7681..."
    ttyd -p 7681 -W bash &
    echo "   Full shell access for debugging"
    echo ""
fi

# Start Snowflake connection tester in background
if [ -f "/opt/nifi/scripts/snowflake-test-server.py" ]; then
    echo "❄️  Starting Snowflake connection tester on port 8082..."
    cd /opt/nifi/scripts && pixi run python snowflake-test-server.py &
    echo "   Test Snowflake connectivity and run queries"
    echo ""
fi

# Call the original NiFi start script
exec /opt/nifi/scripts/start.sh "$@"
