import json
import os
import random
import time
from datetime import datetime, timezone
from pathlib import Path
from uuid import uuid4

LOG_PATH = Path(os.getenv("LOG_PATH", "/var/log/demo-app/app.log"))
APP_ENV = os.getenv("APP_ENV", "demo")
APP_SERVICE = os.getenv("APP_SERVICE", "demo-app")
INTERVAL = float(os.getenv("LOG_INTERVAL_SECONDS", "1"))

LEVELS = ["INFO", "INFO", "INFO", "WARN", "ERROR"]
PATHS = ["/", "/health", "/api/orders", "/api/payments", "/checkout"]

LOG_PATH.parent.mkdir(parents=True, exist_ok=True)


def build_record() -> dict:
    level = random.choice(LEVELS)
    latency = random.randint(10, 1500)
    status = 500 if level == "ERROR" else random.choice([200, 201, 204, 302, 404])

    return {
        "ts": datetime.now(timezone.utc).replace(microsecond=0).isoformat(),
        "level": level,
        "service": APP_SERVICE,
        "env": APP_ENV,
        "request_id": str(uuid4()),
        "path": random.choice(PATHS),
        "status": status,
        "latency_ms": latency,
        "message": f"{APP_SERVICE} generated {level} event with status {status}",
    }


with LOG_PATH.open("a", encoding="utf-8") as handle:
    while True:
        record = build_record()
        line = json.dumps(record, ensure_ascii=False)
        print(line, flush=True)
        handle.write(line + "\n")
        handle.flush()
        time.sleep(INTERVAL)
