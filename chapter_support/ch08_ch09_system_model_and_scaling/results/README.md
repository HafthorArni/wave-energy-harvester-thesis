# Results

Saved outputs from the calibration, validation, scaling, ocean-screening, stroke-management, and load-tuning workflows.

These files are included so the Chapter 9 figures can be regenerated without rerunning the long MATLAB sweeps.

## Result folders

| Folder | Stage | Description |
|---|---|---|
| `00_model_calibration/01_em_replay/` | Calibration | Electromagnetic replay results and calibration files. |
| `00_model_calibration/02_coupled_validation_final_cycle_resolved/` | Validation | Final coupled-model validation against measured prototype response. |
| `00_model_calibration/03_coupled_validation_scenario_sweep/` | Diagnostic | Scenario sweep used to compare validation assumptions. |
| `01_S1_linked_mass_sinusoid/` | S1 | Linked-mass imposed-sinusoid screen. |
| `02_S2_independent_mass_sinusoid/` | S2 | Independent-mass imposed-sinusoid screen and long reruns. |
| `03_S3_long_period_sinusoid/` | S3 | Longer-period imposed-sinusoid screen and long reruns. |
| `04_O1_power_first_ocean/` | O1 | Power-first wave-follower ocean screen. |
| `05_O2_feasibility_first_ocean/run_20260512_015303/` | O2 | Final feasibility-first ocean rerun used by the Chapter 9 figures. |
| `06_B1_rao_bumper_diagnostic/` | B1 | RAO, hardening, and soft-stop sensitivity diagnostics. |
| `07_B2_integrated_bumper_ocean/run_20260513_155852/` | B2 | Integrated bumper/stroke-management ocean sweep. |
| `08_L1_dynamic_load_top_candidates/run_20260514_174808/` | L1 | Main load-tuning and dynamic-load candidate rerun. |
| `09_L1b_strict_1p8_confirmation/run_20260515_034650/` | L1b | Strict 1.8 m-envelope confirmation run. |

## Notes

- Saved logs and configuration files are retained for traceability.
- Local absolute paths in logs/configuration files have been replaced with `<project-root>` so the result package is portable.
- The `pde_cache/` folders inside L1/L1b result runs are retained because they document the lookup caches used by those runs and make reruns faster.
