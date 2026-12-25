"""Convert Verilator coverage.dat into a readable per-bin text report."""
import collections
from pathlib import Path
import re
import sys

dat_path = Path(sys.argv[1] if len(sys.argv) > 1 else "build/coverage.dat")
out_path = Path(sys.argv[2] if len(sys.argv) > 2 else "build/coverage_report.txt")

if not dat_path.exists():
    raise SystemExit(f"Coverage file not found: {dat_path}")

groups = collections.defaultdict(list)
for line in dat_path.read_text().splitlines():
    if not line.startswith("C '"):
        continue
    m = re.match(r"C '([^']+)'\s+(\d+)", line)
    if not m:
        continue
    raw, count = m.group(1), int(m.group(2))
    fields = {}
    for tok in raw.split("\x01"):
        if "\x02" in tok:
            k, v = tok.split("\x02", 1)
            fields[k] = v
    hier = fields.get("h", "")
    is_ignore = fields.get("Bt") == "ignore"
    if not hier:
        mh = re.search(r"h\s+(\S+)$", raw)
        hier = mh.group(1) if mh else raw
        is_ignore = "Bt ignore" in raw
    parts = hier.split(".")
    if len(parts) >= 4:
        cg, cp, bname = parts[1], parts[2], ".".join(parts[3:])
    else:
        cg, cp, bname = "other", parts[0], hier
    groups[(cg, cp)].append((bname, count, is_ignore))

out = []
total_hit = total_bins = 0
for (cg, cp) in sorted(groups):
    rows = sorted(groups[(cg, cp)])
    active = [r for r in rows if not r[2]]
    hit = sum(1 for _, c, _ in active if c > 0)
    total_hit += hit
    total_bins += len(active)
    pct = (100.0 * hit / len(active)) if active else 100.0
    out.append(f"\n=== {cg}.{cp}  ({hit}/{len(active)} = {pct:.1f}%) ===")
    for bname, count, is_ignore in rows:
        status = "IGNORE" if is_ignore else ("HIT   " if count > 0 else "MISS  ")
        out.append(f"  [{status}] {bname:<34s} hits={count}")

if total_bins == 0:
    raise SystemExit(f"No covergroup bins found in {dat_path}")

summary = f"COV_BINS hit={total_hit}/{total_bins} ({100.0 * total_hit / total_bins:.2f}%)"
header = [
    f"Functional Coverage Bin Report (from {dat_path})",
    f"Total active bins hit: {total_hit}/{total_bins} ({100.0 * total_hit / total_bins:.2f}%)",
]
out_path.write_text("\n".join(header + out) + "\n")
print(summary)
print(f"Wrote {out_path}")
