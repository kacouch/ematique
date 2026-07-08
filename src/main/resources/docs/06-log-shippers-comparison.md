# Log Shippers — Comparison & Deep Dive

## Overview

The log shipper is the **agent layer** that runs close to your applications and forwards log data to the central storage. At 5 TB/day, choosing the right shipper matters for performance, resource overhead, and operational simplicity.

---

## Shipper Comparison Matrix

| Feature | **Fluent Bit** | **Fluentd** | **Vector** | **Logstash** | **Promtail** |
|---|---|---|---|---|---|
| Language | C | Ruby | Rust | Java (JVM) | Go |
| Memory footprint | ~5 MB | ~40 MB | ~10 MB | ~300–600 MB | ~30 MB |
| CPU overhead | Very low | Low | Very low | High | Low |
| Throughput | Very high | High | Extremely high | Medium | High |
| AWS FireLens support | ✅ Native | ✅ | ❌ | ❌ | ❌ |
| ECS integration | ✅ Best | ✅ Good | ⚠️ Manual | ⚠️ Manual | ❌ |
| K8s DaemonSet | ✅ | ✅ | ✅ | ⚠️ Heavy | ✅ |
| Loki output plugin | ✅ | ✅ | ✅ | ✅ | ✅ Native |
| Elasticsearch output | ✅ | ✅ | ✅ | ✅ | ⚠️ |
| OpenSearch output | ✅ | ✅ | ✅ | ✅ | ❌ |
| ClickHouse output | ✅ HTTP | ✅ | ✅ | ✅ | ❌ |
| S3 / Kinesis output | ✅ | ✅ | ✅ | ✅ | ❌ |
| Log parsing / filtering | ✅ | ✅ | ✅ (VRL) | ✅ (Grok) | ✅ |
| Config format | INI/YAML | Ruby/YAML | TOML/YAML | Ruby DSL | YAML |
| Hot reload | ✅ | ✅ | ✅ | ❌ | ✅ |
| Backpressure handling | ✅ | ✅ | ✅ | ⚠️ | ✅ |

---

## Fluent Bit — Recommended for This Use Case

### Why Fluent Bit?

1. **AWS FireLens is built on Fluent Bit** — native ECS integration
2. Extremely lightweight (~5 MB RAM) — runs as sidecar in every ECS task without overhead
3. Official Loki output plugin
4. Official Kafka, Kinesis, S3, OpenSearch, HTTP output plugins
5. CNCF graduated project — production-grade, widely supported

### ECS Task Definition with FireLens

```json
{
  "family": "my-service",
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
          "config-file-value": "arn:aws:s3:::my-config-bucket/fluent-bit.conf"
        }
      },
      "memoryReservation": 50,
      "cpu": 64
    },
    {
      "name": "my-app",
      "image": "my-app:latest",
      "logConfiguration": {
        "logDriver": "awsfirelens",
        "options": {
          "Name": "loki",
          "Host": "loki.internal.example.com",
          "Port": "3100",
          "Labels": "{job=\"ecs\",env=\"production\"}",
          "Label_Keys": "$ecs_task_id,$container_name",
          "Auto_Kubernetes_Labels": "off",
          "TLS": "off"
        }
      }
    }
  ]
}
```

### Fluent Bit Config for Multiple Outputs

```ini
[SERVICE]
    Flush         5
    Log_Level     info
    Parsers_File  parsers.conf
    HTTP_Server   On
    HTTP_Listen   0.0.0.0
    HTTP_Port     2020     # health check endpoint

[INPUT]
    Name              forward
    Listen            0.0.0.0
    Port              24224
    Buffer_Chunk_Size 1M
    Buffer_Max_Size   6M

[FILTER]
    Name   record_modifier
    Match  *
    Record cluster ${ECS_CLUSTER}
    Record service ${ECS_SERVICE}

[FILTER]
    Name   grep
    Match  *
    Exclude log health.*check    # drop noisy health check logs

[OUTPUT]
    Name            loki
    Match           *
    Host            loki.internal.example.com
    Port            3100
    Labels          job=ecs,env=production
    Label_Keys      $service,$cluster
    Batch_Wait      1
    Batch_Size      1048576
    Line_Format     json
    Retry_Limit     5

# Optional: also ship to S3 for archival
[OUTPUT]
    Name                         s3
    Match                        *
    bucket                       my-logs-archive
    region                       eu-central-1
    s3_key_format                /logs/%Y/%m/%d/%H/$TAG[1]/%UUID.gz
    total_file_size              100M
    upload_timeout               10m
    compression                  gzip
    s3_key_format_tag_delimiters .-
```

---

## Vector — Best Performance, Most Flexible

Vector uses a **directed acyclic graph (DAG)** model for transformations and has the richest processing language (VRL — Vector Remap Language).

### Key advantages over Fluent Bit
- VRL is more powerful for log transformation than Fluent Bit's Lua/record_modifier
- Better handling of complex multi-step pipelines
- Lower memory overhead per throughput unit
- Built-in internal metrics and health checks

### Example — ECS + multi-destination

```toml
[sources.ecs_docker]
  type = "docker_logs"
  auto_partial_merge = true

[transforms.enrich]
  type = "remap"
  inputs = ["ecs_docker"]
  source = '''
  .service = get_env_var!("ECS_SERVICE_NAME")
  .cluster = get_env_var!("ECS_CLUSTER_NAME")
  .task_id = get_env_var!("ECS_TASK_ID")
  .env = "production"

  # Parse JSON logs if possible
  parsed, err = parse_json(.message)
  if err == null {
    . = merge!(., parsed)
  }

  # Normalize log level
  .level = upcase!(.level ?? "INFO")
  '''

[transforms.filter_health]
  type = "filter"
  inputs = ["enrich"]
  condition = '!includes(["health-check", "/ping", "/healthz"], .path)'

[sinks.loki]
  type = "loki"
  inputs = ["filter_health"]
  endpoint = "http://loki.internal:3100"
  labels.job = "ecs"
  labels.service = "{{ service }}"
  labels.env = "{{ env }}"
  encoding.codec = "json"
  batch.max_bytes = 1048576
  batch.timeout_secs = 5

[sinks.s3_archive]
  type = "aws_s3"
  inputs = ["filter_health"]
  bucket = "my-logs-archive"
  region = "eu-central-1"
  key_prefix = "logs/{{ env }}/{{ service }}/%Y/%m/%d/%H/"
  compression = "gzip"
  encoding.codec = "json"
  batch.max_bytes = 104857600   # 100 MB
  batch.timeout_secs = 300
```

---

## Promtail — Loki-native, Kubernetes-first

Promtail is developed by Grafana and designed specifically for Loki.

### Best for
- Kubernetes environments where you already use Loki
- Simple file-based log scraping with Loki labels
- Teams using Prometheus + Grafana stack

### Limitations
- Only outputs to Loki (no multi-destination)
- Less flexible transformation than Vector/Fluent Bit

### Kubernetes DaemonSet via Helm

```bash
helm repo add grafana https://grafana.github.io/helm-charts
helm upgrade --install promtail grafana/promtail \
  --set config.lokiAddress=http://loki:3100/loki/api/v1/push \
  --set tolerations[0].operator=Exists
```

---

## Recommendation Summary

| Scenario | Best Shipper |
|---|---|
| AWS ECS (primary) | **Fluent Bit via FireLens** |
| AWS EC2 | **Fluent Bit** daemon or **Vector** |
| Kubernetes | **Promtail** (Loki stack) or **Fluent Bit** DaemonSet |
| On-prem servers | **Fluent Bit** or **Vector** |
| Complex log transformation needs | **Vector** |
| Multi-destination (Loki + S3) | **Fluent Bit** or **Vector** |
| Minimal resource footprint | **Fluent Bit** |

---

## FireLens vs Standard awslogs Driver

| Feature | awslogs (CloudWatch) | FireLens (Fluent Bit) |
|---|---|---|
| Destination | CloudWatch only | Any (Loki, S3, Kafka, ES...) |
| Cost | Expensive ($0.50/GB ingest) | Cheap (only backend cost) |
| Cross-service search | ❌ Log groups silo | ✅ Unified |
| Log filtering | ❌ None | ✅ Filter, enrich, transform |
| Resource overhead | None (AWS-managed) | ~5-50 MB RAM per task |
| Custom labels | ❌ Limited | ✅ Rich label support |

> FireLens is a drop-in replacement for `awslogs` with far greater flexibility and lower backend cost.

