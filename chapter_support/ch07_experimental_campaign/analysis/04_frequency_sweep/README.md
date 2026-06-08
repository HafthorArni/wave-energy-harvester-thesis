# 04 — Frequency Sweep

This workflow analyses the wave-driven frequency-response tests. It combines variable-amplitude sweep data and constant-amplitude sweep data to compare power output, carriage motion, simulator tracking, and harmonic content across commanded periods.

## Run

```bash
python analyze_frequency_response.py
```

## Inputs

- `<repository-root>/experimental_data/frequency_sweep/`
- `<repository-root>/experimental_data/frequency_sweep_same_amplitude/`

## Main outputs

- `output/fig_02_frequency_response_main.png`
- `output/fig_03_constant_amplitude_summary.png`
- `output/fig_04_power_vs_reconstructed_velocity.png`
- `output/fig_05_harmonic_resonance_mechanism.png`
- `output/fig_06_constantA_carriage_fft_reconstructed_overlay.png`
- `output/table_frequency_response_constant_amplitude.tex`
- `output/summary_constant_amplitude.csv`
- `output/summary_variable_amplitude.csv`

## Technical details

- The variable-amplitude sweep combines changes in commanded amplitude and commanded period.
- The constant-amplitude sweep is the cleaner comparison for period-dependent behavior.
- The harmonic-resonance diagnostic is used to explain the local response feature near the 4.5 s period.
