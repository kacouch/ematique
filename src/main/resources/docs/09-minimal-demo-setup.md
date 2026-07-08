# Minimal Working Demo — Local Setup Guide

## Goal

Set up a **fully functional local logging stack** using Docker Compose that demonstrates:
- Log collection from multiple sources (simulated Docker containers)
- Loki as the storage backend
- Grafana as the UI with LogQL queries
- Fluent Bit as the log shipper
- `logcli` for CLI access

This is what would be demonstrated at the **on-site interview (Phase 2)**.

---

## Prerequisites

```bash
# Required tools
docker --version    # Docker 24+
docker compose version  # Docker Compose v2

# Optional for CLI demo
brew install grafana/grafana/logcli
```

---

## Project Structure

```
demo-logging/
├── docker-compose.yml
├── loki/
│   └── loki-config.yaml
├── fluent-bit/
│   ├── fluent-bit.conf
│   └── parsers.conf
├── grafana/
│   ├── provisioning/
│   │   ├── datasources/
│   │   │   └── loki.yaml
│   │   └── dashboards/
│   │       ├── dashboard.yaml
│   │       └── logs-overview.json
└── apps/
    ├── Dockerfile.app1
    └── Dockerfile.app2
```

---

## docker-compose.yml

```yaml
version: "3.8"

networks:
  logging:
    driver: bridge

volumes:
  grafana-data:
  loki-data:

services:

  # ─── LOKI ─────────────────────────────────────────────────────────────────
  loki:
    image: grafana/loki:3.4.1
    container_name: loki
    ports:
      - "3100:3100"
    command: -config.file=/etc/loki/config.yaml
    volumes:
      - ./loki/loki-config.yaml:/etc/loki/config.yaml
      - loki-data:/loki
    networks:
      - logging
    healthcheck:
      test: ["CMD-SHELL", "wget -q --spider http://localhost:3100/ready || exit 1"]
      interval: 10s
      timeout: 5s
      retries: 5

  # ─── GRAFANA ──────────────────────────────────────────────────────────────
  grafana:
    image: grafana/grafana:11.4.0
    container_name: grafana
    ports:
      - "3000:3000"
    environment:
      - GF_AUTH_ANONYMOUS_ENABLED=true
      - GF_AUTH_ANONYMOUS_ORG_ROLE=Admin
      - GF_AUTH_DISABLE_LOGIN_FORM=true
    volumes:
      - grafana-data:/var/lib/grafana
      - ./grafana/provisioning:/etc/grafana/provisioning
    networks:
      - logging
    depends_on:
      loki:
        condition: service_healthy

  # ─── FLUENT BIT (log shipper) ─────────────────────────────────────────────
  fluent-bit:
    image: fluent/fluent-bit:3.2
    container_name: fluent-bit
    volumes:
      - ./fluent-bit/fluent-bit.conf:/fluent-bit/etc/fluent-bit.conf
      - ./fluent-bit/parsers.conf:/fluent-bit/etc/parsers.conf
      - /var/lib/docker/containers:/var/lib/docker/containers:ro
      - /var/run/docker.sock:/var/run/docker.sock:ro
    networks:
      - logging
    depends_on:
      loki:
        condition: service_healthy

  # ─── SAMPLE APP 1 (payment-api simulation) ────────────────────────────────
  payment-api:
    image: mingrammer/flog:0.4.3    # fake log generator
    container_name: payment-api
    command: ["-f", "json", "-l", "-d", "0.5s", "-t", "log"]
    labels:
      logging: "true"
      service: "payment-api"
      env: "demo"
    networks:
      - logging

  # ─── SAMPLE APP 2 (user-service simulation) ───────────────────────────────
  user-service:
    image: mingrammer/flog:0.4.3
    container_name: user-service
    command: ["-f", "apache_combined", "-l", "-d", "1s", "-t", "log"]
    labels:
      logging: "true"
      service: "user-service"
      env: "demo"
    networks:
      - logging

  # ─── SAMPLE APP 3 (custom app with mixed log levels) ─────────────────────
  backend-service:
    image: ubuntu:22.04
    container_name: backend-service
    labels:
      logging: "true"
      service: "backend-service"
      env: "demo"
    networks:
      - logging
    command: >
      bash -c "
        while true; do
          LEVELS=(INFO INFO INFO INFO WARN ERROR DEBUG)
          LEVEL=$${LEVELS[$$RANDOM % $${#LEVELS[@]}]}
          MSGS=(
            'Processing request id=$$RANDOM'
            'DB query completed in $$((RANDOM % 200))ms'
            'Cache miss for key=session_$$RANDOM'
            'Payment processed successfully amount=$$((RANDOM % 1000))'
            'Timeout connecting to downstream service'
            'NullPointerException in PaymentProcessor.java:42'
            'User login successful user_id=$$RANDOM'
          )
          MSG=$${MSGS[$$RANDOM % $${#MSGS[@]}]}
          echo \"{\\\"timestamp\\\":\\\"$$(date -u +%Y-%m-%dT%H:%M:%S.%3NZ)\\\",\\\"level\\\":\\\"$$LEVEL\\\",\\\"service\\\":\\\"backend-service\\\",\\\"message\\\":\\\"$$MSG\\\"}\"
          sleep 0.3
        done
      "
```

---

## loki/loki-config.yaml

```yaml
auth_enabled: false

server:
  http_listen_port: 3100
  grpc_listen_port: 9096
  log_level: warn

common:
  instance_addr: 127.0.0.1
  path_prefix: /loki
  storage:
    filesystem:
      chunks_directory: /loki/chunks
      rules_directory: /loki/rules
  replication_factor: 1
  ring:
    kvstore:
      store: inmemory

schema_config:
  configs:
    - from: "2024-01-01"
      store: tsdb
      object_store: filesystem
      schema: v13
      index:
        prefix: index_
        period: 24h

limits_config:
  retention_period: 72h
  ingestion_rate_mb: 32
  ingestion_burst_size_mb: 64
  max_streams_per_user: 0
  reject_old_samples: true
  reject_old_samples_max_age: 168h

compactor:
  working_directory: /loki/retention
  compaction_interval: 10m
  retention_enabled: true
  retention_delete_delay: 2h
  delete_request_store: filesystem

query_range:
  results_cache:
    cache:
      embedded_cache:
        enabled: true
        max_size_mb: 100
```

---

## fluent-bit/fluent-bit.conf

```ini
[SERVICE]
    Flush         3
    Daemon        Off
    Log_Level     warn
    Parsers_File  parsers.conf
    HTTP_Server   On
    HTTP_Listen   0.0.0.0
    HTTP_Port     2020

# Read all Docker container logs
[INPUT]
    Name              tail
    Tag               docker.*
    Path              /var/lib/docker/containers/*/*.log
    Parser            docker
    DB                /tmp/docker-logs.db
    Mem_Buf_Limit     50MB
    Skip_Long_Lines   On
    Refresh_Interval  5

# Extract container metadata from Docker
[FILTER]
    Name         docker_metadata
    Match        docker.*

# Add service label from Docker label (if set)
[FILTER]
    Name    record_modifier
    Match   docker.*
    Record  source docker

# Keep only containers with label logging=true
[FILTER]
    Name    grep
    Match   docker.*
    Regex   container_labels.logging true

# Drop health check noise
[FILTER]
    Name    grep
    Match   docker.*
    Exclude log .*health.*check.*

# Forward to Loki
[OUTPUT]
    Name            loki
    Match           docker.*
    Host            loki
    Port            3100
    Labels          {job="docker", source="demo"}
    Label_Keys      $container_labels.service,$container_labels.env,$container_name
    Remove_Keys     container_labels,source
    Line_Format     json
    Retry_Limit     5
    Batch_Wait      1
    Batch_Size      1048576
```

---

## fluent-bit/parsers.conf

```ini
[PARSER]
    Name        docker
    Format      json
    Time_Key    time
    Time_Format %Y-%m-%dT%H:%M:%S.%L
    Time_Keep   On
    Decode_Field_As escaped_utf8 log

[PARSER]
    Name        nginx_access
    Format      regex
    Regex       ^(?<remote>[^ ]*) (?<host>[^ ]*) (?<user>[^ ]*) \[(?<time>[^\]]*)\] "(?<method>\S+)(?: +(?<path>[^\"]*?)(?: +\S*)?)?" (?<status>[^ ]*) (?<size>[^ ]*)
    Time_Key    time
    Time_Format %d/%b/%Y:%H:%M:%S %z
```

---

## grafana/provisioning/datasources/loki.yaml

```yaml
apiVersion: 1
datasources:
  - name: Loki
    type: loki
    access: proxy
    url: http://loki:3100
    isDefault: true
    jsonData:
      maxLines: 1000
```

---

## grafana/provisioning/dashboards/dashboard.yaml

```yaml
apiVersion: 1
providers:
  - name: default
    orgId: 1
    folder: ""
    type: file
    disableDeletion: false
    updateIntervalSeconds: 10
    options:
      path: /etc/grafana/provisioning/dashboards
```

---

## Running the Demo

```bash
# 1. Clone / create the project
mkdir demo-logging && cd demo-logging
# (create all files as above)

# 2. Start the stack
docker compose up -d

# 3. Verify all services are up
docker compose ps

# 4. Open Grafana
open http://localhost:3000

# 5. Navigate to Explore → Loki datasource
```

---

## Demo Queries to Show at Interview

```bash
# ── In Grafana Explore (LogQL) ──────────────────────────────────────────────

# 1. All logs from all services
{job="docker"}

# 2. Logs from a specific service
{service="payment-api"}

# 3. Cross-service ERROR search (key selling point vs CloudWatch)
{job="docker"} |= "ERROR"

# 4. Grep for specific pattern
{job="docker"} |= "NullPointerException"

# 5. Regex filter
{job="docker"} |~ "timeout|connection refused"

# 6. Filter + JSON parsing
{service="backend-service"} | json | level="ERROR"

# 7. Time-series: error rate per service over time
sum by (service) (
  rate({job="docker"} |= "ERROR" [1m])
)

# 8. Exclude noise
{job="docker"} != "health-check" |= "ERROR"
```

```bash
# ── CLI (logcli) ─────────────────────────────────────────────────────────────

export LOKI_ADDR=http://localhost:3100

# List available label values
logcli labels service

# Query with time range
logcli query '{job="docker"}' --since=15m --limit=100

# Live tail
logcli query '{job="docker"}' --tail

# Search for errors
logcli query '{job="docker"} |= "ERROR"' --since=1h

# Pretty output
logcli query '{service="backend-service"}' --since=5m --output=jsonl | jq .
```

---

## Teardown

```bash
docker compose down -v    # stop all containers and remove volumes
```

---

## Phase 2 Interview Checklist

| Item | Status |
|---|---|
| Docker Compose stack starts cleanly | ✅ |
| Multiple app containers generating logs | ✅ |
| Fluent Bit collecting Docker logs | ✅ |
| Logs visible in Grafana Explore | ✅ |
| LogQL cross-service query demo | ✅ |
| Grep/filter query demo | ✅ |
| Time-series rate query demo | ✅ |
| logcli CLI demo | ✅ |
| Live tail demo | ✅ |
| Explanation of how ECS FireLens replaces this in production | ✅ |

---

## Extending for Production (talking points)

When presenting the demo, explain how each local component maps to production:

| Demo (local) | Production (AWS) |
|---|---|
| Fluent Bit reading Docker socket | AWS FireLens (Fluent Bit sidecar per ECS task) |
| Loki in single container | Loki distributed mode on ECS Fargate (3+ AZs) |
| Local filesystem storage | S3 bucket for chunks + DynamoDB for index |
| Grafana on localhost | Grafana on ECS Fargate behind ALB + SSO |
| logcli on localhost | logcli via VPN → internal ALB endpoint |
| No auth | Grafana SSO + Loki multi-tenancy |
| Single node | Horizontally scaled microservices |

