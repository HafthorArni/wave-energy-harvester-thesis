# Data

Input data used by the Chapter 8/9 calibration, simulation, and figure workflows.

| Folder | Contents | Used by |
|---|---|---|
| `pde_fields/` | Exported 2-D axisymmetric PDE magnetic field maps for the segmented rod. | Model calibration and all scaled harvester simulations. |
| `sea_state/` | Surtseyjardufl sea-state NetCDF input used for the ocean-weighted scaling studies. | O1/O2/B1/B2/L1 scripts and figure generation through saved results. |

The cleaned prototype experiment logs used for electromagnetic replay and coupled-model validation are not stored in this folder. They live in the repository-level `experimental_data/` folder, shared across chapters. The calibration scripts `matlab/model_calibration/run_02_replay_em_validation.m` and `matlab/model_calibration/run_03_validate_coupled_model.m` locate that folder automatically by searching upward for a folder named `experimental_data`; set the `THESIS_EXPERIMENTAL_DATA` environment variable to override the location.

## Experimental log structure

For reference, the cleaned experiment logs in the shared `experimental_data/` folder contain paired generator-monitor and wave-simulator CSV logs where applicable:

- `wave_genmon_*.csv`: electrical/generator monitor data, including load, shunt, voltage, current, power, Hall-derived speed, translation, and battery fields.
- `wave_sim_*.csv`: wave-simulator state, including commanded/actual motion, phase, speed, control effort, Hall states, and sweep settings.
- `*_decay_test*.csv` and `feather_genmon_log_*.csv`: free-decay logs used in the damping and coupled-model calibration work.

The main experimental groups are:

```text
amplitude_sweep/
decay_experiments/
frequency_sweep/
frequency_sweep_same_amplitude/
motor_thermal_drift_diagnostic/
multi_amplitude_free_decay/
ptfe_decay_experiments/
steady_state_resonance/
```

## PDE field maps

```text
pde_fields/field_PDE_case_A_coil_window.csv
pde_fields/field_PDE_case_A_coil_window.json
pde_fields/field_PDE_case_A_full_rod.csv
pde_fields/field_PDE_case_A_full_rod.json
```

The CSV field-map columns are:

| Column | Meaning |
|---|---|
| `x` | radial coordinate `r` in mm |
| `y` | zero placeholder coordinate |
| `z` | axial coordinate in mm |
| `v1` | radial magnetic flux density `B_r` in T |
| `v2` | zero placeholder component |
| `v3` | axial magnetic flux density `B_z` in T |

The coil-window export is the main field map used by the scaled harvester model. The full-rod export is retained for validation and traceability.

## Sea-state data

```text
sea_state/AR_TS_MO_Surtseyjardufl.nc
```

This NetCDF file is used to build the representative sea-state set for the ocean-weighted scaling analysis. The MATLAB scripts read significant wave height and zero-crossing period variables from this file and apply the quality-control filtering defined in the scripts.
