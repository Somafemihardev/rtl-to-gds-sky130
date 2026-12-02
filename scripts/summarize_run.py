#!/usr/bin/env python3
"""Summarise the newest finished LibreLane run of one design.

Usage, from the repository root:
    python3 scripts/summarize_run.py fluid_level_controller

Reads <design>/runs/<newest run>/final/metrics.json and resolved.json, then
  * copies the KLayout render of the final layout to <design>/docs/layout.png
  * writes the results table to <design>/docs/metrics.md
  * puts the picture and table in README.md between the lines
        <!-- results:<design>:start -->   and   <!-- results:<design>:end -->

Every number comes from the run. A metric the run did not produce shows "n/a".
"""

import json
import pathlib
import re
import shutil
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
TYPICAL = "nom_tt_025C_1v80"  # sky130 typical corner: 25 degC, 1.80 V


# ---------------------------------------------------------------- reading ---
def newest_run(design_dir):
    finished = list((design_dir / "runs").glob("*/final/metrics.json"))
    if not finished:
        sys.exit(f"No finished run in {design_dir / 'runs'}. Run 'make flow' first.")
    return max(finished, key=lambda p: p.stat().st_mtime).parent.parent


def number(metrics, key):
    value = metrics.get(key)
    if value is None or isinstance(value, bool):
        return None
    if isinstance(value, (int, float)):
        return value
    try:
        return float(value)
    except (TypeError, ValueError):
        return None


def first_number(metrics, *keys):
    for key in keys:
        value = number(metrics, key)
        if value is not None:
            return value
    return None


def per_corner(metrics, base):
    """{corner: value} for metrics named '<base>__corner:<corner>'."""
    prefix = base + "__corner:"
    found = {}
    for key in metrics:
        if key.startswith(prefix):
            value = number(metrics, key)
            if value is not None:
                found[key[len(prefix):]] = value
    return found


# ------------------------------------------------------------- formatting ---
def slack(value):
    if value is None:
        return "n/a"
    return f"{value:+.3f} ns ({'met' if value >= 0 else 'VIOLATED'})"


def slack_rows(metrics, base, label):
    corners = per_corner(metrics, base)
    rows = []
    if TYPICAL in corners:
        rows.append((f"{label} slack, typical corner", slack(corners[TYPICAL])))
    if corners:
        worst = min(corners, key=corners.get)
        rows.append((f"{label} slack, worst corner", f"{slack(corners[worst])}, {worst}"))
    else:
        rows.append((f"{label} slack, worst corner", slack(number(metrics, base))))
    return rows


def count(value):
    if value is None:
        return "n/a"
    value = int(value)
    return "0 (clean)" if value == 0 else str(value)


def integer(value):
    return "n/a" if value is None else f"{int(value):,}"


def area(value):
    return "n/a" if value is None else f"{value:,.0f} µm²"


def power(watts):
    if watts is None:
        return "n/a"
    return f"{watts * 1e6:.1f} µW" if watts < 1e-3 else f"{watts * 1e3:.3f} mW"


def die_size(metrics):
    bbox = metrics.get("design__die__bbox")
    if isinstance(bbox, str):
        bbox = bbox.split()
    dims = ""
    try:
        x0, y0, x1, y1 = (float(v) for v in bbox)
        dims = f"{x1 - x0:.1f} µm × {y1 - y0:.1f} µm"
    except (TypeError, ValueError):
        pass
    total = number(metrics, "design__die__area")
    if total is None:
        return dims or "n/a"
    return f"{dims} ({area(total)})" if dims else area(total)


def cell_mix(metrics):
    prefix = "design__instance__count__class:"
    classes = {
        key[len(prefix):].replace("_cell", "").replace("_", " "): int(number(metrics, key))
        for key in metrics
        if key.startswith(prefix) and number(metrics, key)
    }
    if not classes:
        return None
    ordered = sorted(classes.items(), key=lambda item: -item[1])
    return ", ".join(f"{n} {name}" for name, n in ordered)


def utilisation(value):
    if value is None:
        return "n/a"
    return f"{value * 100:.1f} %" if value <= 1.5 else f"{value:.1f} %"


# ------------------------------------------------------------------ table ---
def build_rows(metrics, config):
    period = config.get("CLOCK_PERIOD")
    clock = f"{period} ns ({1000 / float(period):.0f} MHz)" if period else "n/a"
    rows = [
        ("Process / cell library",
         f"{config.get('PDK', 'n/a')} / {config.get('STD_CELL_LIBRARY', 'n/a')}"),
        ("Clock", clock),
        ("Die size", die_size(metrics)),
        ("Cell instances (incl. fill and tap cells)",
         integer(number(metrics, "design__instance__count"))),
    ]
    mix = cell_mix(metrics)
    if mix:
        rows.append(("Cell mix", mix))
    rows += [
        ("Standard-cell area",
         area(first_number(metrics, "design__instance__area__stdcell", "design__instance__area"))),
        ("Core utilisation",
         utilisation(first_number(metrics, "design__instance__utilization__stdcell",
                                  "design__instance__utilization"))),
        ("Routed wire length",
         "n/a" if number(metrics, "route__wirelength") is None
         else f"{number(metrics, 'route__wirelength'):,.0f} µm"),
    ]
    rows += slack_rows(metrics, "timing__setup__ws", "Setup")
    rows += slack_rows(metrics, "timing__hold__ws", "Hold")
    tt_power = per_corner(metrics, "power__total").get(TYPICAL)
    rows += [
        ("Total power", power(tt_power if tt_power is not None
                              else number(metrics, "power__total"))),
        ("DRC errors, Magic", count(number(metrics, "magic__drc_error__count"))),
        ("DRC errors, KLayout", count(number(metrics, "klayout__drc_error__count"))),
        ("LVS errors (layout vs netlist)", count(number(metrics, "design__lvs_error__count"))),
        ("Antenna violations", count(number(metrics, "antenna__violating__nets"))),
        ("Max slew / max cap violations",
         pair(number(metrics, "design__max_slew_violation__count"),
              number(metrics, "design__max_cap_violation__count"))),
    ]
    return rows


def pair(first, second):
    if first is None or second is None:
        return f"{integer(first)} / {integer(second)}"
    clean = " (clean)" if first == 0 and second == 0 else ""
    return f"{int(first)} / {int(second)}{clean}"


def markdown(rows):
    lines = ["| Metric | Value |", "|---|---|"]
    lines += [f"| {name} | {value} |" for name, value in rows]
    return "\n".join(lines)


# ------------------------------------------------------------------- main ---
def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    design = sys.argv[1].strip("/")
    design_dir = ROOT / design
    run = newest_run(design_dir)

    metrics = json.loads((run / "final" / "metrics.json").read_text())
    resolved = run / "resolved.json"
    config = json.loads(resolved.read_text()) if resolved.exists() else {}
    version = (config.get("meta") or {}).get("librelane_version", "unknown version")

    docs = design_dir / "docs"
    docs.mkdir(exist_ok=True)
    picture = None
    renders = sorted(run.glob(f"*-klayout-render/{config.get('DESIGN_NAME', design)}.png"))
    if renders:
        shutil.copyfile(renders[-1], docs / "layout.png")
        picture = f"{design}/docs/layout.png"
    else:
        print("note: no KLayout render found in this run, so no picture was copied")

    table = markdown(build_rows(metrics, config))
    footer = (f"*From run `{run.name}` with LibreLane {version}. "
              f"Numbers copied from `final/metrics.json` by `make summary`.*")

    (docs / "metrics.md").write_text(f"# Results: {design}\n\n{table}\n\n{footer}\n")

    block = []
    if picture:
        block.append(f"![Final layout of {design}]({picture})")
    block += [table, footer]
    readme = ROOT / "README.md"
    text = readme.read_text()
    start, end = f"<!-- results:{design}:start -->", f"<!-- results:{design}:end -->"
    pattern = re.compile(re.escape(start) + r".*?" + re.escape(end), re.S)
    if pattern.search(text):
        new_block = start + "\n" + "\n\n".join(block) + "\n" + end
        readme.write_text(pattern.sub(lambda _: new_block, text))
        print(f"README.md updated with run {run.name}")
    else:
        print(f"note: markers {start} / {end} not found in README.md")

    print()
    print(table)


if __name__ == "__main__":
    main()
