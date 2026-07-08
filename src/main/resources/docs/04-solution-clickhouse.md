# Solution 3: ClickHouse — High-Performance Columnar Log Storage

## What is ClickHouse?

[ClickHouse](https://clickhouse.com/) is an open-source **columnar OLAP database** originally developed by Yandex. It is exceptionally fast for analytical queries on large datasets, including log data. It's not purpose-built for logs but excels at time-series analytics, making it a powerful alternative.

> Used at scale by Cloudflare, Uber, Criteo, ByteDance (TikTok) for logging and analytics.

---

## Why ClickHouse for Logs?

| Requirement | ClickHouse Answer |
|---|---|
| Cheap ingest | ✅ Columnar storage with aggressive compression (~10:1 ratio on log text) |
| Storage cost | ✅ Very high compression; can tier to S3 |
| Time-based indexing | ✅ Primary key is typically timestamp; sparse index for fast range scans |
| Grep-style search | ✅ `LIKE`, `match()`, `positionCaseInsensitive()`, full-text via `tokenbf_v1` index |
| Cross-service search | ✅ Single table with service/job columns |
| Custom labeling | ✅ Flexible schema with Map columns or materialized columns |
| UI | ⚠️ Needs external UI: Grafana datasource plugin, or HouseWatch, or custom |
| CLI | ✅ `clickhouse-client` |
| Scalability | ✅ ClickHouse Cluster with sharding/replication |

---

## Architecture

```
┌──────────────────────────────────────────────────────────┐
│                    LOG SOURCES                           │
│  ECS (FireLens)  │  EC2        │  K8s       │ On-prem   │
└──────┬───────────┴──────┬──────┴──────┬──────┴──┬────────┘
       │                  │             │          │
  Fluent Bit          Fluent Bit    Fluent Bit  Fluent Bit
  (HTTP output)       agent         DaemonSet   agent
       │                  │             │          │
       └──────────────────┴─────────────┴──────────┘
                                │
                   ┌────────────▼──────────────┐
                   │   Kafka / Kinesis          │ ← recommended buffer at 5TB/day
                   │   (message queue)         │
                   └────────────┬──────────────┘
                                │
                   ┌────────────▼──────────────┐
                   │   ClickHouse Cluster       │
                   │   (sharded + replicated)  │
                   │   ┌────────────────────┐  │
                   │   │  MergeTree Engine   │  │
                   │   │  ORDER BY timestamp │  │
                   │   └────────────────────┘  │
                   └────────────┬──────────────┘
                                │
                   ┌────────────▼──────────────┐
                   │  Grafana + ClickHouse      │
                   │  datasource plugin /       │
                   │  clickhouse-client CLI     │
                   └───────────────────────────┘
```

---

## Log Table Schema

```sql
CREATE TABLE logs
(
    timestamp       DateTime64(3, 'UTC'),
    service         LowCardinality(String),
    environment     LowCardinality(String),
    host            String,
    level           LowCardinality(String),   -- INFO, WARN, ERROR
    message         String,
    trace_id        String,
    labels          Map(String, String),      -- custom key-value labels

    -- Materialized columns for fast filtering
    log_date        Date MATERIALIZED toDate(timestamp),
    log_hour        UInt8 MATERIALIZED toHour(timestamp)
)
ENGINE = MergeTree()
PARTITION BY toYYYYMM(timestamp)
ORDER BY (service, timestamp)
TTL timestamp + INTERVAL 90 DAY DELETE
SETTINGS index_granularity = 8192;
```

### Optional: Full-Text Search Index

```sql
-- Add bloom filter index for message grep
ALTER TABLE logs ADD INDEX idx_message message TYPE tokenbf_v1(8192, 3, 0) GRANULARITY 4;
```

---

## Ingestion

### Option A: Fluent Bit → Kafka → ClickHouse Kafka Engine

```sql
-- Kafka Engine table (reads from Kafka topic)
CREATE TABLE logs_queue
(
    timestamp DateTime64(3, 'UTC'),
    service   String,
    level     String,
    message   String
)
ENGINE = Kafka
SETTINGS
    kafka_broker_list = 'kafka:9092',
    kafka_topic_list = 'app-logs',
    kafka_group_name = 'clickhouse-consumer',
    kafka_format = 'JSONEachRow';

-- Materialized view to move data from queue to main table
CREATE MATERIALIZED VIEW logs_mv TO logs AS
SELECT * FROM logs_queue;
```

### Option B: Fluent Bit → HTTP → ClickHouse HTTP Interface

```ini
# Fluent Bit output
[OUTPUT]
    Name    http
    Match   *
    Host    clickhouse.internal
    Port    8123
    URI     /?query=INSERT+INTO+logs+FORMAT+JSONEachRow
    Format  json_lines
    Header  X-ClickHouse-User default
    Header  X-ClickHouse-Key secret
```

---

## Querying

### Time Range Query (fast — primary key)
```sql
SELECT timestamp, service, level, message
FROM logs
WHERE timestamp BETWEEN '2026-03-23 10:00:00' AND '2026-03-23 11:00:00'
  AND service = 'payment-api'
ORDER BY timestamp DESC
LIMIT 1000;
```

### Grep-style Search
```sql
SELECT timestamp, service, message
FROM logs
WHERE timestamp >= now() - INTERVAL 1 HOUR
  AND message LIKE '%NullPointerException%'
ORDER BY timestamp DESC;
```

### Cross-Service Error Count
```sql
SELECT service, count() as errors
FROM logs
WHERE level = 'ERROR'
  AND timestamp >= now() - INTERVAL 24 HOUR
GROUP BY service
ORDER BY errors DESC;
```

### Label / Custom Tag Query
```sql
SELECT timestamp, message
FROM logs
WHERE labels['request_id'] = 'abc-123'
  AND timestamp >= now() - INTERVAL 1 HOUR;
```

---

## Compression & Storage Estimate

ClickHouse uses LZ4 / ZSTD compression on columnar data:

```
Raw log data:    5 TB/day
Compression:     ~10:1 typical for log text
Stored:          ~500 GB/day on disk
Monthly:         ~15 TB stored

S3-tiered storage via s3disk:  ~$350/month
Local SSD (hot tier):          ~$500/month for NVMe instances
```

---

## ClickHouse Cloud / Self-hosted Cost at 5 TB/day

| Option | Cost |
|---|---|
| Self-hosted (EC2, r7g.2xlarge × 3) | ~$1,200/month |
| EBS/NVMe storage (hot tier) | ~$300/month |
| S3 cold tier | ~$350/month |
| Kafka cluster (MSK) | ~$400/month |
| **Self-hosted total** | **~$2,200–3,000/month** |
| ClickHouse Cloud (managed) | ~$3,000–5,000/month |

---

## Grafana Integration

```yaml
# Grafana datasource config
datasources:
  - name: ClickHouse
    type: grafana-clickhouse-datasource
    url: http://clickhouse:8123
    jsonData:
      defaultDatabase: default
      port: 9000
      username: default
      tlsSkipVerify: true
```

Then use SQL queries directly in Grafana panels.

---

## CLI — clickhouse-client

```bash
# Interactive query
clickhouse-client --host clickhouse.internal --query \
  "SELECT timestamp, service, message FROM logs
   WHERE timestamp >= now() - INTERVAL 1 HOUR
   AND level = 'ERROR'
   LIMIT 100
   FORMAT Pretty"

# Tail-like behavior (poll with sleep)
watch -n5 "clickhouse-client --query \
  \"SELECT timestamp, message FROM logs
    WHERE timestamp >= now() - INTERVAL 5 MINUTE
    ORDER BY timestamp DESC LIMIT 50 FORMAT Pretty\""
```

---

## Pros & Cons

### ✅ Pros
- **Extremely fast queries** — columnar storage, vectorized execution
- **Best compression** among all options (~10:1), lowest storage cost
- SQL query language — familiar to developers and analysts
- Powerful aggregations, histograms, statistical functions
- Optional full-text index (bloom filter)
- Can handle petabytes; used by Cloudflare at massive scale
- S3-tiered storage (s3disk)
- Active development, growing ecosystem

### ❌ Cons
- **Not purpose-built for logs** — requires schema design effort
- No built-in log UI (must use Grafana plugin or build custom)
- No native label-based stream concept (unlike Loki)
- Operational complexity for cluster setup (ZooKeeper/ClickHouse Keeper for replication)
- Less plug-and-play than Loki or OpenSearch for log use cases
- Kafka/Kinesis buffer strongly recommended at 5 TB/day

---

## Verdict

ClickHouse is an excellent choice if:
- You have SQL expertise in your team
- You want the **best query performance** and **lowest storage cost**
- You need complex analytics beyond simple log viewing (aggregations, statistics)
- You're willing to invest in schema design and operational setup

It's the **most cost-effective option** for storage but requires more initial setup than Loki.

