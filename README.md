# RTL-to-GDSII on SkyWater SKY130

My own Verilog design taken from RTL to a GDSII layout ready for fabrication, using the
open-source [LibreLane](https://github.com/librelane/librelane) flow (the successor to
OpenLane 2) and the open [SkyWater SKY130](https://github.com/google/skywater-pdk)
130 nm process design kit.

| Design | RTL source | What it does |
|---|---|---|
| [`fluid_level_controller`](fluid_level_controller) | [verilog-fsm-designs](https://github.com/Somafemihardev/verilog-fsm-designs/tree/main/fluid_level_controller) | Tank-filling FSM: debounced level probes, probe-fault detection, overflow alarm, fill timeout |

## Results: fluid_level_controller

<!-- results:fluid_level_controller:start -->
![Final layout of fluid_level_controller](fluid_level_controller/docs/layout.png)

| Metric | Value |
|---|---|
| Process / cell library | sky130A / sky130_fd_sc_hd |
| Clock | 20 ns (50 MHz) |
| Die size | 81.3 µm × 92.0 µm (7,476 µm²) |
| Cell instances (incl. fill and tap cells) | 715 |
| Cell mix | 318 fill, 152 multi input combinational, 76 timing repair buffer, 67 tap, 53 sequential, 33 inverter, 12 clock buffer, 4 buffer |
| Standard-cell area | 3,241 µm² |
| Core utilisation | 68.2 % |
| Routed wire length | 4,092 µm |
| Setup slack, typical corner | +14.597 ns (met) |
| Setup slack, worst corner | +13.587 ns (met), max_ss_100C_1v60 |
| Hold slack, typical corner | +0.320 ns (met) |
| Hold slack, worst corner | +0.108 ns (met), min_ff_n40C_1v95 |
| Total power | 298.9 µW |
| DRC errors, Magic | 0 (clean) |
| DRC errors, KLayout | 0 (clean) |
| LVS errors (layout vs netlist) | 0 (clean) |
| Antenna violations | 0 (clean) |
| Max slew / max cap violations | 0 / 0 (clean) |

*From run `RUN_2026-12-24_06-46-00` with LibreLane 3.1.0. Numbers copied from `final/metrics.json` by `make summary`.*
<!-- results:fluid_level_controller:end -->

## What the flow does

| Stage | Tool | Purpose |
|---|---|---|
| Lint | Verilator | Catch RTL mistakes before synthesis (this RTL is clean under `--Wall`) |
| Synthesis | Yosys + ABC | Map the RTL onto `sky130_fd_sc_hd` standard cells |
| Floorplan, power grid | OpenROAD | Size the die, place the pins, lay the VPWR/VGND straps |
| Placement | OpenROAD (RePlAce, OpenDP) | Spread the cells, then legalise them onto rows |
| Clock tree | OpenROAD (TritonCTS) | Build a balanced clock tree |
| Routing | OpenROAD (FastRoute, TritonRoute) | Connect everything on the metal layers, repair antennas |
| Sign-off timing | OpenRCX + OpenSTA | Extract parasitics; check setup and hold at fast, typical and slow corners |
| GDSII | Magic, KLayout | Stream out the layout twice and XOR the two copies |
| Physical verification | Magic, KLayout, Netgen | Design-rule check (DRC) and layout-versus-schematic (LVS) |

## Design choices

- **Clock: 20 ns (50 MHz).** Plenty for a level controller; the first exercise below finds the real limit.
- **Core utilisation: 45 % target.** The die is sized so the synthesized cells fill 45 % of the core. Tap cells, clock buffers and timing-repair buffers added later bring the final figure to about 63 %.
- **Power grid.** The default straps are spaced for large blocks. This design (about 280 generic cells, 53 flip-flops) is the size of LibreLane's own `spm` example, so it uses the same fine grid with a 30 µm pitch.
- **Pins** (`pin_order.cfg`): probes on the west edge, outputs on the east, clock and reset on the south, `enable` and `fault_clear` on the north.
- **Parameters:** `DEBOUNCE_CYCLES = 16` and `FILL_TIMEOUT = 1,000,000` cycles (20 ms at 50 MHz), set through `SYNTH_PARAMETERS` in `config.yaml`.
- **Max fanout: 8.** With sky130's default of 10, one buffer drove 10 loads and its output edge took 0.783 ns at the slow corner against a 0.75 ns limit: 11 max-slew violations, all on that net. Wider repair margins and the post-global-routing repair pass left it unchanged. Capping fanout at 8 makes the tool split such nets, and the run comes out clean.

## Run it yourself (Windows 10/11 with WSL 2)

LibreLane's documented minimum is a quad-core CPU and 8 GB of RAM. Use Wi-Fi: the tools and the PDK add up to several gigabytes.

1. In PowerShell, check that Ubuntu runs under WSL 2: `wsl --list --verbose` should show `VERSION 2`.
2. In Ubuntu, install Nix with LibreLane's binary cache, then close and reopen Ubuntu:
   ```bash
   sudo apt-get install -y curl
   curl --proto '=https' --tlsv1.2 -fsSL https://artifacts.nixos.org/nix-installer | sh -s -- install --no-confirm --extra-conf "
       extra-substituters = https://nix-cache.fossi-foundation.org
       extra-trusted-public-keys = nix-cache.fossi-foundation.org:3+K59iFwXqKsL7BNu6Guy0v+uTlwsxYQxjspXzqLYQs=
       extra-experimental-features = nix-command flakes
   "
   ```
3. Get LibreLane 3.0.17 and enter its environment (about 10 minutes the first time):
   ```bash
   git clone --branch 3.0.17 https://github.com/librelane/librelane ~/librelane
   nix-shell ~/librelane/shell.nix
   librelane --smoke-test
   ```
4. Inside that shell, harden the design (the first run also downloads the SKY130 PDK):
   ```bash
   git clone https://github.com/Somafemihardev/rtl-to-gds-sky130 ~/rtl-to-gds-sky130
   cd ~/rtl-to-gds-sky130
   make flow
   make summary
   make view        # optional: opens the layout in KLayout (needs WSLg)
   ```

Each run lands in `fluid_level_controller/runs/RUN_<date>/`, which git ignores. Every step has its own numbered folder of logs and reports; `final/` holds the GDSII, netlists and `metrics.json`.

## Your turn

1. **Find the maximum clock frequency.** Shorten the period one run at a time, for example `make flow ARGS="-c CLOCK_PERIOD=10"` then `make summary`, until the typical-corner setup slack goes negative. Put the period you settle on in `config.yaml` and run `make flow` and `make summary` once more so this README matches the config.
2. **Harden the coincidence counter.** Copy `fluid_level_controller/` to `coincidence_counter/`, swap in `pulse_sync.v` and `coincidence_counter.v`, update `DESIGN_NAME`, `VERILOG_FILES` and `pin_order.cfg`, add a results section with `coincidence_counter` markers to this README, then run `make flow DESIGN=coincidence_counter` and `make summary DESIGN=coincidence_counter`.

## Licence

MIT, see [LICENSE](LICENSE).
