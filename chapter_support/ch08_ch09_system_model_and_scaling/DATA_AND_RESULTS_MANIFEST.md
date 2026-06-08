# Data and Results Manifest

This manifest gives a compact overview of the files needed to understand or reproduce the Chapter 8/9 modelling and scaling results.

## Inputs

| Path | Role |
|---|---|
| `experimental_data/` (repository-level, shared across chapters) | Cleaned prototype experiment logs for EM replay and coupled validation. Located automatically by the calibration scripts; override with the `THESIS_EXPERIMENTAL_DATA` environment variable. |
| `data/pde_fields/field_PDE_case_A_coil_window.*` | Main PDE field map used by the periodic-window electromagnetic model. |
| `data/pde_fields/field_PDE_case_A_full_rod.*` | Full-rod field map retained for validation/traceability. |
| `data/sea_state/AR_TS_MO_Surtseyjardufl.nc` | Ocean wave record used to derive representative sea states. |

## Main calibration outputs

| Path | Role |
|---|---|
| `results/00_model_calibration/01_em_replay/em_replay_calibration.json` | EM replay calibration summary used by later scripts. |
| `results/00_model_calibration/01_em_replay/em_replay_calibration.mat` | MATLAB copy of EM replay calibration data. |
| `results/00_model_calibration/02_coupled_validation_final_cycle_resolved/coupled_validation_summary.json` | Final coupled-validation summary used by scaling scripts. |
| `results/00_model_calibration/02_coupled_validation_final_cycle_resolved/coupled_validation_summary.mat` | MATLAB copy of final coupled-validation summary. |

## Main scaling result files used by the figure generator

| Stage | Key files |
|---|---|
| S1 | `results/01_S1_linked_mass_sinusoid/scaled_sweep_results.csv`, `top_scaled_candidates.csv` |
| S2 | `results/02_S2_independent_mass_sinusoid/stage1_fixed_loss_results.csv`, `final_candidates_long_reruns.csv` |
| S3 | `results/03_S3_long_period_sinusoid/final_candidates_long_reruns.csv` |
| O1 | `results/04_O1_power_first_ocean/nonlinear_screen_ocean_weighted_summary.csv` |
| O2 | `results/05_O2_feasibility_first_ocean/run_20260512_015303/final_summary.csv`, `final_per_seastate_results.csv` |
| B1 | `results/06_B1_rao_bumper_diagnostic/k3_sensitivity_summary.csv`, `bumper_sensitivity_summary.csv` |
| B2 | `results/07_B2_integrated_bumper_ocean/run_20260513_155852/final_summary.csv` |
| L1 | `results/08_L1_dynamic_load_top_candidates/run_20260514_174808/final_summary.csv`, `final_by_seastate.csv` |
| L1b | `results/09_L1b_strict_1p8_confirmation/run_20260515_034650/final_summary.csv`, `final_by_seastate.csv` |

## Figure generation

The script `figures/generate_ch9_figures.py` reads the saved result files above and writes the final `fig09_*.png` outputs to `figures/output/`.
