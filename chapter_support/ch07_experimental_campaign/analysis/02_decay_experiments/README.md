# 02 — Load-Dependent Free-Decay Experiments

This workflow analyses the load-dependent free-decay campaign. It extracts damping ratios, damped frequencies, equivalent damping coefficients, bypass-path energy, and voltage-speed estimates of `K_emf`.

## Run

```bash
python decay_analysis.py
python kemf_analysis.py
```

## Inputs

- `<repository-root>/experimental_data/decay_experiments/`

The electrical damping and voltage-speed calculations use the same coil-resistance convention as the main report: three `9.1 ohm` coils in parallel, represented in the scripts as `9.1 / 3 ohm`.

## Main outputs

- `output/fig_free_decay_core_validation.png`
- `output/fig_damping_decomposition.png`
- `output/free_decay_summary_table.tex`
- `output/damping_decomposition_table.csv`
- `output/damping_fit_summary.csv`
- `output/fig_kemf_voltage_speed.png`
- `output/fig_kemf_comparison.png`
- `output/kemf_by_load.csv`

## Technical details

- The loaded low-resistance cases are heavily damped, so fitted damping ratios should be treated as approximate curve-fit estimates.
- `p_bypass` is bypass-path dissipated power.
- The open-circuit runs provide the finite-amplitude experimental natural-frequency reference.
