#!/bin/bash
# =====================================================
# Restart Helper Scripts for NiFi Container Services
# =====================================================
# Usage: restart-services.sh [service]
# Services: snowflake-test, token-debug, all

SCRIPTS_DIR="/opt/nifi/scripts"

restart_snowflake_test() {
    echo "🔄 Restarting Snowflake Test Server..."
    pkill -f "snowflake-test-server.py" 2>/dev/null || true
    sleep 1
    cd "$SCRIPTS_DIR" && pixi run python snowflake-test-server.py &
    echo "✅ Snowflake Test Server restarted on port 8082"
}

restart_token_debug() {
    echo "🔄 Restarting Token Debug Server..."
    pkill -f "token-refresh-server.py" 2>/dev/null || true
    sleep 1
    cd "$SCRIPTS_DIR" && pixi run python token-refresh-server.py &
    echo "✅ Token Debug Server restarted on port 8081"
}

show_status() {
    echo "📊 Service Status:"
    echo ""
    ps aux | grep -E "(snowflake-test|token-refresh)" | grep -v grep || echo "No Python services running"
    echo ""
    echo "🌐 Listening Ports:"
    netstat -tlnp 2>/dev/null | grep -E "(8080|8081|8082|7681)" || ss -tlnp | grep -E "(8080|8081|8082|7681)"
}

case "${1:-status}" in
    snowflake|snowflake-test)
        restart_snowflake_test
        ;;
    token|token-debug)
        restart_token_debug
        ;;
    all)
        restart_snowflake_test
        restart_token_debug
        ;;
    status)
        show_status
        ;;
    *)
        echo "Usage: $0 [snowflake-test|token-debug|all|status]"
        echo ""
        echo "Commands:"
        echo "  snowflake-test  - Restart Snowflake connection tester (port 8082)"
        echo "  token-debug     - Restart Token debug server (port 8081)"
        echo "  all             - Restart all Python services"
        echo "  status          - Show service status (default)"
        ;;
esac


