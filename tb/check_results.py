"""Fail the build even if the simulator exits normally after a UVM error."""
from pathlib import Path
import re

log = Path("build/results.log").read_text()
expected = Path("build/cases.txt").read_text().splitlines()
passed = re.findall(r"^CASE (\S+) PASS ", log, re.M)
summary = re.search(r"^SUMMARY cases=(\d+) checks=(\d+) mismatches=(\d+)", log, re.M)
clean = all(re.search(rf"^UVM_{kind}\s*:\s*0\s*$", log, re.M) for kind in ("ERROR", "FATAL"))
if not (clean and expected and passed == expected and summary and
        int(summary[1]) == len(expected) and int(summary[2]) and int(summary[3]) == 0):
    for line in log.splitlines():
        if "FAIL" in line or "MISMATCH" in line or "FATAL" in line:
            print(line)
    raise SystemExit("Regression failed. See build/results.log")
print(summary[0])
print("UVM_ERROR=0 UVM_FATAL=0")

