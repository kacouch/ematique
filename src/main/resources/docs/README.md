# Logging System Design — AWS Alternative to CloudWatch Logs

## Assignment Summary

Design a centralized, cost-effective logging system for AWS that collects logs from ECS, EC2, Kubernetes, and on-prem servers, capable of handling **~5 TB/day**, with developer-accessible UI and CLI — without using CloudWatch Logs.

---

## Document Index

| # | File | Description |
|---|---|---|
| 01 | [Requirements Analysis](./01-requirements-analysis.md) | Full breakdown of functional/non-functional requirements, volume estimation, CloudWatch cost analysis |
| 02 | [Solution: Grafana Loki](./02-solution-loki.md) | **Recommended** — detailed Loki architecture, config, LogQL examples, cost estimate |
| 03 | [Solution: ELK / OpenSearch](./03-solution-elk-opensearch.md) | ELK Stack and AWS OpenSearch Service — full-text search alternative |
| 04 | [Solution: ClickHouse](./04-solution-clickhouse.md) | Columnar DB approach — cheapest storage, SQL queries |
| 05 | [Solution: Vector + S3 + Athena](./05-solution-vector-s3-athena.md) | Serverless AWS-native approach — cheapest overall, batch queries |
| 06 | [Log Shippers Comparison](./06-log-shippers-comparison.md) | Fluent Bit vs Fluentd vs Vector vs Logstash vs Promtail |
| 07 | [Comparison Matrix](./07-comparison-matrix.md) | Side-by-side comparison, scoring, decision tree |
| 08 | [Recommended Architecture](./08-recommended-architecture.md) | Full AWS production architecture with Loki, IaC, security, alerting |
| 09 | [Minimal Demo Setup](./09-minimal-demo-setup.md) | Docker Compose setup for Phase 2 on-site demo |
| 10 | [Interview Q&A](./10-interview-discussion-points.md) | Expected questions with detailed answers |

---

## TL;DR — Recommended Stack

```
┌─────────────────────────────────────────────────────┐
│                                                     │
│   Shipper:   Fluent Bit  (AWS FireLens for ECS)    │
│   Storage:   Grafana Loki  →  S3 (chunks)          │
│   UI:        Grafana  (LogQL query language)       │
│   CLI:       logcli                                 │
│   Archive:   S3 + Athena  (cold tier, 30d+)        │
│                                                     │
└─────────────────────────────────────────────────────┘
```

---

## Cost at a Glance

| Solution | Monthly Cost | vs CloudWatch |
|---|---|---|
| **CloudWatch Logs** (current) | **~$75,000+/month** | baseline |
| Grafana Loki (recommended) | ~$4,000–5,000/month | **~15× cheaper** |
| ClickHouse | ~$2,200–3,000/month | ~22× cheaper |
| Vector + S3 + Athena | ~$1,500–2,500/month | ~30× cheaper |

---

## Quick Start (Phase 2 Demo)

```bash
cd demo-logging/
docker compose up -d
open http://localhost:3000   # Grafana UI
logcli query '{job="docker"}' --tail --addr=http://localhost:3100
```

See [09-minimal-demo-setup.md](./09-minimal-demo-setup.md) for full setup instructions.

