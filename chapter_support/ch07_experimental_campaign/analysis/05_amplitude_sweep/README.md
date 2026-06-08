# 05 — Amplitude Sweep

This workflow analyses the fixed-period amplitude sweep. It compares commanded simulator amplitude, delivered carriage motion, reconstructed velocity, and electrical power output.

## Run

```bash
python analyze_amplitude_sweep.py
```

## Inputs

- `<repository-root>/experimental_data/amplitude_sweep/`

## Main outputs

- `output/fig_01_carriage_waveform_vs_amplitude.png`
- `output/fig_02_power_vs_amplitude.png`
- `output/fig_03_power_vs_reconstructed_velocity.png`
- `output/table_amplitude_sweep_summary.tex`
- `output/summary_by_amplitude.csv`

## Technical details

- The sweep is useful for separating simulator delivery limits from electrical power trends.
- The reconstructed velocity relation is used as a compact proxy for generator excitation strength.
