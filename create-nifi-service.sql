-- =====================================================
-- Create NiFi CDC Service in Snowflake
-- =====================================================
-- This script creates the NiFi CDC service with the complete specification

-- Set context
USE DATABASE NIFI_DATABASE;
USE SCHEMA NIFI_SCHEMA;
USE WAREHOUSE CDC_WAREHOUSE;

-- =====================================================
-- Step 1: Verify Prerequisites
-- =====================================================
-- NOTE: Authentication uses OAuth token at /snowflake/session/token
--       No secrets needed! Token automatically provided by Snowflake.

-- Verify compute pool exists (should already be created from snowflake-setup.sql)
SHOW COMPUTE POOLS LIKE 'NIFI_COMPUTE_POOL';

-- Verify image exists
SHOW IMAGES IN IMAGE REPOSITORY NIFI_IMAGE_REPO;

-- Create stage for NiFi config with correct encryption for Container Services
CREATE STAGE IF NOT EXISTS NIFI_STAGE
  ENCRYPTION = (TYPE = 'SNOWFLAKE_SSE')
  COMMENT = 'Stage for NiFi configuration files - used for volume mounting';

GRANT READ, WRITE ON STAGE NIFI_STAGE TO ROLE CDC_ROLE;

-- =====================================================
-- Step 3: Create the NiFi CDC Service
-- =====================================================

CREATE SERVICE IF NOT EXISTS NIFI_CDC_SERVICE
  IN COMPUTE POOL NIFI_COMPUTE_POOL
  FROM SPECIFICATION $$
spec:
  containers:
  - name: nifi-cdc
    image: /nifi_database/nifi_schema/nifi_image_repo/nifi-cdc:latest
    env:
      # NiFi Configuration - HTTP only (Snowflake handles TLS at ingress)
      NIFI_WEB_HTTP_PORT: "8080"
      NIFI_WEB_HTTP_HOST: "0.0.0.0"
      NIFI_CLUSTER_IS_NODE: "false"
      NIFI_ELECTION_MAX_WAIT: "1 min"
      # Proxy settings - Use wildcard to accept any Snowflake ingress hostname
      # This allows the service to work even when endpoint URL changes on redeployment
      # Safe within Snowflake Container Services as ingress handles authentication
      NIFI_WEB_PROXY_HOST: "*"
      NIFI_WEB_PROXY_CONTEXT_PATH: "/nifi,/nifi-api"
      SINGLE_USER_CREDENTIALS_USERNAME: "admin"
      SINGLE_USER_CREDENTIALS_PASSWORD: "changeme_admin_password"
      NIFI_SENSITIVE_PROPS_KEY: "changeme_sensitive_props_key_12345"
      # Disable automatic flow bootstrapping (manual configuration needed)
      BOOTSTRAP_NIFI_FLOW: "false"
      
      # PostgreSQL CDC Configuration
      # Using websocket tunnel to reach PostgreSQL on laptop for testing
      POSTGRES_HOST: "websocket-multi-db-service.mssi.svc.spcs.internal"
      POSTGRES_PORT: "5432"
      POSTGRES_DATABASE: "test_db"
      POSTGRES_USER: "kevin"
      POSTGRES_PASSWORD: ""
      CDC_TABLE: "public.users"
      CDC_MAX_COLUMNS: "id"
      
      # Snowflake Configuration
      # SNOWFLAKE_HOST and SNOWFLAKE_ACCOUNT are AUTO-SET by Snowflake Container Services
      # DO NOT override them! Only set the ones Snowflake doesn't provide:
      SNOWFLAKE_DATABASE: "CDC_DATABASE"
      SNOWFLAKE_SCHEMA: "CDC_SCHEMA"
      SNOWFLAKE_WAREHOUSE: "CDC_WAREHOUSE"
      SNOWFLAKE_ROLE: "CDC_ROLE"
      
      # SSH Tunnel Configuration (OPTIONAL - to bypass Snowflake ingress)
      # Set ENABLE_SSH_TUNNEL: "true" to activate reverse SSH tunnel
      # This allows direct access to NiFi from your Linux machine, bypassing CSP
      ENABLE_SSH_TUNNEL: "false"
      # SSH_PRIVATE_KEY: ""  # Base64 encoded SSH private key (uncomment and set to enable)
      # SSH_USER: "your_linux_username"
      # DMZ_IP: "your_linux_machine_ip"
      # TUNNEL_REMOTE_PORT: "18080"  # Port on your Linux machine (optional, default 18080)
      # TUNNEL_LOCAL_PORT: "8080"    # NiFi port in container (optional, default 8080)
      # AUTOSSH_MONITOR_PORT: "20000"  # AutoSSH monitor port (optional, default 20000)
    
    volumeMounts:
    - name: nifi-logs
      mountPath: /opt/nifi/nifi-current/logs
    - name: nifi-flowfile-repository
      mountPath: /opt/nifi/nifi-current/flowfile_repository
    - name: nifi-database-repository
      mountPath: /opt/nifi/nifi-current/database_repository
    - name: nifi-content-repository
      mountPath: /opt/nifi/nifi-current/content_repository
    - name: nifi-provenance-repository
      mountPath: /opt/nifi/nifi-current/provenance_repository
    
    resources:
      requests:
        memory: "4Gi"
        cpu: "2"
      limits:
        memory: "8Gi"
        cpu: "4"
    
    readinessProbe:
      path: /nifi
      port: 8080

  endpoints:
  - name: nifi-ui
    port: 8080
    public: true
    protocol: HTTP
  - name: token-debug
    port: 8081
    public: true
    protocol: HTTP
  - name: web-terminal
    port: 7681
    public: true
    protocol: HTTP
  - name: snowflake-test
    port: 8082
    public: true
    protocol: HTTP

  volumes:
  - name: nifi-logs
    source: local
  - name: nifi-flowfile-repository
    source: local
  - name: nifi-database-repository
    source: local
  - name: nifi-content-repository
    source: local
  - name: nifi-provenance-repository
    source: local

# Enable executeAsCaller to access user identity headers from ingress
# Headers available: Sf-Context-Current-User, Sf-Context-Current-User-Token
capabilities:
  securityContext:
    executeAsCaller: true
$$
  MIN_INSTANCES = 1
  MAX_INSTANCES = 1
  AUTO_RESUME = TRUE
COMMENT = 'NiFi CDC service with proxy for PostgreSQL to Snowflake replication';

-- Grant permissions on service
GRANT USAGE ON SERVICE NIFI_CDC_SERVICE TO ROLE CDC_ROLE;
GRANT MONITOR ON SERVICE NIFI_CDC_SERVICE TO ROLE CDC_ROLE;

-- =====================================================
-- Service Management Commands
-- =====================================================

-- Check service status
SHOW SERVICES;
CALL SYSTEM$GET_SERVICE_STATUS('NIFI_CDC_SERVICE');

-- Get service endpoint URL
SHOW ENDPOINTS IN SERVICE NIFI_CDC_SERVICE;

-- View service logs (check container startup)
-- CALL SYSTEM$GET_SERVICE_LOGS('NIFI_CDC_SERVICE', '0', 'nifi-cdc', 100);

-- =====================================================
-- Service Operations
-- =====================================================

-- Suspend service (stops the container, preserves volumes)
-- ALTER SERVICE NIFI_CDC_SERVICE SUSPEND;

-- Resume service (starts the container)
-- ALTER SERVICE NIFI_CDC_SERVICE RESUME;

-- Drop service (WARNING: This will delete volumes and data)
-- DROP SERVICE NIFI_CDC_SERVICE;

-- Upgrade service with new image
-- ALTER SERVICE NIFI_CDC_SERVICE FROM SPECIFICATION $$
-- ... paste updated spec here ...
-- $$;

-- =====================================================
-- Monitoring Queries
-- =====================================================

-- Check if service is running
SELECT 
  name,
  database_name,
  schema_name,
  compute_pool,
  spec,
  min_instances,
  max_instances,
  created_on
FROM INFORMATION_SCHEMA.SERVICES
WHERE name = 'NIFI_CDC_SERVICE';

-- View container logs for troubleshooting
-- CALL SYSTEM$GET_SERVICE_LOGS('NIFI_CDC_SERVICE', '0', 'nifi-cdc', 1000);

-- Monitor CDC ingestion into users table
-- SELECT 
--   cdc_operation,
--   COUNT(*) as count,
--   MAX(cdc_ingestion_timestamp) as last_ingestion
-- FROM CDC_DATABASE.CDC_SCHEMA.USERS
-- GROUP BY cdc_operation;

-- =====================================================
-- Snowflake Container Services Authentication Guide
-- =====================================================

/*
CONNECTING TO SNOWFLAKE FROM WITHIN A CONTAINER:

Snowflake provides TWO authentication methods for containers:

━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
1. OAUTH TOKEN (RECOMMENDED for Python/Apps)
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

Snowflake automatically provides an OAuth token inside containers at:
  📁 /snowflake/session/token

Benefits:
  ✅ Automatic provisioning (no credential management)
  ✅ Scoped to container (enhanced security)
  ✅ Short-lived (10-minute validity, auto-refreshed)
  ✅ Internal connectivity (no public internet exposure)

Python Example:
```python
import os
import snowflake.connector

def get_login_token():
    with open('/snowflake/session/token', 'r') as f:
        return f.read().strip()

conn = snowflake.connector.connect(
    host=os.getenv('SNOWFLAKE_HOST'),           # Internal: "snowflake.local"
    account=os.getenv('SNOWFLAKE_ACCOUNT'),     # Your account identifier
    token=get_login_token(),
    authenticator='oauth',
    database=os.getenv('SNOWFLAKE_DATABASE'),
    schema=os.getenv('SNOWFLAKE_SCHEMA'),
    warehouse=os.getenv('SNOWFLAKE_WAREHOUSE')
)
```

JDBC URL Format:
```
jdbc:snowflake://snowflake.local/?account=<account>&authenticator=oauth&token=<token_from_file>
```

━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
2. SNOWFLAKE SECRETS (USED in this config)
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

For applications like NiFi that may not easily support token-based auth,
use Snowflake Secrets to inject credentials securely.

Benefits:
  ✅ No hardcoded credentials
  ✅ Centralized credential management
  ✅ Easy to rotate passwords
  ✅ Works with traditional username/password auth

Configuration (already applied above):
1. Create secret with credentials
2. Reference secret in service spec
3. Credentials injected as environment variables
4. Application reads from env vars

JDBC URL Format:
```
jdbc:snowflake://snowflake.local/?account=<account>&user=<user>&password=<password>
```

━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
IMPORTANT: Internal vs External Connectivity
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

❌ DON'T USE: https://your-account.snowflakecomputing.com
   - Goes over public internet
   - Higher latency
   - Additional security considerations

✅ USE: snowflake.local (or SNOWFLAKE_HOST env var)
   - Internal Snowflake network
   - Lower latency
   - Better security
   - No egress charges

━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
Environment Variables Automatically Available:
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

Snowflake automatically provides these in containers:
  - SNOWFLAKE_HOST (internal hostname)
  - SNOWFLAKE_ACCOUNT (your account identifier)
  
You still need to set:
  - SNOWFLAKE_DATABASE
  - SNOWFLAKE_SCHEMA
  - SNOWFLAKE_WAREHOUSE
  - SNOWFLAKE_ROLE

━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
*/

su