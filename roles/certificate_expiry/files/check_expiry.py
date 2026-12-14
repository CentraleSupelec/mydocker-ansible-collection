import json
import re
import ssl
import subprocess
import sys
import time
from datetime import datetime, timezone
from pathlib import Path
from shutil import which

host, fail_days, warn_days = sys.argv[1:]
fail_seconds = int(fail_days) * 86400
warn_seconds = int(warn_days) * 86400
now = time.time()
openssl = which("openssl")
if openssl is None:
    sys.exit(1)

warnings = []
errors = []
for entry in json.load(sys.stdin):
    path = entry["path"]
    label = f"Certificate on {host}: {path}"
    try:
        # Validate managed inputs before replacing files that services may load on restart.
        pem = (entry["pem"] or "").encode() if "pem" in entry else Path(path).read_bytes()
    except FileNotFoundError:
        if not entry.get("allow_missing"):
            errors.append(f"{label} is missing")
        continue
    except OSError:
        errors.append(f"{label} cannot be read")
        continue

    certificates = re.findall(rb"-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----", pem, re.S)
    if not certificates or len(certificates) != pem.count(b"-----BEGIN CERTIFICATE-----"):
        errors.append(f"{label} does not contain complete PEM certificates")
        continue

    for index, certificate in enumerate(certificates, 1):
        entry_label = f"{label} (certificate {index})" if len(certificates) > 1 else label
        try:
            result = subprocess.run(
                [openssl, "x509", "-enddate", "-noout"], input=certificate + b"\n",
                stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=True,
            )
            end_date = result.stdout.decode("ascii").strip().split("=", 1)[1]
            expiry = ssl.cert_time_to_seconds(end_date)
        except (IndexError, ValueError, subprocess.CalledProcessError):
            errors.append(f"{entry_label} has no readable X.509 expiry date")
            continue

        date = datetime.fromtimestamp(expiry, timezone.utc).strftime("%Y-%m-%d %H:%M:%S UTC")
        message = f"{entry_label} expires {date}"
        if expiry - now < fail_seconds:
            errors.append(f"{message} (fewer than {fail_days} days remaining)")
        elif expiry - now < warn_seconds:
            warnings.append(f"WARNING: {message} (fewer than {warn_days} days remaining)")

print(json.dumps({"warnings": warnings, "errors": errors}))
