# 03 — Steady-State Resonance Load Sweep

This workflow analyses paired simulator and generator-monitor logs from the resonance-region load sweep.

## Run

```bash
python analyze_steady_state_resonance.py
```

## Inputs

`<repository-root>/experimental_data/steady_state_resonance/`

## Main outputs

- `output/fig_01_steady_state_time_series.png`
- `output/fig_02_benchmark_power_and_motion_vs_load.png`
- `output/table_steady_state_summary.tex`
- `output/summary_by_load.csv`
- `output/run_metrics.csv`

The main result is the benchmark power/motion comparison across load values. The strongest mean bypass-path power in this dataset occurs at the `9.8 ohm` external load.
