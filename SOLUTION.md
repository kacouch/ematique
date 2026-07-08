# Návrh logovací platformy pro AWS bez CloudWatch Logs

## Executive summary / doporučené řešení

Doporučuji postavit centrální logovací platformu na **Grafana Loki + Grafana + objektové úložiště Amazon S3**.
Pro sběr logů z AWS ECS použít **AWS FireLens s Fluent Bit**, pro EC2 / bare metal **Promtail** a pro Kubernetes **Promtail DaemonSet** (alternativně Grafana Alloy, pokud by firma chtěla časem sjednotit telemetry stack).

Toto řešení nejlépe odpovídá zadání, protože:
- je výrazně levnější než CloudWatch Logs při objemu ~5 TB/den,
- zvládá multi-tenant a multi-service vyhledávání nad společným storem,
- neindexuje celý text logu, ale pouze metadata / labely a čas, což snižuje cenu,
- poskytuje **UI v Grafaně**, **dotazovací jazyk LogQL** i **CLI přes `logcli`**,
- je to běžný industry standard pro vysoký objem aplikačních logů,
- dobře sedí na ECS, kde je hlavním sběrným mechanismem FireLens.

Pro **produkci nad 5 TB/den** doporučuji **Loki v distributed režimu** nad **EKS nebo ECS on EC2**. Pro **MVP / interview demo** lze nasadit zjednodušenou variantu na **ECS Fargate**.

---

## Požadavky a návrhové principy

### Funkční požadavky
- sběr logů z **AWS ECS** (hlavní use-case),
- sběr logů z **EC2** (syslog, nginx access/error log),
- sběr logů ze serverů mimo AWS,
- sběr logů z Kubernetes,
- čtení logů přes **webové UI**,
- dotazování pomocí jazyka podobného dnešním standardům,
- bonusově **CLI přístup**,
- rychlé filtrování podle času,
- možnost vyhledávání napříč službami.

### Nefunkční požadavky
- škálování na **> 5 TB logů denně**,
- nižší cena než CloudWatch Logs,
- vysoká dostupnost,
- bezpečný přenos a uložení dat,
- jednoduché tagování / labelování,
- provozně realistické řešení postavené na běžných technologiích.

### Důležitý návrhový princip
Protože zadání výslovně říká, že **není nutné fulltextově indexovat text logu**, je výhodné zvolit technologii, která indexuje pouze:
- čas,
- stream / tenant,
- nízkokardinalitní labely (služba, prostředí, cluster, namespace, host, region apod.).

Právě tady Loki ekonomicky vyhrává nad Elasticsearch/OpenSearch třídou řešení.

---

## Porovnání variant

> Odhady jsou orientační pro **5 TB/den ingestu = cca 150 TB/měsíc vstupních dat**. Reálná cena závisí na retenci, kompresi, typu workloadu, počtu query, HA režimu a rezervacích/commitmentech.

| Varianta | Výhody | Nevýhody | Odhad ceny při 5 TB/den | Verdikt |
|---|---|---|---:|---|
| **Grafana Loki + S3 + Grafana** | Velmi nízká cena za storage, indexuje jen metadata a čas, nativní LogQL, výborné pro kontejnery, multi-service search přes labely | Nutnost hlídat cardinality labelů, slabší fulltext než Elasticsearch, provoz clusteru je vlastní odpovědnost | **~ 6 000–15 000 USD / měsíc** | **Doporučeno** |
| **OpenSearch / Elasticsearch** | Silné fulltext vyhledávání, bohatý ekosystém, známá technologie | Vysoká cena storage + indexů, náročnější sizing, drahé při 5 TB/den pokud není nutný fulltext index | ~ 25 000–60 000 USD / měsíc | Technicky možné, ekonomicky slabší |
| **ClickHouse + Vector / Fluent Bit + Grafana** | Velmi rychlé analytické dotazy, dobrá komprese, levnější než OpenSearch | Vyšší komplexita návrhu, méně standardní log UX než Loki, více vlastního řešení | ~ 10 000–25 000 USD / měsíc | Silná alternativa pro data-heavy týmy |
| **Datadog Logs** | Skvělý UX, managed služba, minimum provozu | Typicky velmi drahé při vysokém ingestu, vendor lock-in | **často > 150 000 USD / měsíc** | Nevhodné kvůli ceně |
| **CloudWatch Logs** | Native AWS, minimální setup, dobrá integrace s IAM | Drahý ingest, horší cross-service search, méně flexibilní labelování | **jen ingest ~ 75 000 USD / měsíc** + storage/query | Zadání chce lepší alternativu |
| **Splunk** | Enterprise standard, silné vyhledávání a governance | Extrémně drahé pro tento objem, provozně i licenčně těžké | velmi vysoké, často násobky Loki | Nedává smysl pro tento use-case |

### Shrnutí porovnání
- Pokud bych potřeboval **fulltextové indexování každého log řádku**, šel bych spíše do OpenSearch.
- Pokud je priorita **cena, škálovatelnost a časově orientované log searching**, je **Loki** přirozená volba.
- Zadání přímo nahrává Loki architektuře: levný ingest, rychlý time-range search, labely, UI i CLI.

---

## Doporučené řešení: Grafana Loki + Grafana + S3

### Proč právě Loki
1. **Levnější ingest než CloudWatch Logs**  
   Loki ukládá komprimované chunk soubory do objektového storage a neudržuje drahý fulltext index.

2. **Rychlé vyhledávání podle času**  
   Loki indexuje streamy/labely v časových blocích. Dotaz je nejdříve zúžen přes čas a labely, teprve potom se skenují relevantní chunky.

3. **Dobré vyhledávání napříč službami**  
   Místo oddělených log groups je možné pracovat s jednotným modelem labelů (`service`, `env`, `cluster`, `team`, `region`, ...).

4. **Výborná integrace s kontejnery**  
   Pro ECS přes FireLens, pro Kubernetes přes DaemonSet, pro Linux/VM přes Promtail.

5. **UI i CLI**  
   Grafana poskytne UI, Loki má **LogQL** a **logcli**.

6. **S3 jako levné a robustní úložiště**  
   S3 je pro tento use-case prakticky ideální: levné, durabilní, jednoduché lifecycle policy, možnost archivace do Glacier tříd.

---

## Navržená architektura

```text
                           +----------------------+
                           |      Developers      |
                           |  Grafana UI / logcli |
                           +----------+-----------+
                                      |
                                      v
                             +--------+--------+
                             |    Grafana      |
                             |  datasource:    |
                             |      Loki       |
                             +--------+--------+
                                      |
                                      v
                    +-----------------+------------------+
                    |         Loki distributed           |
                    |------------------------------------|
                    |  Gateway / Query Frontend          |
                    |  Distributor                       |
                    |  Ingester                          |
                    |  Querier                           |
                    |  Compactor / Ruler (optional)      |
                    +----------+---------------+---------+
                               |               |
                               |               v
                               |       +---------------+
                               |       |  S3 bucket    |
                               |       | chunks+index  |
                               |       +---------------+
                               |
                               v
+-------------------+   +-------------+   +-------------------+   +------------------+
| ECS tasks         |   | EC2 / VM    |   | Kubernetes        |   | Outside AWS      |
| FireLens/FluentBit|   | Promtail    |   | Promtail DS       |   | Promtail/Vector  |
+---------+---------+   +------+------+   +---------+---------+   +---------+--------+
          |                      |                    |                       |
          +----------------------+--------------------+-----------------------+
                                 push přes HTTPS / Loki API
```

---

## Rozpad komponent

### 1) Collectory / agents

#### ECS (hlavní požadavek): AWS FireLens + Fluent Bit
- Každý ECS task může mít sidecar/router přes **FireLens**.
- Aplikační kontejnery logují na stdout/stderr.
- FireLens přidá metadata ECS tasku a pošle logy do Loki.
- Výhoda: minimální zásah do aplikace, nativní ECS pattern.

Doporučená metadata / labely z ECS:
- `cluster`
- `service`
- `task_definition`
- `container`
- `env`
- `region`
- `team` (pokud dává smysl)

#### EC2 / bare metal: Promtail
- sběr z `/var/log/syslog`, `/var/log/messages`, `/var/log/nginx/*.log`, případně aplikačních souborů,
- přidání labelů `host`, `env`, `service`,
- lehký agent s nízkým overheadem.

#### Kubernetes: Promtail DaemonSet
- DaemonSet na každém nodu,
- sběr container logů z `/var/log/containers`,
- labely jako `cluster`, `namespace`, `pod`, `container`, `app`, `env`.

#### Outside AWS
- Promtail nebo Vector běžící na vzdáleném serveru,
- odchozí HTTPS konektivita do Loki gateway,
- autentizace ideálně přes reverse proxy / OIDC / mTLS / tenant token.

---

### 2) Transport
- **Loki Push API přes HTTP/HTTPS**
- Produkčně pouze přes **TLS**.
- Před Loki je vhodné mít **gateway / internal load balancer / ingress**.
- Důležité je nastavit:
  - retry,
  - backpressure,
  - rate limits,
  - lokální buffer na agentovi.

---

### 3) Storage

#### Doporučení pro Loki 3.x
Pro nové nasazení bych použil:
- **TSDB schema (v13)**
- **S3 jako shared object store**
- **Compactor** pro retention a správu bloků

To je dnes jednodušší a levnější než starší modely s externí index databází.

#### Varianta zmíněná v zadání
- **DynamoDB pro index + S3 pro chunky**: historicky běžné, AWS-native, ale dnes bych to volil jen při specifickém požadavku.
- **BoltDB Shipper + S3**: stále použitelná varianta, ale pro nový návrh bych preferoval **TSDB single-store** v Loki 3.x.

#### Retence
- např. **7–14 dní hot data** v Loki pro aktivní troubleshooting,
- delší uchování přes levnější storage class / archivaci do Glacier,
- retenci definovat per tenant / per stream class podle hodnoty dat.

---

### 4) Query vrstva

#### UI
- **Grafana** jako hlavní rozhraní pro developery a ops.
- Výhody:
  - LogQL,
  - Explore mód,
  - dashboardy,
  - korelace s metrikami a trasy (pokud firma používá Grafana stack).

#### CLI
- **`logcli`** jako bonusový přístup:
  - rychlé grep-like použití,
  - vhodné pro incident response,
  - jednoduché napojení do skriptů.

Příklady dotazů:
```logql
{service="payments", env="prod"} |= "error"
{cluster="main-ecs", service="api"} | json | status >= 500
{host="web-01", service="nginx"} |= "/checkout"
```

---

## Nasazení na AWS

### Varianta A: MVP / interview demo
**Loki monolith nebo small distributed mode na ECS Fargate**
- rychlý setup,
- bez správy worker nodů,
- vhodné pro funkční ukázku,
- dobré na první fázi a případně druhou „live“ fázi pohovoru.

Nevýhoda:
- Fargate není ideální ekonomicky ani výkonově pro dlouhodobé heavy-ingest workloady v řádu TB/den.

### Varianta B: Doporučená produkce
**Loki distributed na EKS nebo ECS on EC2**
- lepší kontrola nad sizingem,
- lepší cena za CPU/RAM/network při vysokém objemu,
- jednodušší horizontální škálování komponent,
- možnost použít node groups optimalizované podle role (ingester/query).

### Doporučená topologie
- **private subnets** pro Loki komponenty,
- **internal load balancer / ingress**,
- **S3 bucket** pro Loki data,
- **IAM role** pro přístup k S3,
- **VPC endpoints** pro S3 a DynamoDB (pokud by se použila),
- **Grafana** odděleně, případně Grafana OSS/Enterprise nebo Amazon Managed Grafana.

---

## Strategie škálování pro > 5 TB / den

### Loki distributed mode
Pro daný objem je nutné oddělit role:
- **Distributor** – přijímá ingest,
- **Ingester** – drží aktivní streamy a flushuje chunky,
- **Query Frontend** – rozděluje a cacheuje query,
- **Querier** – vykonává čtení,
- **Compactor** – retention + optimalizace bloků,
- případně **Index Gateway**.

### Praktické škálovací principy
1. **Horizontální škálování distributorů a querierů**  
   stateless komponenty lze škálovat lineárně podle CPU a request rate.

2. **Horizontální škálování ingesterů**  
   podle množství aktivních streamů, velikosti chunků a flush rate.

3. **S3 jako shared storage**  
   prakticky odstraňuje limit kapacity lokálního disku.

4. **Query splitting a caching**  
   dlouhé časové intervaly dělit na menší úseky, cache výsledků v query frontend vrstvě.

5. **Kontrola label cardinality**  
   nikdy nedávat do labelů request ID, user ID, trace ID, URL s parametry apod.

6. **Rozdělení tenantů / prostředí**  
   např. oddělit `prod` / `nonprod`, případně interní tenanty podle týmů.

### Odhad sizingu – orientačně
Při 5 TB/den bych počítal s:
- více distributory za load balancerem,
- několika ingestery s rezervou na burst traffic,
- oddělenou query vrstvou,
- S3 request profile optimalizovaným na větší chunky,
- průběžným load testem ještě před produkcí.

Přesné sizingy bych ověřil POC benchmarkem na reálném log mixu.

---

## Odhad nákladů vs CloudWatch Logs

### CloudWatch Logs
- ingest: **0,50 USD / GB**
- 5 TB/den = 5 000 GB/den
- **~2 500 USD / den** pouze ingest
- **~75 000 USD / měsíc** pouze ingest
- k tomu storage a query náklady

### Loki + S3 (orientačně)
Hlavní položky:
- compute pro Loki komponenty,
- S3 storage,
- S3 requesty,
- síť / load balancer,
- Grafana vrstva.

Při 150 TB/měsíc vstupu a rozumné kompresi / retenci lze očekávat řádově:
- **S3 storage**: jednotky tisíc USD / měsíc,
- **compute**: nižší až střední tisíce USD / měsíc,
- **celkem**: často **o desítky procent levněji** než CloudWatch, v mnoha případech i výrazně více.

### Praktický závěr
Pokud firma nepotřebuje fulltext index všeho, **Loki bude velmi pravděpodobně dramaticky levnější než CloudWatch Logs**.

---

## Strategie labelování / tagování

Dobré labely musí mít **nízkou cardinalitu** a vysokou filtrovací hodnotu.

### Doporučené společné labely
- `env` – prod, stage, dev
- `service` – název služby
- `cluster` – ECS/EKS cluster
- `platform` – ecs / ec2 / k8s / external
- `region` – AWS region
- `team` – owning team
- `host` – pro EC2 / bare metal
- `namespace` – pro Kubernetes
- `container` – název kontejneru
- `job` – technický zdroj sběru

### Čemu se vyhnout
Do labelů nedávat:
- request ID,
- session ID,
- trace ID,
- user ID,
- e-mail,
- URL s query stringem,
- dynamické hostname ephemeral resource, pokud nejsou nutné.

Tyto hodnoty mají patřit do **samotného log payloadu**, ne do indexu.

---

## Retenční politika a archivace

### Doporučení
- **hot retention**: 7–14 dní v Loki pro rychlé vyhledávání,
- **warm / compliance retention**: dle interních pravidel, např. 30–90 dní,
- **archive**: lifecycle policy do levnější S3 storage class / Glacier.

### Praktická politika
- `prod` aplikace: 14 dní hot,
- `nonprod`: 3–7 dní,
- audit/security streamy: delší retence podle compliance,
- stará data automaticky expirovat.

### Důležité
Největší úspora nevzniká jen technologií, ale i dobrou politikou retence a samplingu méně hodnotných logů.

---

## Bezpečnost

### IAM
- každý collector má mít **nejmenší nutná oprávnění**,
- ECS task role pro FireLens nepotřebuje široká práva, pouze přístup ke gateway / secretům,
- Loki role potřebuje přístup pouze do konkrétního S3 bucketu/prefixu.

### Síť
- Loki komponenty provozovat v **privátní síti**,
- příjem logů přes **internal endpoint / ingress**,
- použít **Security Groups** s omezením na známé zdroje,
- pro S3 použít **VPC endpoint**, pokud je to možné.

### Šifrování
- **TLS in transit** mezi collectory a Loki,
- **SSE-KMS / SSE-S3 at rest** pro bucket,
- secret management přes **AWS Secrets Manager / SSM Parameter Store**.

### Přístup uživatelů
- Grafana napojit na **SSO/OIDC**,
- RBAC podle týmů / tenantů,
- audit přístupů k logům.

### Ochrana před zahlcením
- ingestion rate limits,
- quotas per tenant,
- alerting na nárůst cardinality a chybovost ingestu.

---

## Rizika a mitigace

| Riziko | Dopad | Mitigace |
|---|---|---|
| Vysoká cardinalita labelů | pomalé query, dražší provoz | striktní label policy, review collector konfigurace |
| Burst traffic z ECS | drop logů / backpressure | buffer v agentovi, škálování distributorů, throttling |
| Příliš dlouhá retence | vysoké náklady | lifecycle policies, tiering, per-env retence |
| Single point of failure v MVP | výpadek logů | pro produkci distributed mode, multi-AZ deployment |
| Nedostatečné query UX pro fulltext use-case | nespokojenost uživatelů | vymezit scope: Loki je log platforma, ne SIEM/fulltext engine |

---

## Fáze 2 – minimální funkční setup pro osobní pohovor

Cílem druhé fáze by měl být **malý, ale end-to-end funkční demo stack**:

1. **Loki + Grafana lokálně přes Docker Compose**
2. **Promtail** sbírající logy z demo aplikace
3. **Demo aplikace**, která generuje JSON logy
4. **Grafana datasource** předkonfigurovaná
5. Ukázka několika LogQL dotazů
6. Bonus: ukázka **`logcli`**

### Co bych na pohovoru demonstroval
- že logy tečou do Loki,
- že umím filtrovat podle `service`, `env`, `level`,
- že umím hledat v čase,
- že umím přidat další source (např. simulovaný nginx log),
- že architektura je rozšiřitelná na ECS/EC2/K8s.

### Co bych nedělal v MVP
- plný HA cluster,
- multi-region DR,
- komplikovaný auth layer,
- dlouhou retenci,
- full production hardening.

---

## Doporučený rollout plan

### Fáze 1 – POC
- lokální compose,
- 1 ECS služba přes FireLens,
- 1 EC2 host přes Promtail,
- Grafana Explore,
- základní dashboardy.

### Fáze 2 – pilot v AWS
- Loki na ECS/EKS,
- S3 backend,
- IAM role,
- interní přístup přes ALB/NLB,
- retence 7 dní,
- onboarding několika služeb.

### Fáze 3 – produkce
- distributed Loki,
- autoscaling,
- observabilita samotného Loki clusteru,
- SSO a RBAC,
- cost governance,
- runbooky a alerting.

---

## Závěr

Pokud bych měl dodat řešení, které:
- splní požadavek na **ECS jako primární zdroj**,
- bude fungovat i pro **EC2 / bare metal / Kubernetes / mimo AWS**,
- zvládne **> 5 TB/den**,
- bude mít **UI + query language + CLI**,
- a zároveň bude **výrazně levnější než CloudWatch Logs**,

pak bych zvolil **Grafana Loki + Grafana + Amazon S3**, s collectory **FireLens/Fluent Bit** a **Promtail**, a s produkčním cílem v podobě **distributed Loki deploymentu**.

Je to řešení, které je technicky realistické, ekonomicky obhajitelné a velmi dobře odpovídá charakteru zadaného homeworku.
