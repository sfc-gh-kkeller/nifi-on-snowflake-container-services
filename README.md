# Running Apache NiFi on Snowflake Container Services

A ready-to-deploy setup for running Apache NiFi 2.6.0 on Snowflake Container Services (SPCS), with patches for known SPCS compatibility issues.

Includes a sample PostgreSQL-to-Snowflake flow and a token debug UI so you can start experimenting immediately.

## What's Included

- **Patched NiFi Docker image** that works behind SPCS ingress (fixes the `:80` port rewrite issue in `nifi-web-servlet-shared`)
- **HTTP-only configuration** (SPCS terminates TLS at ingress)
- **Content Security Policy** tuned for Snowflake's ingress URL patterns
- **Token debug UI** (port 8081) — web interface to inspect Snowflake OAuth tokens, decode JWTs, and copy ready-to-use JDBC URLs
- **Web terminal** (port 7681 via ttyd) — shell access inside the container for debugging
- **Token refresh daemon** — keeps `/tmp/snowflake_jdbc_url.txt` up to date as Snowflake rotates the session token
- **API proxy** — strips `X-Forwarded-Port` headers that cause NiFi to generate broken URLs
- **Sample flow** — `QueryDatabaseTableRecord` (PostgreSQL) → `PutDatabaseRecord` (Snowflake) as a starting point

## Quick Start

### 1. Set Up Snowflake Infrastructure

Run `snowflake-setup.sql` in Snowflake to create the image repository, compute pool, warehouse, database, and roles.

### 2. Build and Push the Image

```bash
./build-and-push.sh
```

### 3. Deploy the Service

```bash
./deploy-service.sh
```

Or run `create-nifi-service.sql` directly in Snowflake.

### 4. Access NiFi

```sql
SHOW ENDPOINTS IN SERVICE NIFI_CDC_SERVICE;
```

Open the `nifi-ui` endpoint URL. Login with the credentials from the service spec (default: `admin` / `changeme_admin_password`).

## SPCS Endpoints

| Endpoint | Port | Purpose |
|---|---|---|
| `nifi-ui` | 8080 | NiFi web UI |
| `token-debug` | 8081 | OAuth token inspector and JDBC URL builder |
| `web-terminal` | 7681 | Shell access inside the container |

## Snowflake OAuth & JDBC

SPCS provides an OAuth token at `/snowflake/session/token` inside the container. This token is auto-refreshed by Snowflake every few minutes and valid for up to 1 hour.

To connect NiFi to Snowflake via JDBC:

1. Open the **token debug UI** (port 8081) through the SPCS ingress
2. Copy the pre-built JDBC URL (already URL-encoded)
3. Paste it into a NiFi `DBCPConnectionPool` as the **Database Connection URL**
4. Leave **Database User** and **Password** empty (OAuth handles auth)

The JDBC URL format:
```
jdbc:snowflake://<SNOWFLAKE_HOST>/?authenticator=oauth&token=<URL_ENCODED_TOKEN>&db=...&schema=...&warehouse=...
```

The token refresh daemon keeps `/tmp/snowflake_jdbc_url.txt` updated automatically.

## Patches & Workarounds

### Port :80 Rewrite Fix

SPCS ingress forwards requests with `X-Forwarded-Port: 80`, which causes NiFi to generate URLs like `https://host:80/nifi` that break the UI. This image patches `nifi-web-servlet-shared-2.6.0.jar` inside the framework NAR to fix this behavior.

### API Proxy

The `proxy/` container strips `X-Forwarded-Port` and other problematic headers before forwarding to NiFi, providing an additional layer of protection against ingress header issues.

### CSP Configuration

The default NiFi Content Security Policy blocks SPCS ingress URLs. The Dockerfile configures a permissive CSP that allows `connect-src *` for Snowflake's dynamic endpoint hostnames.

## Sample Flow

The included `nifi-flow.json` demonstrates a basic PostgreSQL → Snowflake pipeline:

1. **QueryDatabaseTableRecord** — Polls a PostgreSQL table for new rows using a max-value column (e.g., `id`)
2. **PutDatabaseRecord** — Inserts rows into a Snowflake table via JDBC

PostgreSQL and Snowflake JDBC drivers are pre-installed in the image. To use the sample flow, configure the connection pools with your database credentials through the NiFi UI.

## Local Testing

```bash
./test-local.sh
# NiFi UI: http://localhost:8080/nifi  (admin / adminpassword123)
```

This starts NiFi and a PostgreSQL instance via Docker Compose.

## File Structure

```
├── Dockerfile                    # NiFi image with patches, JDBC drivers, and tooling
├── docker-compose.yml            # Local testing environment
├── nifi-flow.json                # Sample flow (PostgreSQL → Snowflake)
├── nifi-properties.xml           # NiFi variable registry
├── nifi-web-servlet-shared-2.6.0.jar  # Patched JAR for port :80 fix
├── snowflake-service-spec.yaml   # SPCS service specification
├── snowflake-setup.sql           # Snowflake infrastructure (compute pool, image repo, etc.)
├── create-nifi-service.sql       # Service creation SQL with full spec
├── postgres-setup.sql            # Sample PostgreSQL tables for testing
├── env.example                   # Environment variables template
├── build-and-push.sh             # Build and push Docker image to Snowflake
├── deploy-service.sh             # Deploy the SPCS service
├── monitor-service.sh            # View service status and logs
├── test-local.sh                 # Start local Docker Compose environment
├── scripts/
│   ├── start.sh                  # NiFi startup (HTTP-only mode support)
│   ├── nifi-entrypoint-wrapper.sh # Entrypoint: token setup, daemon, ttyd
│   ├── token-refresh-server.py   # Token debug UI (port 8081)
│   ├── token-refresh-daemon.sh   # Background token/JDBC URL refresh
│   ├── apply-flow.py             # Programmatic flow deployment via NiFi API
│   ├── bootstrap-flow.sh         # Flow bootstrap on startup
│   └── ...
└── proxy/                        # API proxy to fix ingress header issues
    ├── Dockerfile
    ├── app.py
    └── requirements.txt
```

## Troubleshooting

```sql
-- Service status
CALL SYSTEM$GET_SERVICE_STATUS('NIFI_CDC_SERVICE');

-- Container logs
CALL SYSTEM$GET_SERVICE_LOGS('NIFI_CDC_SERVICE', '0', 'nifi-cdc', 500);

-- Restart
ALTER SERVICE NIFI_CDC_SERVICE SUSPEND;
ALTER SERVICE NIFI_CDC_SERVICE RESUME;
```

Use the **web terminal** (port 7681) for interactive debugging inside the container.
