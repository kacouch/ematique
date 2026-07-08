# Solution 2: ELK Stack / OpenSearch

## Overview

Two closely related solutions:
- **ELK Stack** = Elasticsearch + Logstash + Kibana (by Elastic)
- **OpenSearch** = AWS-maintained open-source fork of Elasticsearch + OpenSearch Dashboards

Both provide full-text indexing and powerful query capabilities. They are the **industry standard** for log analytics but come at a **significantly higher cost** than Loki.

---

## ELK Stack (Elastic)

### Components

| Component | Role |
|---|---|
| **Elasticsearch** | Storage + indexing + search engine |
| **Logstash** | Log processing pipeline (heavier, JVM-based) |
| **Kibana** | UI / dashboards |
| **Beats / Fluent Bit** | Lightweight log shippers |
| **Elastic Agent** | Unified agent (replaces Beats) |

### Architecture

```
┌──────────────────────────────────────────────────────────┐
│                     LOG SOURCES                          │
│  ECS (FireLens)  │  EC2         │  K8s          │ On-prem │
└──────┬───────────┴──────┬───────┴───────┬────────┴────┬───┘
       │                  │               │             │
  Fluent Bit /       Fluent Bit /    Fluent Bit /  Elastic Agent /
  Elastic Agent      Filebeat        Filebeat      Fluent Bit
       │                  │               │             │
       └──────────────────┴───────────────┴─────────────┘
                                  │
                    ┌─────────────▼──────────────┐
                    │   Logstash / Ingest Node    │ ← parsing, enrichment
                    │   (optional)                │
                    └─────────────┬──────────────┘
                                  │
                    ┌─────────────▼──────────────┐
                    │     Elasticsearch Cluster   │
                    │  (Hot / Warm / Cold tiers)  │
                    └─────────────┬──────────────┘
                                  │
                    ┌─────────────▼──────────────┐
                    │         Kibana              │
                    └────────────────────────────┘
```

### Query Language: KQL / Lucene / ES|QL

```
# KQL (Kibana Query Language)
service: "payment-api" and level: "ERROR"
message: "timeout" and @timestamp >= "2026-03-23"

# Lucene
level:ERROR AND service:payment-api
message:"connection refused"

# ES|QL (new, SQL-like)
FROM logs-*
| WHERE level == "ERROR" AND service == "payment-api"
| STATS count = COUNT(*) BY service
| SORT count DESC
```

### Index Lifecycle Management (ILM)

```json
{
  "policy": {
    "phases": {
      "hot": {
        "actions": {
          "rollover": { "max_age": "1d", "max_size": "50gb" }
        }
      },
      "warm": {
        "min_age": "7d",
        "actions": { "shrink": { "number_of_shards": 1 } }
      },
      "cold": {
        "min_age": "30d",
        "actions": { "freeze": {} }
      },
      "delete": {
        "min_age": "90d",
        "actions": { "delete": {} }
      }
    }
  }
}
```

### Cost at 5 TB/day (Self-hosted)

| Component | Cost |
|---|---|
| EC2 (hot tier, r6g.2xlarge × 3) | ~$1,500/month |
| EC2 (warm tier) | ~$600/month |
| EBS storage (hot) | ~$1,000/month |
| S3 (cold/frozen tier) | ~$500/month |
| Logstash nodes | ~$400/month |
| **Total** | **~$4,000–6,000/month** |

> Note: Elastic Cloud (managed) would be ~$15,000–$25,000/month at this scale.

---

## OpenSearch (AWS Managed)

### Why OpenSearch over Elasticsearch?

- AWS forked Elasticsearch at version 7.10 (before Elastic changed license)
- **OpenSearch Service** is fully managed by AWS (no cluster management)
- Deep AWS integration: VPC, IAM, KMS, CloudTrail
- Compatible with most Elasticsearch clients and tools
- OpenSearch Dashboards ≈ Kibana equivalent

### Architecture with OpenSearch Service

```
┌──────────────────────────────────────────────────────┐
│                   LOG SOURCES                        │
│  ECS (FireLens)  │  EC2        │  K8s       │ On-prem│
└──────┬───────────┴──────┬──────┴──────┬──────┴──┬────┘
       │                  │             │          │
  Fluent Bit          Fluent Bit    Fluent Bit  Fluent Bit
       │                  │             │          │
       └──────────────────┴─────────────┴──────────┘
                                │
                   ┌────────────▼──────────────┐
                   │  Amazon Kinesis Data       │ ← optional buffer
                   │  Firehose                 │
                   └────────────┬──────────────┘
                                │
                   ┌────────────▼──────────────┐
                   │  Amazon OpenSearch Service │
                   │  (managed cluster)        │
                   └────────────┬──────────────┘
                                │
                   ┌────────────▼──────────────┐
                   │  OpenSearch Dashboards     │
                   └───────────────────────────┘
```

### Fluent Bit → OpenSearch configuration

```ini
[OUTPUT]
    Name            opensearch
    Match           *
    Host            search-my-domain.eu-central-1.es.amazonaws.com
    Port            443
    TLS             On
    AWS_Auth        On
    AWS_Region      eu-central-1
    Index           logs-%Y.%m.%d
    Type            _doc
    Logstash_Format On
    Logstash_Prefix logs
```

### Cost at 5 TB/day (OpenSearch Service)

| Component | Estimate |
|---|---|
| OpenSearch instances (r6g.2xlarge × 3 data nodes) | ~$2,000/month |
| UltraWarm storage (S3-backed warm tier) | ~$500/month |
| Cold storage (S3) | ~$350/month |
| Kinesis Firehose (optional) | ~$250/month |
| **Total** | **~$3,000–4,500/month** |

---

## Key Differences: ELK vs OpenSearch vs Loki

| Feature | ELK (Self-hosted) | OpenSearch Service | Grafana Loki |
|---|---|---|---|
| Full-text index | ✅ Yes | ✅ Yes | ❌ No (by design) |
| Storage backend | EBS (expensive) | EBS + UltraWarm (S3) | S3 only |
| Index overhead | High | High | Very low |
| Ingest cost | Medium | Medium | Very Low |
| Query speed | Very fast | Very fast | Fast for time-range, slower for grep |
| Query language | KQL / ES|QL / Lucene | DQL / SQL | LogQL |
| AWS integration | Manual | Native | Manual (S3) |
| Managed option | Elastic Cloud | AWS OpenSearch Service | Grafana Cloud |
| Operational load | High | Low | Medium |
| Label/tag support | ✅ Rich | ✅ Rich | ✅ Native |
| CLI | `curl` / `jq` | `awscurl` | `logcli` |

---

## When to Choose ELK / OpenSearch over Loki

Choose ELK/OpenSearch if:
- You need **full-text search** with ranking and relevance
- Your team is already familiar with Elasticsearch/Kibana
- You need **structured log analytics** beyond time-series (aggregations, histograms, etc.)
- You want native **AWS integration** (OpenSearch Service with IAM, VPC, KMS)
- You have the operational budget for the higher running cost

Choose Loki if:
- **Cost is the primary driver** (5TB/day is expensive at ELK scale)
- You already use Grafana / Prometheus
- Grep-style search is sufficient
- You want to minimize index storage overhead

---

## ELK Stack — Pros & Cons

### ✅ Pros
- Most mature and feature-rich log platform
- Full-text search with Lucene engine
- Excellent Kibana UI with rich visualizations
- ES|QL (new SQL-like language)
- Kibana Alerts and Machine Learning (anomaly detection)
- Huge ecosystem and community

### ❌ Cons
- **Expensive at scale** — indexing 5 TB/day requires significant EBS/compute
- Operationally complex (cluster management, shard tuning, ILM)
- Elasticsearch license changed (BSL) in 2021 — hence the OpenSearch fork

---

## OpenSearch — Pros & Cons

### ✅ Pros
- Fully managed by AWS (no cluster ops)
- Native AWS IAM, VPC, KMS integration
- UltraWarm (S3-backed) reduces storage cost vs pure EBS
- Open-source (Apache 2.0)
- OpenSearch Dashboards familiar to Kibana users

### ❌ Cons
- Still more expensive than Loki at 5 TB/day
- Slightly behind Elasticsearch in features
- Full-text indexing overhead still applies
- AWS lock-in if using managed service

