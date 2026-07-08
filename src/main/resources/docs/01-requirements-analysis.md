# Logging System Design — Requirements Analysis

## Context

Design a centralized logging system for an AWS environment using an alternative to **CloudWatch Logs**, capable of handling **~5 TB of logs per day** at production scale.

---

## Log Sources

| Source | Priority | Notes |
|---|---|---|
| AWS ECS (Docker containers) | **Primary / Must-have** | Running via FireLens or Fluent Bit sidecar |
| AWS EC2 | High | syslog, nginx access logs, app logs |
| On-premise / non-AWS servers | High | Requires agent-based shipping |
| Kubernetes | Medium | DaemonSet-based log shipping |
| Other (Lambda, etc.) | Low / Nice-to-have | |

---

## Functional Requirements

| ID | Requirement | Priority |
|---|---|---|
| F1 | Collect logs from all listed sources | Must |
| F2 | UI with query language for developers | Must |
| F3 | Time-based search — indexed and fast | Must |
| F4 | Full-text grep-style search | Must (no full-text index needed) |
| F5 | Custom tagging / labeling of log messages | Nice-to-have |
| F6 | CLI access to logs | Nice-to-have |
| F7 | Cross-service log searching | Must (a key CloudWatch pain point) |

---

## Non-Functional Requirements

| ID | Requirement | Notes |
|---|---|---|
| NF1 | Throughput ≥ 5 TB/day | ~60 MB/sec average sustained |
| NF2 | Cost-efficient ingest | Primary driver — ingest in CloudWatch is expensive (~$0.50/GB) |
| NF3 | High availability / fault-tolerant | Production-grade |
| NF4 | Horizontally scalable | Elastic scaling for traffic spikes |
| NF5 | Industry-standard tooling | Widely adopted, good community, documentation |
| NF6 | Simple operational overhead | Small infra team assumption |

---

## CloudWatch Logs Pain Points to Solve

```
❌ Expensive ingest         → ~$0.50/GB ingestion fee adds up quickly at 5TB/day ≈ $750/day
❌ Cross-service search      → CloudWatch Log Groups are isolated silos
❌ Custom labeling           → Limited metadata/tag support on log entries
❌ Query capability          → CloudWatch Insights is limited and slow
```

### CloudWatch Cost at 5 TB/day
```
5 TB/day × $0.50/GB × 30 days = 5000 GB × $0.50 × 30 = ~$75,000/month (ingest only)
```
> Storage and query costs on top. This is the core cost problem.

---

## Key Design Principles

1. **Decouple collection from storage** — use a dedicated shipper/agent layer
2. **Use cheap object storage (S3)** as the primary persistence tier
3. **Index only metadata and timestamps**, not full log text
4. **Centralized aggregation** — all sources feed into one pipeline
5. **Columnar or label-based querying** — fast time-range and label queries without full-text index

---

## Volume Estimation

```
5 TB/day
= 5,000 GB/day
= ~208 GB/hour
= ~3.5 GB/minute
= ~58 MB/second (average)

Peak assumption (3× average): ~175 MB/second
```

This requires a pipeline that can buffer and batch-write efficiently. A message queue (e.g., Kafka or Kinesis) in front of the storage layer helps absorb spikes.

---

## High-Level Architecture Sketch

```
┌──────────────────────────────────────────────────────────────┐
│                        LOG SOURCES                           │
│  ECS containers │ EC2 instances │ K8s pods │ On-prem servers │
└────────┬────────┴───────┬───────┴────┬─────┴────────┬────────┘
         │                │            │               │
     FireLens/        Fluent Bit   Fluent Bit      Fluent Bit
     Fluent Bit       agent        DaemonSet       agent
         │                │            │               │
         └────────────────┴────────────┴───────────────┘
                                  │
                         ┌────────▼────────┐
                         │   Aggregation   │
                         │  (optional MQ   │
                         │  Kinesis/Kafka) │
                         └────────┬────────┘
                                  │
                    ┌─────────────▼─────────────┐
                    │   Storage + Query Engine   │
                    │  (Loki / OpenSearch /       │
                    │   ClickHouse / Athena)     │
                    └─────────────┬─────────────┘
                                  │
                    ┌─────────────▼─────────────┐
                    │      UI / CLI              │
                    │  (Grafana / Kibana /        │
                    │   OpenSearch Dashboards /  │
                    │   logcli / awscli)         │
                    └───────────────────────────┘
```

---

## Evaluation Criteria for Solution Selection

| Criterion | Weight |
|---|---|
| Ingest cost | ⭐⭐⭐⭐⭐ |
| Storage cost at 5 TB/day | ⭐⭐⭐⭐⭐ |
| Cross-service querying | ⭐⭐⭐⭐ |
| Scalability | ⭐⭐⭐⭐ |
| Query language / UI quality | ⭐⭐⭐ |
| Operational complexity | ⭐⭐⭐ |
| CLI support | ⭐⭐ |
| Custom labeling | ⭐⭐ |

---

## Summary

The ideal solution must:
- Ingest cheaply (minimize per-byte costs)
- Store efficiently (S3 or equivalent)
- Query by time fast (indexed timestamps / partitioning)
- Search by grep across all sources (no FTS index needed)
- Provide a developer-friendly UI
- Support all major log sources via a **single shipper agent** (Fluent Bit is the top choice)

