#!/usr/bin/env python3
"""Copy today's opt-in switch records, reusing completed local copies."""
import argparse
from datetime import date, datetime
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
REMOTE = "Documents/Diagnostics/SessionSwitch"
FINAL = {"settledWindow", "superseded", "windowExpired"}
NAME = re.compile(r"^(\d{13})-[0-9A-Fa-f-]{36}-\d+\.json$")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--date", default=date.today().isoformat())
    parser.add_argument("--device", default="<设备 UDID>")
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    wanted = date.fromisoformat(args.date)
    output = args.output or ROOT / "卡顿日志" / "切换探针" / wanted.isoformat()
    output.mkdir(parents=True, exist_ok=True)
    records = output / "records"
    records.mkdir(exist_ok=True)
    capture = output / ("capture-" + datetime.now().strftime("%Y%m%d-%H%M%S-%f"))
    capture.mkdir()
    env = dict(os.environ)
    env.setdefault("DEVELOPER_DIR", "/Applications/Xcode.app/Contents/Developer")
    domain = ["--device", args.device, "--domain-type", "appDataContainer",
              "--domain-identifier", "local.wenxia.app"]

    def run(arguments, receipt):
        result = subprocess.run(["xcrun", "devicectl", "device", *arguments,
                                 "--json-output", str(receipt), "--timeout", "45"],
                                env=env, text=True, capture_output=True, timeout=60)
        receipt.with_suffix(".log").write_text(result.stdout + result.stderr)
        if result.returncode or not receipt.exists():
            raise RuntimeError(f"Device command failed; see {receipt.with_suffix('.log')}")
        return json.loads(receipt.read_text())

    listing = run(["info", "files", *domain, "--subdirectory", REMOTE, "--no-recurse"], capture / "listing.json")
    rows = []
    for item in listing["result"]["files"]:
        name = item["name"]
        match = NAME.fullmatch(name)
        if not match or item.get("resources", {}).get("isDirectory") or item.get("resources", {}).get("isSymbolicLink"):
            continue
        if datetime.fromtimestamp(int(match[1]) / 1000).date() != wanted:
            continue
        local = records / name
        value = None
        if local.exists():
            try:
                value = json.loads(local.read_text())
            except (ValueError, OSError):
                pass
        reused = value is not None and value.get("schema") == 1 and value.get("outcome") in FINAL
        if not reused:
            with tempfile.TemporaryDirectory(prefix="switch-probe-", dir=output) as staging:
                incoming = Path(staging) / name
                run(["copy", "from", *domain, "--source", f"{REMOTE}/{name}",
                     "--destination", str(incoming)], capture / (name + ".receipt.json"))
                value = json.loads(incoming.read_text())
                if value.get("schema") != 1:
                    raise ValueError(f"Unexpected schema in {name}")
                incoming.replace(local)
        data = local.read_bytes()
        rows.append({"name": name, "action": "reused" if reused else "copied",
                     "bytes": len(data), "sha256": hashlib.sha256(data).hexdigest(),
                     "outcome": value["outcome"], "processID": value["processID"],
                     "listed_metadata": item.get("metadata", {})})
    summary = {"date": wanted.isoformat(), "device": args.device, "remote": REMOTE,
               "files": rows, "copied": sum(x["action"] == "copied" for x in rows),
               "reused": sum(x["action"] == "reused" for x in rows)}
    (capture / "receipt.json").write_text(json.dumps(summary, ensure_ascii=False, indent=2) + "\n")
    print(json.dumps({"receipt": str(capture / "receipt.json"), "copied": summary["copied"],
                      "reused": summary["reused"]}, ensure_ascii=False))


if __name__ == "__main__":
    main()
