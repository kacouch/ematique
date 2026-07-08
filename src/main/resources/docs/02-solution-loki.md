# Solution 1: Grafana Loki — **Recommended**

## What is Loki?

[Grafana Loki](https://grafana.com/oss/loki/) is a horizontally scalable, highly available, multi-tenant log aggregation system inspired by Prometheus. It is designed to be **very cost-effective** because it does **not** full-text index log content — it only indexes **metadata labels** (just like Prometheus metrics).

> "Loki is like Prometheus, but for logs."

---

## Why Loki Fits This Problem

| Requirement | Loki Answer |
|---|---|
| Cheap ingest | ✅ No full-text indexing → minimal compute cost |
| Storage cost | ✅ Uses S3 (or compatible) as primary backend — cents per GB |
| Cross-service search | ✅ Unified label-based query across all log streams |
| Time-based indexing | ✅ Time is the primary index, logs stored in chunks by time |
| Grep-style search | ✅ LogQL supports `|= "pattern"` filter expressions |
| Custom labeling | ✅ Native label system |
| CLI | ✅ `logcli` — official CLI tool |
| UI / Query language | ✅ Grafana + LogQL |
| ECS support | ✅ Via AWS FireLens + Fluent Bit |
| K8s support | ✅ Promtail / Fluent Bit DaemonSet |
| EC2 / On-prem support | ✅ Promtail or Fluent Bit agent |
| Scalability | ✅ Horizontally scalable microservice architecture |

---

## Architecture

```
┌────────────────────────────────────────────────────────────┐
│                       LOG SOURCES                          │
│  ECS          │  EC2 / On-prem │  Kubernetes               │
│  (FireLens /  │  (Fluent Bit   │  (Promtail or             │
│   Fluent Bit  │   agent)       │   Fluent Bit DaemonSet)   │
│   sidecar)    │                │                           │
└──────┬────────┴────────┬───────┴────────────┬──────────────┘
       │                 │                    │
       └─────────────────┴────────────────────┘
                                │
                    ┌───────────▼────────────┐
                    │   Loki Distributor     │ ← HTTP/gRPC push endpoint
                    │   (load balancer tier) │
                    └───────────┬────────────┘
                                │
                    ┌───────────▼────────────┐
                    │   Loki Ingester        │ ← in-memory write buffer
                    │   (stateful)           │
                    └───────────┬────────────┘
                         ┌──────┴──────┐
                         │             │
              ┌──────────▼──┐    ┌─────▼────────┐
              │  Index Store │    │  Chunk Store │
              │  (DynamoDB  │    │  (S3 Bucket) │
              │  or BoltDB  │    │              │
              │  or tsdb)   │    │              │
              └─────────────┘    └──────────────┘
                         │             │
              ┌──────────▼─────────────▼────────┐
              │         Loki Querier             │ ← handles LogQL queries
              └──────────────┬──────────────────┘
                             │
              ┌──────────────▼──────────────────┐
              │    Grafana (UI) / logcli (CLI)   │
              └─────────────────────────────────┘
```

---

## Components

### 1. Log Shippers

#### AWS ECS — AWS FireLens (Fluent Bit)
```json
// ECS Task Definition — FireLens configuration
{
  "firelensConfiguration": {
    "type": "fluentbit",
    "options": {
      "enable-ecs-log-metadata": "true"
    }
  }
}
```
FireLens injects a Fluent Bit sidecar automatically into each ECS task. Logs from all containers in the task are forwarded.

Fluent Bit output plugin for Loki:
```ini
[OUTPUT]
    Name            loki
    Match           *
    Host            loki.internal.example.com
    Port            3100
    Labels          job=ecs,cluster=${AWS_CLUSTER},service=${AWS_SERVICE}
    Label_Keys      $container_name,$task_id
    Auto_Kubernetes_Labels off
```

#### AWS EC2 / On-prem — Fluent Bit agent
```ini
[SERVICE]
    Flush    5
    Daemon   Off

[INPUT]
    Name    tail
    Path    /var/log/nginx/access.log
    Tag     nginx.access

[INPUT]
    Name    systemd
    Tag     host.syslog

[OUTPUT]
    Name    loki
    Match   *
    Host    loki.internal.example.com
    Port    3100
    Labels  job=ec2,host=${HOSTNAME},env=production
```

#### Kubernetes — Promtail DaemonSet
```yaml
# values.yaml for Promtail Helm chart
config:
  clients:
    - url: http://loki:3100/loki/api/v1/push
  scrape_configs:
    - job_name: kubernetes-pods
      kubernetes_sd_configs:
        - role: pod
      pipeline_stages:
        - docker: {}
      relabel_configs:
        - source_labels: [__meta_kubernetes_pod_label_app]
          target_label: app
        - source_labels: [__meta_kubernetes_namespace]
          target_label: namespace
```

---

### 2. Loki Server — Deployment Options

#### Option A: Self-hosted on ECS/EC2 (most cost-control)
- Deploy Loki as Docker container on ECS Fargate or EC2
- Use S3 as chunk storage, DynamoDB for index (or TSDB index for simpler setup)
- Helm chart available for Kubernetes deployment

#### Option B: Grafana Cloud Loki (managed)
- Fully managed SaaS
- Free tier: 50 GB/month
- Paid tier: ~$0.50/GB ingested (comparable to CloudWatch but with better features)
- Good for smaller teams, removes operational burden

#### Option C: Loki on Kubernetes (most flexible)
```bash
helm repo add grafana https://grafana.github.io/helm-charts
helm install loki grafana/loki-distributed \
  --set loki.storage.type=s3 \
  --set loki.storage.s3.bucketnames=my-loki-chunks \
  --set loki.storage.s3.region=eu-central-1
```

---

### 3. Storage Backend

**S3 is the key cost saver:**

```
S3 Standard:          ~$0.023/GB/month
S3 Intelligent-Tiering: ~$0.023/GB (hot) → auto-transitions to $0.004/GB (archive)
S3 Glacier:           ~$0.004/GB/month

At 5TB/day for 30 days = 150TB
S3 Standard cost: 150,000 GB × $0.023 = ~$3,450/month (vs CloudWatch $75,000+)
```

> 💡 Use S3 Lifecycle policies to move older logs to cheaper tiers automatically.

---

### 4. Query Layer — LogQL

LogQL is Loki's query language, similar to PromQL with log-specific extensions.

#### Log Stream Selector (label query)
```logql
{job="ecs", service="payment-api", env="production"}
```

#### Line Filter (grep-style)
```logql
{job="ecs"} |= "ERROR"
{job="ecs"} |= "NullPointerException"
{job="ecs"} != "health-check"
{job="ecs"} |~ "timeout|connection refused"
```

#### Time-range query (fast — indexed)
```logql
# Last 15 minutes
{job="ecs"} [15m]

# Specific time range in Grafana or logcli
--from="2026-03-23T10:00:00Z" --to="2026-03-23T11:00:00Z"
```

#### Cross-service query
```logql
{env="production"} |= "ERROR" | json | line_format "{{.service}} {{.message}}"
```

#### Metric query (count errors over time)
```logql
rate({job="ecs"} |= "ERROR" [5m])
```

---

### 5. Grafana UI

- Add Loki as a data source in Grafana
- Use **Explore** view for ad-hoc log queries
- Build dashboards mixing Loki logs + Prometheus metrics
- Correlate logs with traces (if using Tempo)

---

### 6. CLI — logcli

```bash
# Install
brew install logcli   # or download binary from GitHub releases

# Query
logcli query '{job="ecs",service="payment-api"}' \
  --from="2026-03-23T10:00:00Z" \
  --to="2026-03-23T11:00:00Z" \
  --limit=1000

# Tail live logs
logcli query '{job="ecs"}' --tail

# Search for pattern
logcli query '{job="ecs"} |= "ERROR"' --since=1h
```

---

## Loki Configuration Example

```yaml
# loki-config.yaml
auth_enabled: false

server:
  http_listen_port: 3100

ingester:
  lifecycler:
    ring:
      kvstore:
        store: memberlist
      replication_factor: 3
  chunk_idle_period: 5m
  chunk_retain_period: 30s

schema_config:
  configs:
    - from: 2024-01-01
      store: tsdb
      object_store: s3
      schema: v13
      index:
        prefix: index_
        period: 24h

storage_config:
  tsdb_shipper:
    active_index_directory: /loki/index
    cache_location: /loki/index_cache
  aws:
    s3: s3://eu-central-1/my-loki-chunks
    s3forcepathstyle: false

compactor:
  working_directory: /loki/compactor
  compaction_interval: 10m
  retention_enabled: true
  retention_delete_delay: 2h

limits_config:
  retention_period: 30d
  ingestion_rate_mb: 64
  ingestion_burst_size_mb: 128
  max_streams_per_user: 0   # unlimited

ruler:
  storage:
    type: local
```

---

## Cost Estimate at 5 TB/day

| Component | Cost |
|---|---|
| S3 storage (150TB/month) | ~$3,450/month |
| S3 PUT requests (ingest) | ~$200/month |
| DynamoDB (index, if used) | ~$50–100/month |
| EC2/ECS for Loki servers | ~$300–800/month (depends on instance type) |
| Fluent Bit agents | Near zero (lightweight) |
| **Total estimate** | **~$4,000–5,000/month** |

vs. CloudWatch Logs ingest alone: **~$75,000/month**

> **~15× cheaper** than CloudWatch for the same volume.

---

## Pros & Cons

### ✅ Pros
- Extremely cost-effective (S3 backend, no full-text index)
- Native label-based cross-service search
- LogQL is powerful and Prometheus-like
- Native Grafana integration (same team)
- `logcli` for CLI access
- FireLens makes ECS integration seamless
- Active open-source community (CNCF project)
- Supports multi-tenancy

### ❌ Cons
- No full-text search index (intentional trade-off — grep is slower on large time windows)
- Label cardinality must be controlled (don't use high-cardinality values like user_id as labels)
- Self-hosted requires operational knowledge (but Helm charts + managed option exist)
- Not as mature as Elasticsearch for complex queries

---

## Verdict

**Loki is the top recommendation** for this use case. It directly targets the CloudWatch pain points: cheap ingest via S3 storage, label-based cross-service querying, and excellent developer tooling via Grafana + logcli.

