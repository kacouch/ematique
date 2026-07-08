# AWS logging homework skeleton

Pracovní skeleton pro návrh logovací platformy postavené na **Grafana Loki + Grafana + S3**.

## Co je v repozitáři
- `SOLUTION.md` – detailní návrh řešení v češtině
- `docker-compose.yml` – lokální demo stack
- `config/` – konfigurace Loki, Promtail, Fluent Bit a Grafany
- `demo-app/` – jednoduchá aplikace generující JSON logy
- `infra/` – Terraform outline pro AWS

## Rychlý start
```bash
docker compose up --build
```

Po startu:
- Grafana: http://localhost:3000
- login: `admin`
- heslo: `admin`
- Loki API: http://localhost:3100

## Lokální architektura
```text
demo-app -> sdílený log soubor -> Promtail -> Loki -> Grafana
```

Lokální demo používá `config/loki-config.local.yaml`, protože produkční `config/loki-config.yaml` je připravená pro S3 backend v AWS.

## Jak demo funguje
- `demo-app` generuje strukturované JSON logy.
- Logy se zapisují na stdout i do sdíleného volume.
- `promtail` čte soubory z `/var/log/demo-app/*.log`.
- `loki` ukládá data lokálně.
- `grafana` má předem připravený datasource i jednoduchý dashboard.

## Základní LogQL cheat sheet
```logql
{job="demo-app"}
{service="demo-app", env="demo"} |= "error"
{service="demo-app"} | json | level="ERROR"
{service="demo-app"} | json | latency_ms > 800
{service="demo-app"} | json | status >= 500
```

## CLI bonus
Pokud máte nainstalované `logcli`, lze číst logy i z příkazové řádky:
```bash
logcli --addr=http://localhost:3100 query '{service="demo-app"}' --limit=20
```

## Nasazení do AWS
1. Upravit proměnné v `infra/variables.tf` nebo přes `terraform.tfvars`.
2. Zkontrolovat `config/loki-config.yaml` a doplnit hodnoty pro bucket / region.
3. Inicializovat Terraform:
   ```bash
   terraform -chdir=infra init
   terraform -chdir=infra plan
   ```
4. Pro ECS workloady použít FireLens s konfigurací z `config/fluent-bit.conf`.
5. Pro EC2 / bare metal použít `config/promtail-config.yaml`.

## Poznámka k produkci
Tento skeleton je záměrně rozdělen na:
- **lokální funkční demo**,
- **AWS outline pro diskusi**.

Pro objemy nad 5 TB/den doporučuji Loki v **distributed mode** na **EKS** nebo **ECS on EC2**, nikoliv dlouhodobě na Fargate.
