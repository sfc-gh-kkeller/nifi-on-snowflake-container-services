FROM apache/nifi:2.6.0

# Switch to root to install dependencies
USER root

# Install PostgreSQL JDBC driver and Snowflake JDBC driver
RUN mkdir -p /opt/nifi/nifi-current/lib/jdbc

# Download PostgreSQL JDBC Driver (Latest as of Nov 2024: 42.7.4)
RUN curl -L https://jdbc.postgresql.org/download/postgresql-42.7.4.jar \
    -o /opt/nifi/nifi-current/lib/jdbc/postgresql-42.7.4.jar

# Download Snowflake JDBC Driver (Latest as of Nov 2024: 3.19.1)
RUN curl -L https://repo1.maven.org/maven2/net/snowflake/snowflake-jdbc/3.19.1/snowflake-jdbc-3.19.1.jar \
    -o /opt/nifi/nifi-current/lib/jdbc/snowflake-jdbc-3.19.1.jar

# Make JDBC drivers available on NiFi's main classpath
RUN cp /opt/nifi/nifi-current/lib/jdbc/postgresql-42.7.4.jar /opt/nifi/nifi-current/lib/ && \
    cp /opt/nifi/nifi-current/lib/jdbc/snowflake-jdbc-3.19.1.jar /opt/nifi/nifi-current/lib/

# Runtime dependencies for bootstrap scripts, SSH tunnel, NAR patching, and entrypoint wrapper
# Note: Python packages are managed by pixi, not apt
RUN apt-get update && apt-get install -y --no-install-recommends \
        openssh-client \
        autossh \
        unzip \
        zip \
        gosu \
        # Debugging tools
        vim \
        nano \
        curl \
        wget \
        iputils-ping \
        dnsutils \
        net-tools \
        netcat-openbsd \
        tcpdump \
        procps \
        htop \
        less \
        jq \
    && rm -rf /var/lib/apt/lists/*

# Install ttyd for web terminal access (https://tsl0922.github.io/ttyd/)
RUN curl -L https://github.com/tsl0922/ttyd/releases/download/1.7.7/ttyd.x86_64 \
    -o /usr/local/bin/ttyd && \
    chmod +x /usr/local/bin/ttyd

# Install pixi package manager (conda-forge) for easy package installation
RUN curl -fsSL https://pixi.sh/install.sh | bash && \
    ln -s /root/.pixi/bin/pixi /usr/local/bin/pixi

# Apply custom patch to fix :80 port issue (NIFI-PORT-FIX)
COPY scripts/pixi.toml /opt/nifi/scripts/pixi.toml
RUN cd /opt/nifi/scripts && pixi install

COPY nifi-web-servlet-shared-2.6.0.jar /tmp/patched-jar.jar
RUN cd /opt/nifi/nifi-current/lib && \
    unzip -q nifi-framework-nar-2.6.0.nar -d /tmp/nar-extract && \
    cp /tmp/patched-jar.jar /tmp/nar-extract/META-INF/bundled-dependencies/nifi-web-servlet-shared-2.6.0.jar && \
    cd /tmp/nar-extract && \
    zip -qr /opt/nifi/nifi-current/lib/nifi-framework-nar-2.6.0.nar . && \
    cd /opt/nifi/nifi-current/lib && \
    rm -rf /tmp/nar-extract /tmp/patched-jar.jar && \
    chown nifi:nifi nifi-framework-nar-2.6.0.nar

RUN chown -R nifi:nifi /opt/nifi/nifi-current/lib/jdbc

# Override NiFi start script to support HTTP-only deployments
COPY scripts/start.sh /opt/nifi/scripts/start.sh
COPY scripts/bootstrap-flow.sh /opt/nifi/scripts/bootstrap-flow.sh
COPY scripts/apply-flow.py /opt/nifi/scripts/apply-flow.py
COPY scripts/start-ssh-tunnel.sh /opt/nifi/scripts/start-ssh-tunnel.sh
COPY scripts/nifi-entrypoint-wrapper.sh /opt/nifi/scripts/nifi-entrypoint-wrapper.sh
COPY scripts/token-refresh-server.py /opt/nifi/scripts/token-refresh-server.py
COPY scripts/restart-services.sh /opt/nifi/scripts/restart-services.sh
COPY scripts/token-refresh-daemon.sh /opt/nifi/scripts/token-refresh-daemon.sh
RUN chmod +x /opt/nifi/scripts/start.sh /opt/nifi/scripts/bootstrap-flow.sh /opt/nifi/scripts/apply-flow.py /opt/nifi/scripts/start-ssh-tunnel.sh /opt/nifi/scripts/nifi-entrypoint-wrapper.sh /opt/nifi/scripts/token-refresh-server.py /opt/nifi/scripts/restart-services.sh /opt/nifi/scripts/token-refresh-daemon.sh && \
    ln -s /opt/nifi/scripts/restart-services.sh /usr/local/bin/restart-services

RUN mkdir -p /opt/nifi/assets
COPY nifi-flow.json /opt/nifi/assets/nifi-flow.json

# Configure NiFi for HTTP only (Snowflake handles TLS at ingress)
# Important: Leave proxy.host empty to allow auto-detection from Host header
# CRITICAL: Configure CSP to allow Snowflake's ingress URL patterns
RUN sed -i \
    -e 's|^nifi.web.http.host=.*|nifi.web.http.host=0.0.0.0|' \
    -e 's|^nifi.web.http.port=.*|nifi.web.http.port=8080|' \
    -e 's|^nifi.web.https.host=.*|nifi.web.https.host=|' \
    -e 's|^nifi.web.https.port=.*|nifi.web.https.port=|' \
    -e 's|^nifi.web.proxy.host=.*|nifi.web.proxy.host=|' \
    -e 's|^nifi.web.should.send.server.version=.*|nifi.web.should.send.server.version=false|' \
    /opt/nifi/nifi-current/conf/nifi.properties

# Configure CSP to allow connections with explicit ports
# Snowflake ingress causes NiFi to generate URLs with :80
# We need a permissive CSP that allows same-origin with any port
RUN echo "" >> /opt/nifi/nifi-current/conf/nifi.properties && \
    echo "# Custom CSP for Snowflake Container Services" >> /opt/nifi/nifi-current/conf/nifi.properties && \
    echo "nifi.security.content.security.policy=frame-ancestors 'self'; default-src 'self'; script-src 'self' 'unsafe-inline' 'unsafe-eval'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; font-src 'self'; connect-src *;" >> /opt/nifi/nifi-current/conf/nifi.properties

# Fix for Snowflake JDBC driver with Apache Arrow on Java 17+
# The Arrow library needs access to internal Java APIs for memory management
# Without this, you get: UnsafeAllocationManager ExceptionInInitializerError
RUN echo "" >> /opt/nifi/nifi-current/conf/bootstrap.conf && \
    echo "# Snowflake JDBC / Apache Arrow compatibility (Java 17+)" >> /opt/nifi/nifi-current/conf/bootstrap.conf && \
    echo "java.arg.arrow1=--add-opens=java.base/java.nio=ALL-UNNAMED" >> /opt/nifi/nifi-current/conf/bootstrap.conf && \
    echo "java.arg.arrow2=--add-opens=java.base/sun.nio.ch=ALL-UNNAMED" >> /opt/nifi/nifi-current/conf/bootstrap.conf && \
    echo "java.arg.arrow3=--add-opens=java.base/java.lang=ALL-UNNAMED" >> /opt/nifi/nifi-current/conf/bootstrap.conf && \
    echo "java.arg.arrow4=--add-opens=java.base/java.lang.invoke=ALL-UNNAMED" >> /opt/nifi/nifi-current/conf/bootstrap.conf

# Expose HTTP ports for NiFi, token debug, web terminal, and Snowflake tester
EXPOSE 8080
EXPOSE 8081
EXPOSE 7681
EXPOSE 8082

# Set environment variables for HTTP only
ENV NIFI_WEB_HTTP_PORT=8080
ENV NIFI_WEB_HTTP_HOST=0.0.0.0

WORKDIR /opt/nifi/nifi-current

# Use custom entrypoint wrapper that reads OAuth token at startup
# The wrapper script:
# 1. Reads /snowflake/session/token (provided by Snowflake Container Services)
# 2. Exports SNOWFLAKE_JDBC_URL with OAuth token for connection pool
# 3. Starts NiFi
ENTRYPOINT ["/opt/nifi/scripts/nifi-entrypoint-wrapper.sh"]


