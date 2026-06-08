# Figures

This folder contains the Python script used to regenerate the Chapter 9 figures from the saved result files.

```text
generate_ch9_figures.py
output/
supplementary/candidate_parameter_views/
```

## Run

From the root of `ch08_ch09_system_model_and_scaling`:

```bash
python figures/generate_ch9_figures.py
```

or with explicit paths:

```bash
python figures/generate_ch9_figures.py --root results --out figures/output
```

The script reads only the saved CSV/JSON result files under `../results/` and writes PNG outputs to `output/`.

## Python dependencies

Install the packages listed in the root `requirements.txt`:

```bash
pip install -r requirements.txt
```

Required packages:

- `numpy`
- `pandas`
- `matplotlib`

## Output figure map

| File | Description |
|---|---|
| `fig09_01_sea_states.png` | Sea-state distribution and representative states. |
| `fig09_02_sinusoidal_screen.png` | S1/S2 sinusoidal screen. |
| `fig09_03_sinusoidal_long.png` | S2/S3 long-rerun results. |
| `fig09_04_O1_screen.png` | O1 power-first ocean screen. |
| `fig09_05_O2_screen.png` | O2 feasibility-first ocean screen. |
| `fig09_06_B1_sensitivity.png` | B1 RAO and bumper sensitivity. |
| `fig09_07_B2_failure.png` | B2 integrated bumper results. |
| `fig09_08_L1_recovery.png` | L1 load-retuning recovery. |
| `fig09_09_L1_operating_point.png` | L1 operating-point landscape. |
| `fig09_10_per_state.png` | Per-sea-state power contributions. |
| `fig09_11_combined_pareto.png` | Combined feasibility/Pareto map. |

## Supplementary candidate-parameter views

Additional static and interactive views for the 251 unique candidates behind `fig09_11_combined_pareto.png` are in:

```text
supplementary/candidate_parameter_views/
```

This supplementary folder includes the canonical candidate-parameter CSV, parameter-frequency summary, parameter-distribution plots, a candidate-parameter matrix, and an interactive HTML parallel-categories view.
