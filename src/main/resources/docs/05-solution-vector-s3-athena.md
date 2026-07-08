# Solution 4: Vector + S3 + Athena — Serverless AWS-Native Approach

## Overview

A fully serverless, AWS-native log pipeline using:
- **Vector** — high-performance log shipper and router (Rust-based)
- **Amazon S3** — durable, cheap object storage for raw logs
- **Amazon Athena** — serverless SQL query engine on S3 (pay-per-query)
- **Apache Parquet** — columnar file format for efficient storage and querying
- **AWS Glue** — schema catalog for Athena

This approach has **no running servers** (beyond log shippers), making it extremely operationally simple and very cheap for storage. It trades query latency for cost.

---

## Architecture

```
┌──────────────────────────────────────────────────────────┐
│                    LOG SOURCES                           │
│  ECS (FireLens)  │  EC2        │  K8s       │ On-prem   │
└──────┬───────────┴──────┬──────┴──────┬──────┴──┬────────┘
       │                  │             │          │
  Vector sidecar      Vector agent  Vector       Vector agent
  / Fluent Bit        (daemon)      DaemonSet    (daemon)
       │                  │             │          │
       └──────────────────┴─────────────┴──────────┘
                                │
                   ┌────────────▼──────────────┐
                   │   Amazon Kinesis Data      │ ← optional buffer
                   │   Firehose                │    (batching + delivery)
                   └────────────┬──────────────┘
                                │
                   ┌────────────▼──────────────┐
                   │   Amazon S3               │
                   │   Parquet files           │
                   │   Partitioned by:         │
                   │   year/month/day/hour/     │
                   │   service                 │
                   └────────────┬──────────────┘
                                │
                   ┌────────────▼──────────────┐
                   │   AWS Glue Catalog         │ ← schema registry
                   └────────────┬──────────────┘
                                │
                   ┌────────────▼──────────────┐
                   │   Amazon Athena           │ ← SQL queries
                   └────────────┬──────────────┘
                                │
                   ┌────────────▼──────────────┐
                   │  Grafana (Athena plugin)  │
                   │  / AWS Console             │
                   │  / awscli                 │
                   └───────────────────────────┘
```

---

## Vector Configuration

Vector is written in Rust and is one of the fastest log shippers available (~10× faster than Logstash).

### ECS — Vector as FireLens custom router

```toml
# vector.toml

[sources.ecs_logs]
  type = "docker_logs"
  docker_host = "/var/run/docker.sock"

[transforms.parse_json]
  type = "remap"
  inputs = ["ecs_logs"]
  source = '''
  . = parse_json!(.message) ?? .
  .timestamp = parse_timestamp!(.timestamp ?? now(), format: "%+")
  .service = get_env_var!("ECS_SERVICE_NAME")
  .cluster = get_env_var!("ECS_CLUSTER_NAME")
  '''

[sinks.s3_output]
  type = "aws_s3"
  inputs = ["parse_json"]
  region = "eu-central-1"
  bucket = "my-logs-bucket"
  key_prefix = "logs/year={{ strftime(\"%Y\", .timestamp) }}/month={{ strftime(\"%m\", .timestamp) }}/day={{ strftime(\"%d\", .timestamp) }}/service={{ .service }}/"
  compression = "gzip"
  encoding.codec = "json"
  batch.max_bytes = 10485760   # 10 MB
  batch.timeout_secs = 60
```

### EC2 / On-prem — Vector daemon

```toml
[sources.file_logs]
  type = "file"
  include = ["/var/log/nginx/access.log", "/var/log/app/*.log"]
  read_from = "end"

[sources.journald]
  type = "journald"
  include_units = ["nginx.service", "my-app.service"]

[transforms.add_metadata]
  type = "remap"
  inputs = ["file_logs", "journald"]
  source = '''
  .host = get_hostname!()
  .env = "production"
  '''

[sinks.kinesis_firehose]
  type = "aws_kinesis_firehose"
  inputs = ["add_metadata"]
  region = "eu-central-1"
  stream_name = "log-delivery-stream"
  encoding.codec = "json"
```

---

## S3 Structure (Hive-partitioned)

```
s3://my-logs-bucket/
└── logs/
    ├── year=2026/
    │   ├── month=03/
    │   │   ├── day=23/
    │   │   │   ├── hour=10/
    │   │   │   │   ├── service=payment-api/
    │   │   │   │   │   └── 2026-03-23-10-00-abc123.parquet.gz
    │   │   │   │   └── service=user-service/
    │   │   │   │       └── 2026-03-23-10-00-def456.parquet.gz
```

---

## Kinesis Firehose Configuration

```json
{
  "DeliveryStreamName": "log-delivery-stream",
  "S3DestinationConfiguration": {
    "BucketARN": "arn:aws:s3:::my-logs-bucket",
    "Prefix": "logs/year=!{timestamp:yyyy}/month=!{timestamp:MM}/day=!{timestamp:dd}/hour=!{timestamp:HH}/",
    "ErrorOutputPrefix": "errors/",
    "BufferingHints": {
      "SizeInMBs": 128,
      "IntervalInSeconds": 300
    },
    "CompressionFormat": "GZIP",
    "DataFormatConversionConfiguration": {
      "Enabled": true,
      "InputFormatConfiguration": {
        "Deserializer": { "OpenXJsonSerDe": {} }
      },
      "OutputFormatConfiguration": {
        "Serializer": {
          "ParquetSerDe": {
            "Compression": "SNAPPY",
            "EnableDictionaryCompression": true
          }
        }
      },
      "SchemaConfiguration": {
        "DatabaseName": "logs_db",
        "TableName": "logs",
        "RoleARN": "arn:aws:iam::123456789:role/firehose-role"
      }
    }
  }
}
```

---

## Athena Table Definition

```sql
CREATE EXTERNAL TABLE logs (
    timestamp   TIMESTAMP,
    service     STRING,
    environment STRING,
    host        STRING,
    level       STRING,
    message     STRING,
    trace_id    STRING
)
PARTITIONED BY (
    year  STRING,
    month STRING,
    day   STRING,
    hour  STRING
)
STORED AS PARQUET
LOCATION 's3://my-logs-bucket/logs/'
TBLPROPERTIES ('parquet.compression'='SNAPPY');

-- Add partitions (auto-discovery via MSCK or Glue Crawler)
MSCK REPAIR TABLE logs;
```

---

## Athena Queries

### Time-range query
```sql
SELECT timestamp, service, level, message
FROM logs
WHERE year='2026' AND month='03' AND day='23' AND hour='10'
  AND service = 'payment-api'
ORDER BY timestamp DESC
LIMIT 1000;
```

### Grep-style search
```sql
SELECT timestamp, service, message
FROM logs
WHERE year='2026' AND month='03' AND day='23'
  AND message LIKE '%NullPointerException%';
```

### Cross-service errors
```sql
SELECT service, COUNT(*) as error_count
FROM logs
WHERE year='2026' AND month='03' AND day='23'
  AND level = 'ERROR'
GROUP BY service
ORDER BY error_count DESC;
```

---

## Cost at 5 TB/day

| Component | Cost |
|---|---|
| S3 storage (150TB/month, Parquet compressed ~500GB/day) | ~$3,450/month raw → ~$350/month (Parquet + S3 IA) |
| Kinesis Firehose (5TB/day × 30) | ~$750/month |
| Athena queries (~100 TB scanned/month) | ~$500/month ($5/TB scanned, with Parquet partitioning much less) |
| Glue Crawler | ~$50/month |
| Vector agents (EC2 t3.small) | ~$20/agent/month |
| **Total** | **~$1,500–2,500/month** |

> This is potentially the **cheapest solution** at scale, especially with Parquet + partitioning dramatically reducing Athena scan costs.

---

## Grafana Integration

```yaml
# Athena datasource plugin (grafana-athena-datasource)
datasources:
  - name: Athena-Logs
    type: grafana-athena-datasource
    jsonData:
      defaultRegion: eu-central-1
      catalog: AwsDataCatalog
      database: logs_db
      workgroup: primary
```

---

## CLI Access

```bash
# Using AWS CLI
aws athena start-query-execution \
  --query-string "SELECT timestamp, service, message FROM logs
                  WHERE year='2026' AND month='03' AND day='23'
                  AND level='ERROR' LIMIT 100" \
  --result-configuration OutputLocation=s3://my-query-results/ \
  --work-group primary

# Get results
aws athena get-query-results --query-execution-id <execution-id>

# Or use aws-cli-athena wrapper
athenacli -r eu-central-1 -d logs_db
```

---

## Pros & Cons

### ✅ Pros
- **Lowest possible cost** — pay only for storage and queries run
- No servers to manage (fully serverless for storage + query)
- S3 is infinitely scalable
- Parquet compression gives excellent storage efficiency
- Native AWS service — IAM, VPC, encryption all built-in
- Athena scales automatically to any query size
- Can query historical data spanning years cheaply

### ❌ Cons
- **No real-time query** — Athena queries can take seconds to minutes
- **No built-in log streaming UI** — Grafana integration is basic
- No live tail/follow capability
- Query latency makes it unsuitable for real-time alerting
- Athena cost can spike with unpartitioned queries or poor schema design
- Not ideal for interactive developer log browsing (latency too high)

---

## Verdict

Best as a **secondary cold/archive tier** rather than primary log platform:
- Use Loki/ClickHouse for hot (recent) logs (fast UI queries)
- Archive to S3 + Athena for historical analysis and compliance
- Very attractive for cost-conscious teams that mostly do batch analysis

Can work as the **sole solution** for teams comfortable with SQL and batch queries over real-time browsing.

