# Chapters 8–9 System Model and Scaling Material

This folder contains the material for the system-level modelling, coupled validation, scaling studies, stroke-management studies, load-tuning studies, and final Chapter 9 figure generation used in the thesis.

The folder holds the Chapter 8/9 modelling workflow: the MATLAB scripts, Python plotting script, PDE electromagnetic field maps, sea-state input data, saved result tables, and generated figures. The cleaned prototype experiment logs used for model calibration are not stored here; they live in the repository-level `experimental_data/` folder, shared across chapters, and the calibration scripts locate that folder automatically (see below).

## Contents

```text
data/       Input datasets used by the calibration, simulation, and figure scripts
matlab/     MATLAB calibration scripts, scaling-study scripts, and shared simulator code
results/    Saved outputs from the calibration and scaling stages
figures/    Python script for regenerating the Chapter 9 figures from saved results
```

The saved results are included so that the Chapter 9 figures can be regenerated without rerunning the long MATLAB sweeps.

## Fast figure reproduction

The fastest reproducibility check is to regenerate the Chapter 9 figures from the saved result files:

```bash
cd ch08_ch09_system_model_and_scaling
python figures/generate_ch9_figures.py
```

This writes the figures to:

```text
figures/output/
```

Optional explicit paths:

```bash
python figures/generate_ch9_figures.py --root results --out figures/output
```

Python dependencies are listed in `requirements.txt`.

## Full MATLAB workflow

The full MATLAB workflow is intentionally split into numbered scripts. The scripts write to `results/` and use paths relative to this folder, so they can be run after moving the folder into the main repository.

### 1. Model calibration and validation

```text
matlab/model_calibration/run_01_build_and_export_pde_fields.m
matlab/model_calibration/run_02_replay_em_validation.m
matlab/model_calibration/run_03_validate_coupled_model.m
matlab/model_calibration/run_04_sweep_coupled_validation_scenarios.m
```

Purpose:

- build/export PDE electromagnetic field maps,
- replay measured prototype motion through the electromagnetic model,
- calibrate the effective electromagnetic scale factor,
- validate the coupled electromechanical model against measured experiments,
- retain diagnostic validation scenarios for traceability.

The replay and coupled-validation scripts (`run_02`, `run_03`) read the cleaned prototype experiment logs from the repository-level `experimental_data/` folder. They resolve its location automatically by searching upward from the script for a folder named `experimental_data`, so the repository can be renamed or moved without editing any paths. To override the location explicitly, set the `THESIS_EXPERIMENTAL_DATA` environment variable to the folder that holds the experiment groups (`steady_state_resonance/`, `amplitude_sweep/`, ...). If no shared folder is found, the scripts fall back to a chapter-local `data/clean_experiments/` folder, so an older self-contained copy of this chapter still runs unchanged.

The final calibration products used by the scaling scripts are:

```text
results/00_model_calibration/01_em_replay/em_replay_calibration.json
results/00_model_calibration/01_em_replay/em_replay_calibration.mat
results/00_model_calibration/02_coupled_validation_final_cycle_resolved/coupled_validation_summary.json
results/00_model_calibration/02_coupled_validation_final_cycle_resolved/coupled_validation_summary.mat
```

### 2. Scaling and design-screening stages

```text
matlab/run_01_S1_linked_mass_sinusoid.m
matlab/run_02_S2_independent_mass_sinusoid.m
matlab/run_03_S3_long_period_sinusoid.m
matlab/run_04_O1_power_first_ocean.m
matlab/run_05_O2_feasibility_first_ocean.m
matlab/run_06_B1_rao_bumper_diagnostic.m
matlab/run_07_B2_integrated_bumper_ocean.m
matlab/run_08_L1_dynamic_load_top_candidates.m
matlab/run_09_L1b_strict_1p8_confirmation.m
```

Stage meanings:

| Stage | Script / result folder | Purpose |
|---|---|---|
| S1 | `01_S1_linked_mass_sinusoid` | Imposed-sinusoid screen with moving mass linked to coil count. |
| S2 | `02_S2_independent_mass_sinusoid` | Imposed-sinusoid screen where moving mass is treated as an independent design axis. |
| S3 | `03_S3_long_period_sinusoid` | Longer-period imposed-sinusoid screen and long reruns. |
| O1 | `04_O1_power_first_ocean` | Initial wave-follower ocean screen ranked primarily by power. |
| O2 | `05_O2_feasibility_first_ocean` | Feasibility-first ocean screen with stronger emphasis on package/stroke constraints. |
| B1 | `06_B1_rao_bumper_diagnostic` | RAO and idealised stroke-management diagnostic studies. |
| B2 | `07_B2_integrated_bumper_ocean` | Integrated soft-stop bumper/stroke-management ocean sweep. |
| L1 | `08_L1_dynamic_load_top_candidates` | Electrical-load retuning of selected controlled-stroke candidates. |
| L1b | `09_L1b_strict_1p8_confirmation` | Strict 1.8 m-envelope confirmation rerun for selected candidates. |

The shared current simulator is:

```text
matlab/simulator/simulate_scaled_harvester_v8.m
```

Older simulator versions are retained in `matlab/simulator/old_versions/` because several scripts use them for regression checks and historical comparison.

## MATLAB dependencies

The scripts use standard MATLAB table, JSON, plotting, ODE/integration, and NetCDF functionality. The Parallel Computing Toolbox is optional but strongly recommended for the long sweeps. The PDE Toolbox is required only if rebuilding the PDE field maps with `run_01_build_and_export_pde_fields.m`; the exported field maps are already included in `data/pde_fields/`.

The long scaling scripts can take a substantial amount of time because they evaluate many design/load/sea-state combinations. For normal review or thesis-defense material generation, use the saved `results/` files and the Python figure generator.

## Final Chapter 9 figures

| Output file | Content |
|---|---|
| `fig09_01_sea_states.png` | Representative sea-state distribution. |
| `fig09_02_sinusoidal_screen.png` | S1/S2 sinusoidal screening summary. |
| `fig09_03_sinusoidal_long.png` | S2/S3 long-rerun comparison. |
| `fig09_04_O1_screen.png` | O1 power-first ocean screen. |
| `fig09_05_O2_screen.png` | O2 feasibility-first ocean screen. |
| `fig09_06_B1_sensitivity.png` | B1 RAO and stroke-management sensitivity. |
| `fig09_07_B2_failure.png` | B2 integrated bumper screen and bottom-out behaviour. |
| `fig09_08_L1_recovery.png` | L1 load-tuning recovery. |
| `fig09_09_L1_operating_point.png` | L1 operating-point landscape. |
| `fig09_10_per_state.png` | Per-sea-state contribution for selected candidates. |
| `fig09_11_combined_pareto.png` | Combined feasibility/Pareto map across stages. |

