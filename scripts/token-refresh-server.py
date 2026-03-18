#!/usr/bin/env python3
"""
Token Refresh Server for Snowflake Container Services
======================================================
This lightweight HTTP server captures user identity headers from Snowflake ingress
and writes them to files that NiFi can read via Expression Language.

Headers captured:
  - Sf-Context-Current-User       -> /tmp/sf_current_user.txt
  - Sf-Context-Current-User-Token -> /tmp/sf_user_token.txt

The token refreshes every time you access this endpoint through Snowflake ingress.
"""

import os
import json
import base64
import urllib.parse
from http.server import HTTPServer, BaseHTTPRequestHandler
from datetime import datetime, timezone


def url_encode_token(token):
    """URL-encode a token for use in JDBC URLs per Snowflake docs."""
    if not token:
        return ""
    return urllib.parse.quote(token, safe='')

TOKEN_FILE = "/tmp/sf_user_token.txt"
USER_FILE = "/tmp/sf_current_user.txt"
JDBC_FILE = "/tmp/sf_user_jdbc_url.txt"
STATUS_FILE = "/tmp/sf_token_status.json"
CONTAINER_TOKEN_FILE = "/snowflake/session/token"  # Auto-refreshed by Snowflake every few minutes!
COMBINED_TOKEN_FILE = "/tmp/sf_combined_token.txt"
SERVICE_JDBC_FILE = "/tmp/snowflake_jdbc_url.txt"
COMBINED_JDBC_FILE = "/tmp/sf_combined_jdbc_url.txt"


def read_fresh_token(filepath):
    """Always read the LATEST token from file - Snowflake refreshes them!"""
    if os.path.exists(filepath):
        try:
            with open(filepath, 'r') as f:
                return f.read().strip()
        except Exception as e:
            return f"ERROR: {e}"
    return ""


def decode_jwt(token):
    """
    Decode a JWT token without verification.
    Returns (header, payload, signature, error)
    """
    if not token:
        return None, None, None, "No token provided"
    
    try:
        parts = token.split('.')
        if len(parts) != 3:
            return None, None, None, f"Invalid JWT format (expected 3 parts, got {len(parts)})"
        
        # Decode header
        header_b64 = parts[0]
        # Add padding if needed
        header_b64 += '=' * (4 - len(header_b64) % 4) if len(header_b64) % 4 else ''
        header_json = base64.urlsafe_b64decode(header_b64).decode('utf-8')
        header = json.loads(header_json)
        
        # Decode payload
        payload_b64 = parts[1]
        payload_b64 += '=' * (4 - len(payload_b64) % 4) if len(payload_b64) % 4 else ''
        payload_json = base64.urlsafe_b64decode(payload_b64).decode('utf-8')
        payload = json.loads(payload_json)
        
        # Signature (just keep as base64)
        signature = parts[2]
        
        return header, payload, signature, None
    except Exception as e:
        return None, None, None, f"Failed to decode JWT: {str(e)}"


def get_token_validity(payload):
    """
    Calculate token validity from JWT payload.
    Returns dict with expiration info.
    """
    if not payload:
        return {"error": "No payload"}
    
    now = datetime.now(timezone.utc)
    result = {
        "now_utc": now.isoformat(),
    }
    
    # Check for expiration time (exp)
    if 'exp' in payload:
        exp_timestamp = payload['exp']
        exp_time = datetime.fromtimestamp(exp_timestamp, timezone.utc)
        result['expires_at'] = exp_time.isoformat()
        result['expires_at_local'] = exp_time.astimezone().strftime('%Y-%m-%d %H:%M:%S %Z')
        
        remaining = exp_time - now
        result['remaining_seconds'] = remaining.total_seconds()
        
        if remaining.total_seconds() > 0:
            minutes, seconds = divmod(int(remaining.total_seconds()), 60)
            hours, minutes = divmod(minutes, 60)
            if hours > 0:
                result['remaining_human'] = f"{hours}h {minutes}m {seconds}s"
            elif minutes > 0:
                result['remaining_human'] = f"{minutes}m {seconds}s"
            else:
                result['remaining_human'] = f"{seconds}s"
            result['is_valid'] = True
            result['status'] = '✅ VALID'
        else:
            result['remaining_human'] = "EXPIRED"
            result['is_valid'] = False
            result['status'] = '❌ EXPIRED'
    else:
        result['error'] = "No 'exp' claim in token"
        result['status'] = '⚠️ NO EXPIRY'
    
    # Check for issued at time (iat)
    if 'iat' in payload:
        iat_timestamp = payload['iat']
        iat_time = datetime.fromtimestamp(iat_timestamp, timezone.utc)
        result['issued_at'] = iat_time.isoformat()
        result['age_seconds'] = (now - iat_time).total_seconds()
    
    # Check for not before time (nbf)
    if 'nbf' in payload:
        nbf_timestamp = payload['nbf']
        nbf_time = datetime.fromtimestamp(nbf_timestamp, timezone.utc)
        result['not_before'] = nbf_time.isoformat()
    
    return result


def format_payload_html(payload):
    """Format JWT payload as HTML table"""
    if not payload:
        return "<p>No payload to display</p>"
    
    rows = []
    for key, value in payload.items():
        # Special formatting for timestamps
        if key in ('exp', 'iat', 'nbf') and isinstance(value, (int, float)):
            try:
                dt = datetime.fromtimestamp(value, timezone.utc)
                value_display = f"{value} ({dt.strftime('%Y-%m-%d %H:%M:%S UTC')})"
            except:
                value_display = str(value)
        else:
            value_display = json.dumps(value) if isinstance(value, (dict, list)) else str(value)
        
        rows.append(f'<tr><td><strong>{key}</strong></td><td class="value">{value_display}</td></tr>')
    
    return f'<table><tr><th>Claim</th><th>Value</th></tr>{"".join(rows)}</table>'


class TokenRefreshHandler(BaseHTTPRequestHandler):
    
    def log_message(self, format, *args):
        # Custom logging
        print(f"[{datetime.now().isoformat()}] {format % args}")
    
    def send_html_response(self, status, html):
        self.send_response(status)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Access-Control-Allow-Origin', '*')
        self.end_headers()
        self.wfile.write(html.encode())
    
    def send_json_response(self, status, data):
        self.send_response(status)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Access-Control-Allow-Origin', '*')
        self.end_headers()
        self.wfile.write(json.dumps(data, indent=2).encode())
    
    def do_GET(self):
        if self.path == '/':
            self.handle_debug()  # Default to debug page
        elif self.path == '/refresh':
            self.handle_refresh()
        elif self.path == '/status':
            self.handle_status()
        elif self.path == '/debug':
            self.handle_debug()
        elif self.path == '/health':
            self.send_json_response(200, {"status": "healthy"})
        else:
            self.send_json_response(404, {"error": "Not found"})
    
    def handle_refresh(self):
        """Capture headers and write to files"""
        user = self.headers.get('Sf-Context-Current-User', '')
        token = self.headers.get('Sf-Context-Current-User-Token', '')
        
        # Debug: log all Sf-* headers
        sf_headers = {k: v for k, v in self.headers.items() if k.lower().startswith('sf-')}
        print(f"Snowflake headers received: {list(sf_headers.keys())}")
        
        if not token:
            self.send_json_response(400, {
                "error": "No user token in headers",
                "hint": "Access this endpoint through Snowflake ingress URL",
                "headers_received": list(self.headers.keys()),
                "sf_headers": sf_headers
            })
            return
        
        # Write token to file
        with open(TOKEN_FILE, 'w') as f:
            f.write(token)
        os.chmod(TOKEN_FILE, 0o644)
        
        # Write user to file
        with open(USER_FILE, 'w') as f:
            f.write(user)
        os.chmod(USER_FILE, 0o644)
        
        # Build JDBC URL with COMBINED token for caller's rights
        # Format: <service-oauth-token>.<user-token>
        host = os.environ.get('SNOWFLAKE_HOST', '')
        account = os.environ.get('SNOWFLAKE_ACCOUNT', '')
        db = os.environ.get('SNOWFLAKE_DATABASE', '')
        schema = os.environ.get('SNOWFLAKE_SCHEMA', '')
        warehouse = os.environ.get('SNOWFLAKE_WAREHOUSE', '')
        role = os.environ.get('SNOWFLAKE_ROLE', '')
        
        # Read service token and combine with user token
        service_token = ""
        if os.path.exists("/snowflake/session/token"):
            with open("/snowflake/session/token", 'r') as f:
                service_token = f.read().strip()
        
        # Combined token for caller's rights
        combined_token = f"{service_token}.{token}" if service_token else token
        
        # Build JDBC URL - NO user= or account= parameters for OAuth!
        # Token MUST be URL-encoded per Snowflake docs
        encoded_token = url_encode_token(combined_token)
        jdbc_url = f"jdbc:snowflake://{host}/?authenticator=oauth&token={encoded_token}&db={db}&schema={schema}&warehouse={warehouse}"
        if role:
            jdbc_url += f"&role={role}"
        
        with open(JDBC_FILE, 'w') as f:
            f.write(jdbc_url)
        os.chmod(JDBC_FILE, 0o644)
        
        # Also write the combined token separately
        with open("/tmp/sf_combined_token.txt", 'w') as f:
            f.write(combined_token)
        os.chmod("/tmp/sf_combined_token.txt", 0o644)
        
        # Write status
        status = {
            "timestamp": datetime.now().isoformat(),
            "user": user,
            "user_token_length": len(token),
            "service_token_length": len(service_token),
            "combined_token_length": len(combined_token),
            "caller_rights": True,
            "files_written": [TOKEN_FILE, USER_FILE, JDBC_FILE, "/tmp/sf_combined_token.txt"]
        }
        with open(STATUS_FILE, 'w') as f:
            json.dump(status, f, indent=2)
        
        self.send_json_response(200, {
            "success": True,
            "message": "Token refreshed!",
            "user": user,
            "token_length": len(token),
            "files": {
                "token": TOKEN_FILE,
                "user": USER_FILE,
                "jdbc_url": JDBC_FILE
            },
            "nifi_usage": {
                "user_token": "${literal(''):replaceAll('.*', trim(file('/tmp/sf_user_token.txt')))}",
                "current_user": "${literal(''):replaceAll('.*', trim(file('/tmp/sf_current_user.txt')))}",
                "or_env_var": "After NiFi restart: ${SF_USER_TOKEN}"
            }
        })
    
    def handle_status(self):
        """Show current token status"""
        try:
            if os.path.exists(STATUS_FILE):
                with open(STATUS_FILE, 'r') as f:
                    status = json.load(f)
                status["age_seconds"] = (datetime.now() - datetime.fromisoformat(status["timestamp"])).total_seconds()
                self.send_json_response(200, status)
            else:
                self.send_json_response(200, {
                    "status": "No token captured yet",
                    "hint": "Visit /refresh through Snowflake ingress"
                })
        except Exception as e:
            self.send_json_response(500, {"error": str(e)})
    
    def handle_debug(self):
        """Show all environment variables, tokens, and debug info"""
        
        # ALWAYS read FRESH tokens - Snowflake refreshes them every few minutes!
        container_token = read_fresh_token(CONTAINER_TOKEN_FILE)
        user_token = read_fresh_token(TOKEN_FILE)
        current_user = read_fresh_token(USER_FILE)
        combined_token_file = read_fresh_token(COMBINED_TOKEN_FILE)
        
        # Read JDBC URLs
        service_jdbc_url = read_fresh_token(SERVICE_JDBC_FILE)
        combined_jdbc_url = read_fresh_token(COMBINED_JDBC_FILE)
        user_jdbc_url = read_fresh_token(JDBC_FILE)
        
        # Decode tokens
        container_header, container_payload, container_sig, container_err = decode_jwt(container_token)
        user_header, user_payload, user_sig, user_err = decode_jwt(user_token)
        
        # Get token validity
        container_validity = get_token_validity(container_payload) if container_payload else {"status": "⚠️ NO TOKEN"}
        user_validity = get_token_validity(user_payload) if user_payload else {"status": "⚠️ NO TOKEN"}
        
        # Build combined token for caller's rights (live calculation)
        # Also read from file if daemon has already created it
        combined_token_live = ""
        if container_token and user_token:
            combined_token_live = f"{container_token}.{user_token}"
        elif container_token:
            combined_token_live = container_token
        
        # Use file version if available (updated by daemon), otherwise use live
        combined_token = combined_token_file if combined_token_file else combined_token_live
        
        # Get Snowflake env vars for JDBC URLs
        sf_host = os.environ.get('SNOWFLAKE_HOST', '')
        sf_account = os.environ.get('SNOWFLAKE_ACCOUNT', '')
        sf_database = os.environ.get('SNOWFLAKE_DATABASE', '')
        sf_schema = os.environ.get('SNOWFLAKE_SCHEMA', '')
        sf_warehouse = os.environ.get('SNOWFLAKE_WAREHOUSE', '')
        sf_role = os.environ.get('SNOWFLAKE_ROLE', '')
        
        # Get PostgreSQL env vars
        pg_host = os.environ.get('POSTGRES_HOST', '')
        pg_port = os.environ.get('POSTGRES_PORT', '5432')
        pg_database = os.environ.get('POSTGRES_DATABASE', '')
        pg_user = os.environ.get('POSTGRES_USER', '')
        
        # Build proposed JDBC URLs - tokens must be URL-encoded!
        # Note: account= and user= parameters removed per Snowflake OAuth docs
        encoded_service = url_encode_token(container_token) if container_token else "<URL_ENCODED_SERVICE_TOKEN>"
        encoded_combined = url_encode_token(combined_token) if combined_token else "<URL_ENCODED_COMBINED_TOKEN>"
        
        snowflake_jdbc_service = f"jdbc:snowflake://{sf_host}/?authenticator=oauth&token={encoded_service}&db={sf_database}&schema={sf_schema}&warehouse={sf_warehouse}&role={sf_role}"
        snowflake_jdbc_combined = f"jdbc:snowflake://{sf_host}/?authenticator=oauth&token={encoded_combined}&db={sf_database}&schema={sf_schema}&warehouse={sf_warehouse}&role={sf_role}"
        postgres_jdbc = f"jdbc:postgresql://{pg_host}:{pg_port}/{pg_database}"
        
        # Get all Snowflake-related env vars
        snowflake_vars = {k: v for k, v in sorted(os.environ.items()) 
                         if 'SNOWFLAKE' in k.upper() or 'SF_' in k.upper() or 'SNOW' in k.upper()}
        
        # Get all NiFi-related env vars
        nifi_vars = {k: v for k, v in sorted(os.environ.items()) 
                    if 'NIFI' in k.upper()}
        
        # Get all other env vars
        other_vars = {k: v for k, v in sorted(os.environ.items()) 
                     if 'SNOWFLAKE' not in k.upper() and 'SF_' not in k.upper() 
                     and 'SNOW' not in k.upper() and 'NIFI' not in k.upper()}
        
        # Get all request headers
        headers = dict(self.headers)
        sf_headers = {k: v for k, v in headers.items() if k.lower().startswith('sf-')}
        
        # Build HTML response
        html = f"""<!DOCTYPE html>
<html>
<head>
    <title>NiFi Token Debug</title>
    <style>
        body {{ font-family: monospace; background: #1e1e1e; color: #d4d4d4; padding: 20px; }}
        h1 {{ color: #569cd6; }}
        h2 {{ color: #4ec9b0; margin-top: 30px; border-bottom: 1px solid #444; padding-bottom: 5px; }}
        h3 {{ color: #dcdcaa; }}
        .section {{ background: #252526; padding: 15px; border-radius: 5px; margin: 10px 0; overflow-x: auto; }}
        .token {{ background: #0d0d0d; padding: 10px; border: 1px solid #444; word-break: break-all; white-space: pre-wrap; font-size: 11px; }}
        .success {{ color: #4ec9b0; }}
        .warning {{ color: #ce9178; }}
        .error {{ color: #f44747; }}
        .valid {{ background: #1e3a1e; border: 1px solid #4ec9b0; padding: 10px; border-radius: 5px; }}
        .expired {{ background: #3a1e1e; border: 1px solid #f44747; padding: 10px; border-radius: 5px; }}
        .unknown {{ background: #3a3a1e; border: 1px solid #ce9178; padding: 10px; border-radius: 5px; }}
        .validity-box {{ font-size: 18px; margin: 10px 0; }}
        table {{ border-collapse: collapse; width: 100%; }}
        td, th {{ border: 1px solid #444; padding: 8px; text-align: left; }}
        th {{ background: #333; color: #569cd6; }}
        .value {{ max-width: 600px; word-break: break-all; }}
        a {{ color: #569cd6; }}
        .refresh-btn {{ background: #0e639c; color: white; padding: 10px 20px; border: none; cursor: pointer; margin: 5px; border-radius: 3px; }}
        .refresh-btn:hover {{ background: #1177bb; }}
        .countdown {{ font-size: 24px; font-weight: bold; }}
        .jwt-part {{ margin: 5px 0; }}
        .jwt-header {{ color: #f44747; }}
        .jwt-payload {{ color: #4ec9b0; }}
        .jwt-signature {{ color: #569cd6; }}
    </style>
    <script>
        // Auto-refresh page every 30 seconds
        setTimeout(function() {{ location.reload(); }}, 30000);
    </script>
</head>
<body>
    <h1>🔍 NiFi Token Debug Console</h1>
    <p>Timestamp: {datetime.now().isoformat()} (auto-refreshes every 30s)</p>
    
    <div>
        <button class="refresh-btn" onclick="location.reload()">🔄 Refresh Page</button>
        <button class="refresh-btn" onclick="location.href='/refresh'">📥 Capture User Token</button>
        <button class="refresh-btn" onclick="location.href='/'">🏠 Home</button>
    </div>
    
    <h2>⏱️ Token Validity Summary</h2>
    <div class="section">
        <table>
            <tr>
                <th>Token</th>
                <th>Status</th>
                <th>Expires At</th>
                <th>Time Remaining</th>
            </tr>
            <tr>
                <td><strong>Container Token</strong><br><small>/snowflake/session/token</small></td>
                <td>{container_validity.get('status', '⚠️ UNKNOWN')}</td>
                <td>{container_validity.get('expires_at_local', 'N/A')}</td>
                <td class="countdown">{container_validity.get('remaining_human', 'N/A')}</td>
            </tr>
            <tr>
                <td><strong>User Token</strong><br><small>Sf-Context-Current-User-Token</small></td>
                <td>{user_validity.get('status', '⚠️ UNKNOWN')}</td>
                <td>{user_validity.get('expires_at_local', 'N/A')}</td>
                <td class="countdown">{user_validity.get('remaining_human', 'N/A')}</td>
            </tr>
        </table>
    </div>
    
    <h2>🎟️ Container Token</h2>
    
    <h3>Raw Token (from /snowflake/session/token)</h3>
    <div class="section">
        <p>File: <code>{CONTAINER_TOKEN_FILE}</code> - {'<span class="success">EXISTS</span>' if os.path.exists(CONTAINER_TOKEN_FILE) else '<span class="error">NOT FOUND</span>'}</p>
        <p>Length: {len(container_token)} chars</p>
        <div class="token">{container_token if container_token else '(empty)'}</div>
    </div>
    
    <h3>Decoded Container Token</h3>
    <div class="section">
        {f'<p class="error">Decode Error: {container_err}</p>' if container_err else ''}
        {f'''
        <h4>Header (Algorithm & Type)</h4>
        <pre class="token jwt-header">{json.dumps(container_header, indent=2)}</pre>
        
        <h4>Payload (Claims)</h4>
        {format_payload_html(container_payload)}
        
        <h4>Signature</h4>
        <pre class="token jwt-signature" style="font-size: 10px;">{container_sig}</pre>
        ''' if container_header else '<p>No token to decode</p>'}
    </div>
    
    <h2>👤 User Token</h2>
    
    <h3>Raw Token (from Sf-Context-Current-User-Token header)</h3>
    <div class="section">
        <p>File: <code>{TOKEN_FILE}</code> - {'<span class="success">EXISTS</span>' if os.path.exists(TOKEN_FILE) else '<span class="warning">NOT CAPTURED YET</span>'}</p>
        <p>Length: {len(user_token)} chars</p>
        <p>Current User: <strong>{current_user if current_user else '(not captured)'}</strong></p>
        <div class="token">{user_token if user_token else '(empty - visit /refresh to capture)'}</div>
    </div>
    
    <h3>Decoded User Token</h3>
    <div class="section">
        {f'<p class="error">Decode Error: {user_err}</p>' if user_err else ''}
        {f'''
        <h4>Header (Algorithm & Type)</h4>
        <pre class="token jwt-header">{json.dumps(user_header, indent=2)}</pre>
        
        <h4>Payload (Claims)</h4>
        {format_payload_html(user_payload)}
        
        <h4>Signature</h4>
        <pre class="token jwt-signature" style="font-size: 10px;">{user_sig}</pre>
        ''' if user_header else '<p>No token to decode - visit /refresh to capture user token</p>'}
    </div>
    
    <h3>JDBC URL (constructed with container token)</h3>
    <div class="section">
        <p>File: <code>{JDBC_FILE}</code></p>
        <div class="token">{user_jdbc_url if user_jdbc_url else '(not constructed yet)'}</div>
    </div>
    
    <h2>🔗 Combined Token (for Caller's Rights)</h2>
    <div class="section">
        <p><strong>Format:</strong> <code>&lt;service-token&gt;.&lt;user-token&gt;</code></p>
        <p><strong>File:</strong> <code>{COMBINED_TOKEN_FILE}</code> {'<span class="success">(exists)</span>' if combined_token_file else '<span class="warning">(not yet created)</span>'}</p>
        <p>Length: {len(combined_token)} chars ({'<span class="success">READY</span>' if combined_token else '<span class="warning">Need both tokens</span>'})</p>
        <div class="token" style="max-height: 200px; overflow-y: auto;">{combined_token if combined_token else '(Need both service and user tokens - visit /refresh first)'}</div>
    </div>
    
    <h2>📋 Ready-to-Use JDBC URLs</h2>
    <div class="section">
        <h3>Service Token JDBC (from daemon - always fresh)</h3>
        <p><strong>File:</strong> <code>{SERVICE_JDBC_FILE}</code></p>
        <div class="token" style="max-height: 100px; overflow-y: auto;">{service_jdbc_url if service_jdbc_url else '(not available yet)'}</div>
        
        <h3>Combined Token JDBC (for caller's rights)</h3>
        <p><strong>File:</strong> <code>{COMBINED_JDBC_FILE}</code></p>
        <div class="token" style="max-height: 100px; overflow-y: auto;">{combined_jdbc_url if combined_jdbc_url else '(visit /refresh first to capture user token)'}</div>
    </div>
    
    <h2>🗄️ NiFi JDBC Configuration</h2>
    
    <h3>❄️ Snowflake Connection Pool</h3>
    <div class="section">
        <table>
            <tr><th>Property</th><th>Value</th></tr>
            <tr><td><strong>Database Driver Class Name</strong></td><td><code>net.snowflake.client.jdbc.SnowflakeDriver</code></td></tr>
            <tr><td><strong>Database Driver Location(s)</strong></td><td><code>/opt/nifi/nifi-current/lib/jdbc/snowflake-jdbc-3.19.1.jar</code></td></tr>
            <tr><td><strong>Database User</strong></td><td><em>(leave empty for OAuth)</em></td></tr>
            <tr><td><strong>Password</strong></td><td><em>(leave empty for OAuth)</em></td></tr>
        </table>
        
        <p class="success">✅ Tokens are URL-encoded per Snowflake docs (account= and user= removed)</p>
        
        <h4>Option 1: Service Token Only (connects as service user)</h4>
        <div class="token">jdbc:snowflake://{sf_host}/?authenticator=oauth&amp;token=&lt;URL_ENCODED_TOKEN&gt;&amp;db={sf_database}&amp;schema={sf_schema}&amp;warehouse={sf_warehouse}&amp;role={sf_role}</div>
        
        <h4>Option 2: Combined Token (connects as calling user - caller's rights)</h4>
        <div class="token">jdbc:snowflake://{sf_host}/?authenticator=oauth&amp;token=&lt;URL_ENCODED_COMBINED&gt;&amp;db={sf_database}&amp;schema={sf_schema}&amp;warehouse={sf_warehouse}&amp;role={sf_role}</div>
        <p class="warning">⚠️ For combined token, read from <code>/tmp/sf_combined_jdbc_url.txt</code> after visiting /refresh</p>
        
        <h4>Full JDBC URL with Current Service Token (URL-encoded, copy-paste ready)</h4>
        <div class="token" style="max-height: 150px; overflow-y: auto;">{snowflake_jdbc_service}</div>
        
        <h4>Full JDBC URL with Combined Token (URL-encoded, copy-paste ready)</h4>
        <div class="token" style="max-height: 150px; overflow-y: auto;">{snowflake_jdbc_combined if combined_token else '(visit /refresh first to get user token)'}</div>
    </div>
    
    <h3>🐘 PostgreSQL Connection Pool</h3>
    <div class="section">
        <table>
            <tr><th>Property</th><th>Value</th></tr>
            <tr><td><strong>Database Driver Class Name</strong></td><td><code>org.postgresql.Driver</code></td></tr>
            <tr><td><strong>Database Driver Location(s)</strong></td><td><code>/opt/nifi/nifi-current/lib/jdbc/postgresql-42.7.4.jar</code></td></tr>
            <tr><td><strong>Database Connection URL</strong></td><td><code>{postgres_jdbc}</code></td></tr>
            <tr><td><strong>Database User</strong></td><td><code>{pg_user}</code></td></tr>
            <tr><td><strong>Password</strong></td><td><em>(set in NiFi)</em></td></tr>
        </table>
        
        <h4>Full JDBC URL (copy-paste ready)</h4>
        <div class="token">{postgres_jdbc}</div>
    </div>
    
    <h2>📨 Request Headers (from this request)</h2>
    <div class="section">
        <h3>Snowflake Headers (Sf-*)</h3>
        <table>
            <tr><th>Header</th><th>Value</th></tr>
            {''.join(f'<tr><td>{k}</td><td class="value">{v}</td></tr>' for k, v in sf_headers.items()) if sf_headers else '<tr><td colspan="2" class="warning">No Sf-* headers found. Make sure executeAsCaller: true is set.</td></tr>'}
        </table>
        
        <h3>All Headers</h3>
        <table>
            <tr><th>Header</th><th>Value</th></tr>
            {''.join(f'<tr><td>{k}</td><td class="value">{v}</td></tr>' for k, v in sorted(headers.items()))}
        </table>
    </div>
    
    <h2>❄️ Snowflake Environment Variables</h2>
    <div class="section">
        <table>
            <tr><th>Variable</th><th>Value</th></tr>
            {''.join(f'<tr><td>{k}</td><td class="value">{v}</td></tr>' for k, v in snowflake_vars.items()) if snowflake_vars else '<tr><td colspan="2">No SNOWFLAKE_* variables found</td></tr>'}
        </table>
    </div>
    
    <h2>🔧 NiFi Environment Variables</h2>
    <div class="section">
        <table>
            <tr><th>Variable</th><th>Value</th></tr>
            {''.join(f'<tr><td>{k}</td><td class="value">{v}</td></tr>' for k, v in nifi_vars.items()) if nifi_vars else '<tr><td colspan="2">No NIFI_* variables found</td></tr>'}
        </table>
    </div>
    
    <h2>📋 All Other Environment Variables</h2>
    <div class="section">
        <table>
            <tr><th>Variable</th><th>Value</th></tr>
            {''.join(f'<tr><td>{k}</td><td class="value">{v}</td></tr>' for k, v in other_vars.items())}
        </table>
    </div>
    
    <h2>📁 Token Files Status</h2>
    <div class="section">
        <table>
            <tr><th>File</th><th>Exists</th><th>Size</th></tr>
            <tr>
                <td>{CONTAINER_TOKEN_FILE}</td>
                <td>{'✅' if os.path.exists(CONTAINER_TOKEN_FILE) else '❌'}</td>
                <td>{os.path.getsize(CONTAINER_TOKEN_FILE) if os.path.exists(CONTAINER_TOKEN_FILE) else '-'} bytes</td>
            </tr>
            <tr>
                <td>{TOKEN_FILE}</td>
                <td>{'✅' if os.path.exists(TOKEN_FILE) else '❌'}</td>
                <td>{os.path.getsize(TOKEN_FILE) if os.path.exists(TOKEN_FILE) else '-'} bytes</td>
            </tr>
            <tr>
                <td>{USER_FILE}</td>
                <td>{'✅' if os.path.exists(USER_FILE) else '❌'}</td>
                <td>{os.path.getsize(USER_FILE) if os.path.exists(USER_FILE) else '-'} bytes</td>
            </tr>
            <tr>
                <td>{JDBC_FILE}</td>
                <td>{'✅' if os.path.exists(JDBC_FILE) else '❌'}</td>
                <td>{os.path.getsize(JDBC_FILE) if os.path.exists(JDBC_FILE) else '-'} bytes</td>
            </tr>
        </table>
    </div>
    
    <h2>🔗 Endpoints</h2>
    <div class="section">
        <ul>
            <li><a href="/">/</a> or <a href="/refresh">/refresh</a> - Capture user token from headers</li>
            <li><a href="/debug">/debug</a> - This debug page</li>
            <li><a href="/status">/status</a> - JSON status</li>
            <li><a href="/health">/health</a> - Health check</li>
        </ul>
    </div>
</body>
</html>"""
        
        self.send_html_response(200, html)

def main():
    port = int(os.environ.get('TOKEN_REFRESH_PORT', '8081'))
    server = HTTPServer(('0.0.0.0', port), TokenRefreshHandler)
    print(f"=" * 60)
    print(f"🔍 Token Refresh & Debug Server starting on port {port}")
    print(f"=" * 60)
    print(f"Endpoints:")
    print(f"  GET /        - Debug console (shows all tokens & env vars)")
    print(f"  GET /debug   - Same as above")
    print(f"  GET /refresh - Capture user token from Sf-* headers")
    print(f"  GET /status  - JSON token status")
    print(f"  GET /health  - Health check")
    print(f"")
    print(f"Token Files:")
    print(f"  Container: {CONTAINER_TOKEN_FILE}")
    print(f"  User:      {TOKEN_FILE}")
    print(f"  JDBC URL:  {JDBC_FILE}")
    print(f"=" * 60)
    server.serve_forever()

if __name__ == '__main__':
    main()

