#!/bin/bash
set -e

# SSH Tunnel Configuration
# This script establishes a reverse SSH tunnel to bypass Snowflake's ingress
# allowing direct access to NiFi without CSP restrictions

echo "=================================================="
echo "Starting SSH Tunnel for NiFi Remote Access"
echo "=================================================="

# Check if SSH tunnel is enabled
if [ -z "$ENABLE_SSH_TUNNEL" ] || [ "$ENABLE_SSH_TUNNEL" != "true" ]; then
    echo "SSH tunnel is disabled (ENABLE_SSH_TUNNEL != true)"
    exit 0
fi

# Validate required environment variables
if [ -z "$SSH_PRIVATE_KEY" ]; then
    echo "ERROR: SSH_PRIVATE_KEY environment variable is required"
    exit 1
fi

if [ -z "$SSH_USER" ]; then
    echo "ERROR: SSH_USER environment variable is required"
    exit 1
fi

if [ -z "$DMZ_IP" ]; then
    echo "ERROR: DMZ_IP environment variable is required"
    exit 1
fi

# Set defaults for optional variables
TUNNEL_REMOTE_PORT=${TUNNEL_REMOTE_PORT:-18080}
TUNNEL_LOCAL_PORT=${TUNNEL_LOCAL_PORT:-8080}
AUTOSSH_MONITOR_PORT=${AUTOSSH_MONITOR_PORT:-20000}
SSH_ALIVE_INTERVAL=${SSH_ALIVE_INTERVAL:-60}

echo "Configuration:"
echo "  SSH User: $SSH_USER"
echo "  Remote Host: $DMZ_IP"
echo "  Remote Port (on your Linux machine): $TUNNEL_REMOTE_PORT"
echo "  Local Port (NiFi in container): $TUNNEL_LOCAL_PORT"
echo "  AutoSSH Monitor Port: $AUTOSSH_MONITOR_PORT"

# Decode the SSH private key (if base64 encoded)
echo "Decoding SSH private key..."
DECODED_KEY=$(echo "$SSH_PRIVATE_KEY" | base64 -d 2>/dev/null || echo "$SSH_PRIVATE_KEY")

# Create a temporary file for the SSH key
KEY_FILE=$(mktemp)
echo "$DECODED_KEY" > "$KEY_FILE"
chmod 600 "$KEY_FILE"

echo "SSH key saved to temporary file: $KEY_FILE"

# Start the SSH tunnel in the background
# This creates a reverse tunnel: your Linux machine port -> NiFi container port
echo "Starting reverse SSH tunnel..."
echo "  Your Linux machine: localhost:$TUNNEL_REMOTE_PORT -> Container: localhost:$TUNNEL_LOCAL_PORT"

ssh-agent bash -c "
    ssh-add $KEY_FILE && \
    autossh \
        -M $AUTOSSH_MONITOR_PORT \
        -o StrictHostKeyChecking=no \
        -o ServerAliveInterval=$SSH_ALIVE_INTERVAL \
        -o ExitOnForwardFailure=yes \
        -gnNT \
        -R $TUNNEL_REMOTE_PORT:localhost:$TUNNEL_LOCAL_PORT \
        $SSH_USER@$DMZ_IP
" &

TUNNEL_PID=$!
echo "SSH tunnel started with PID: $TUNNEL_PID"

# Save PID for later cleanup
echo $TUNNEL_PID > /tmp/ssh-tunnel.pid

# Wait a moment to check if tunnel is established
sleep 3

if ps -p $TUNNEL_PID > /dev/null 2>&1; then
    echo "=================================================="
    echo "SSH Tunnel is RUNNING!"
    echo "=================================================="
    echo ""
    echo "Access NiFi from your Linux machine at:"
    echo "  http://localhost:$TUNNEL_REMOTE_PORT/nifi"
    echo ""
    echo "This bypasses Snowflake's ingress completely."
    echo "=================================================="
else
    echo "ERROR: SSH tunnel failed to start"
    rm -f "$KEY_FILE"
    exit 1
fi

# Cleanup function
cleanup() {
    echo "Stopping SSH tunnel..."
    if [ -f /tmp/ssh-tunnel.pid ]; then
        kill $(cat /tmp/ssh-tunnel.pid) 2>/dev/null || true
        rm -f /tmp/ssh-tunnel.pid
    fi
    rm -f "$KEY_FILE"
}

trap cleanup EXIT

# Keep the script running (it will exit when the tunnel fails)
wait $TUNNEL_PID


