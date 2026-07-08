# Recommended Architecture: Grafana Loki on AWS

## High-Level Architecture

This document describes the **recommended production architecture** using Grafana Loki as the primary log storage, deployed on AWS, serving all log sources described in the requirements.

---

## Full Architecture Diagram

```
┌─────────────────────────────────────────────────────────────────────────────┐
│                              LOG SOURCES                                    │
│                                                                             │
│  ┌─────────────────┐  ┌─────────────────┐  ┌──────────────┐  ┌──────────┐ │
│  │   AWS ECS        │  │    AWS EC2       │  │  Kubernetes  │  │ On-Prem  │ │
│  │                 │  │                 │  │              │  │ Servers  │ │
│  │ App Container ─┐│  │ nginx logs      │  │ Pod logs     │  │ syslog   │ │
│  │ FireLens       ││  │ syslog          │  │ (any ns)     │  │ app logs │ │
│  │ (Fluent Bit    ││  │ app logs        │  │              │  │          │ │
│  │  sidecar)      ││  │                 │  │              │  │          │ │
│  └────────────────┼┘  └───────┬─────────┘  └──────┬───────┘  └────┬─────┘ │
│                   │           │                    │               │       │
│                   │      Fluent Bit           Promtail /       Fluent Bit  │
│                   │       agent               Fluent Bit        agent      │
│                   │       daemon              DaemonSet                    │
└───────────────────┼───────────┼────────────────────┼────────────────┼──────┘
                    │           │                    │                │
                    └───────────┴────────────────────┴────────────────┘
                                               │
                                    ┌──────────▼──────────┐
                                    │  (Optional Buffer)   │
                                    │  Amazon Kinesis      │
                                    │  Data Streams        │
                                    │  OR Kafka (MSK)      │
                                    └──────────┬──────────┘
                                               │
                    ┌──────────────────────────▼──────────────────────────┐
                    │                  Loki Cluster (ECS Fargate)          │
                    │                                                      │
                    │   ┌──────────────┐   ┌─────────────────────────┐   │
                    │   │  Distributor  │   │       Compactor          │   │
                    │   │  (3 replicas) │   │  (background cleanup)   │   │
                    │   └──────┬───────┘   └─────────────────────────┘   │
                    │          │                                           │
                    │   ┌──────▼───────┐   ┌──────────────────────────┐  │
                    │   │   Ingester   │   │       Querier             │  │
                    │   │  (3 replicas)│   │  (scales on demand)      │  │
                    │   └──────────────┘   └──────────────────────────┘  │
                    └─────────────────────────────┬───────────────────────┘
                                                  │
                              ┌───────────────────┼───────────────────┐
                              │                   │                   │
                   ┌──────────▼──────┐  ┌─────────▼──────┐  ┌───────▼──────┐
                   │   S3 Bucket     │  │  DynamoDB       │  │  S3 Archive  │
                   │   (chunks)      │  │  (index)        │  │  (30d+ logs) │
                   │   Standard →    │  │  on-demand      │  │  Glacier     │
                   │   IA after 7d   │  │  billing        │  │  Instant     │
                   └─────────────────┘  └────────────────┘  └──────────────┘
                              │
                   ┌──────────▼──────────────────────────────────────────┐
                   │                   Grafana (ECS Fargate)              │
                   │                                                      │
                   │   • Loki datasource                                  │
                   │   • Explore view (LogQL)                             │
                   │   • Service dashboards                               │
                   │   • Alerting (PagerDuty / Slack integration)         │
                   └──────────────────────────────────────────────────────┘
                              │
                   ┌──────────▼──────────────────────────────────────────┐
                   │                  Developer Access                    │
                   │                                                      │
                   │   Browser: https://grafana.internal.example.com     │
                   │   CLI:     logcli (via VPN or bastion)              │
                   └──────────────────────────────────────────────────────┘
```

---

## Component Details

### 1. AWS ECS — Log Collection

#### FireLens Task Definition Pattern

```json
{
  "family": "my-service",
  "taskRoleArn": "arn:aws:iam::123456789:role/ecs-task-role",
  "containerDefinitions": [
    {
      "name": "log_router",
      "image": "public.ecr.aws/aws-observability/aws-for-fluent-bit:stable",
      "essential": true,
      "firelensConfiguration": {
        "type": "fluentbit",
        "options": {
          "enable-ecs-log-metadata": "true",
          "config-file-type": "s3",
          "config-file-value": "arn:aws:s3:::my-fluentbit-config/fluent-bit.conf"
        }
      },
      "memoryReservation": 50
    },
    {
      "name": "my-application",
      "image": "my-app:v1.2.3",
      "essential": true,
      "logConfiguration": {
        "logDriver": "awsfirelens",
        "options": {
          "Name": "loki",
          "Host": "loki-distributor.internal.example.com",
          "Port": "3100",
          "Labels": "{job=\"ecs\",env=\"production\"}",
          "Label_Keys": "$ecs_cluster,$ecs_task_definition,$container_name",
          "line_format": "json",
          "Retry_Limit": "5"
        }
      }
    }
  ]
}
```

---

### 2. Loki Deployment on ECS Fargate

#### docker-compose equivalent (for reference)

```yaml
# loki-docker-compose.yml
version: "3.8"

services:
  loki-distributor:
    image: grafana/loki:3.x
    command: -target=distributor -config.file=/etc/loki/config.yaml
    ports:
      - "3100:3100"
    volumes:
      - ./loki-config.yaml:/etc/loki/config.yaml
    environment:
      - AWS_REGION=eu-central-1
    deploy:
      replicas: 3
      resources:
        limits: { cpus: "1", memory: "2G" }

  loki-ingester:
    image: grafana/loki:3.x
    command: -target=ingester -config.file=/etc/loki/config.yaml
    volumes:
      - ./loki-config.yaml:/etc/loki/config.yaml
    environment:
      - AWS_REGION=eu-central-1
    deploy:
      replicas: 3
      resources:
        limits: { cpus: "2", memory: "4G" }

  loki-querier:
    image: grafana/loki:3.x
    command: -target=querier -config.file=/etc/loki/config.yaml
    volumes:
      - ./loki-config.yaml:/etc/loki/config.yaml
    deploy:
      replicas: 2
      resources:
        limits: { cpus: "2", memory: "4G" }

  loki-compactor:
    image: grafana/loki:3.x
    command: -target=compactor -config.file=/etc/loki/config.yaml
    volumes:
      - ./loki-config.yaml:/etc/loki/config.yaml
    deploy:
      replicas: 1

  grafana:
    image: grafana/grafana:latest
    ports:
      - "3000:3000"
    environment:
      - GF_AUTH_ANONYMOUS_ENABLED=false
      - GF_SERVER_ROOT_URL=https://grafana.internal.example.com
    volumes:
      - grafana-storage:/var/lib/grafana
      - ./grafana-datasources.yaml:/etc/grafana/provisioning/datasources/loki.yaml
```

#### loki-config.yaml

```yaml
auth_enabled: false

server:
  http_listen_port: 3100
  grpc_listen_port: 9096
  log_level: info

common:
  replication_factor: 3
  ring:
    kvstore:
      store: memberlist

memberlist:
  join_members:
    - loki-distributor:7946
    - loki-ingester:7946

ingester:
  chunk_idle_period: 5m
  chunk_retain_period: 30s
  max_chunk_age: 2h
  chunk_target_size: 1572864   # 1.5 MB
  wal:
    enabled: true
    dir: /loki/wal

schema_config:
  configs:
    - from: "2024-01-01"
      store: tsdb
      object_store: s3
      schema: v13
      index:
        prefix: loki_index_
        period: 24h

storage_config:
  tsdb_shipper:
    active_index_directory: /loki/tsdb-index
    cache_location: /loki/tsdb-cache
  aws:
    region: eu-central-1
    bucketnames: my-loki-chunks
    s3forcepathstyle: false
    sse_encryption: true

compactor:
  working_directory: /loki/compactor
  compaction_interval: 10m
  retention_enabled: true
  retention_delete_delay: 2h
  delete_request_store: s3

limits_config:
  retention_period: 30d
  ingestion_rate_mb: 128
  ingestion_burst_size_mb: 256
  per_stream_rate_limit: 32MB
  per_stream_rate_limit_burst: 64MB
  max_label_names_per_series: 30
  max_streams_per_user: 0
  split_queries_by_interval: 15m
  max_query_parallelism: 32

query_range:
  results_cache:
    cache:
      embedded_cache:
        enabled: true
        max_size_mb: 500
  cache_results: true

ruler:
  storage:
    type: s3
    s3:
      bucketnames: my-loki-ruler
  rule_path: /loki/rules
  alertmanager_url: http://alertmanager:9093
  enable_api: true
```

---

### 3. AWS Infrastructure (IaC outline)

```
VPC (dedicated or shared)
├── Private subnets (3 AZs)
│   ├── ECS Cluster (Fargate)
│   │   ├── Loki Distributor service (3 tasks)
│   │   ├── Loki Ingester service (3 tasks)
│   │   ├── Loki Querier service (2–10 tasks, auto-scaled)
│   │   ├── Loki Compactor service (1 task)
│   │   └── Grafana service (1–2 tasks)
│   └── Internal ALB (for Loki HTTP endpoint)
│
├── S3 Buckets
│   ├── my-loki-chunks          (logs, S3 Standard → IA lifecycle)
│   ├── my-loki-ruler           (alert rules)
│   └── my-fluentbit-config     (Fluent Bit config files)
│
├── DynamoDB (optional, if using boltdb-shipper instead of tsdb)
│
├── IAM Roles
│   ├── ecs-loki-role    (S3: GetObject, PutObject, ListBucket)
│   └── ecs-task-role    (FireLens → S3 config read)
│
└── Route 53 (internal)
    └── loki.internal.example.com → ALB
```

---

### 4. S3 Lifecycle Policy

```json
{
  "Rules": [
    {
      "ID": "loki-chunks-tiering",
      "Filter": { "Prefix": "" },
      "Status": "Enabled",
      "Transitions": [
        {
          "Days": 7,
          "StorageClass": "STANDARD_IA"
        },
        {
          "Days": 30,
          "StorageClass": "GLACIER_IR"
        }
      ],
      "Expiration": {
        "Days": 365
      }
    }
  ]
}
```

---

### 5. Grafana Datasource Provisioning

```yaml
# grafana-datasources.yaml
apiVersion: 1
datasources:
  - name: Loki
    type: loki
    access: proxy
    url: http://loki-querier:3100
    isDefault: true
    jsonData:
      maxLines: 5000
      derivedFields:
        - name: TraceID
          matcherRegex: '"trace_id":"(\w+)"'
          url: 'http://tempo:3200/trace/$${__value.raw}'
          datasourceUid: tempo
```

---

## Security Considerations

| Area | Recommendation |
|---|---|
| Network | Loki in private subnets, no public access |
| Auth | Grafana SSO via Okta/Cognito (SAML/OIDC) |
| S3 | Server-side encryption (SSE-S3 or SSE-KMS) |
| TLS | All internal comms via TLS (ALB + ACM certs) |
| IAM | Least-privilege roles per service |
| Loki multi-tenancy | Enable `auth_enabled: true` for multi-team isolation |
| Log data PII | Fluent Bit filter to mask sensitive fields before shipping |

---

## Alerting

Loki supports ruler-based alerting (similar to Prometheus rules):

```yaml
# loki-alert-rules.yaml
groups:
  - name: error-alerts
    rules:
      - alert: HighErrorRate
        expr: |
          sum(rate({job="ecs"} |= "ERROR" [5m])) by (service) > 10
        for: 2m
        labels:
          severity: warning
        annotations:
          summary: "High error rate on {{ $labels.service }}"
          description: "Service {{ $labels.service }} has >10 errors/sec"

      - alert: ServiceDown
        expr: |
          absent(rate({job="ecs", service="payment-api"}[2m]))
        for: 1m
        labels:
          severity: critical
        annotations:
          summary: "No logs from payment-api — service may be down"
```

---

## Scalability

| Traffic | Loki Setup |
|---|---|
| < 1 TB/day | Single-binary Loki (monolith mode) on 1 ECS task |
| 1–5 TB/day | Distributed mode: 3 ingesters, 2 queriers, 1 distributor |
| 5–20 TB/day | Scale queriers to 5–10, increase ingester RAM |
| > 20 TB/day | Add Kafka buffer (MSK), scale all components independently |

Loki's microservice architecture allows scaling each component independently — this is its key production strength.

