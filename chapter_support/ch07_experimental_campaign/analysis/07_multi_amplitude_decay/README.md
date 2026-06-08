# 07 — Multi-Amplitude Open-Circuit Decay

This workflow analyses open-circuit free-decay runs at several release amplitudes. It is the main dataset for amplitude-dependent natural-frequency and mechanical-loss decomposition.

## Run

```bash
python analyze_multi_amplitude_decay.py
```

Optional overrides:

```bash
python analyze_multi_amplitude_decay.py --base-dir PATH --output-dir PATH
```

## Inputs

`<repository-root>/experimental_data/multi_amplitude_free_decay/`

All files in this dataset are processed as open-circuit decay records, even where logger metadata still contains load or bypass-mode values.

## Main outputs

- `output/summary_by_amplitude.csv`
- `output/table_multi_amplitude_decay_summary.tex`
- `output/fig_02_summary_vs_amplitude.png`
- `output/fig_06_coulomb_viscous_decomposition.png`
- `output/fig_07_cycle_resolved_coulomb_fit.png`
- `output/cycle_resolved_coulomb_viscous_fit.csv`
- `output/table_cycle_resolved_coulomb_viscous_fit.tex`

The cycle-resolved Coulomb-plus-viscous fit gives the mechanical-loss partition used in later coupled validation.
