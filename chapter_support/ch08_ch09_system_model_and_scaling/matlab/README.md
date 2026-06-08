# MATLAB Scripts

This folder contains the MATLAB code used for the Chapter 8/9 model calibration, scaling studies, stroke-management studies, load-tuning studies, and shared simulator functions.

The code is written around paths relative to this folder. It should not require hard-coded local machine paths after the repository is moved or renamed.

## Expected repository layout

This folder is expected to sit at:

```text
chapter_support/ch08_ch09_system_model_and_scaling/matlab/
```

The main paths used by the scripts are resolved relative to that location:

```text
../data/pde_fields/                 PDE-derived field maps
../data/sea_state/                  Surtseyjardufl NetCDF sea-state data
../results/                         saved and newly generated result files
../../../experimental_data/       repository-level prototype experiment logs
```

The experimental-data folder is located automatically by `simulator/helpers/resolve_experimental_data_dir.m`, which walks upward from the calibration scripts until it finds `experimental_data/`. The repository root can therefore be renamed or moved without editing the MATLAB paths.

## Recommended run order

### Calibration and validation

The saved calibration outputs are already included in `../results/00_model_calibration/`. Rebuild them only when the experimental data or model-calibration settings have changed.

From this `matlab/` folder:

```matlab
% Only needed when rebuilding the PDE field maps. Requires MATLAB PDE Toolbox.
run('model_calibration/run_01_build_and_export_pde_fields.m')

% Function files: add the folder and call the functions by name.
addpath('model_calibration')
run_02_replay_em_validation
run_03_validate_coupled_model
run_04_sweep_coupled_validation_scenarios
```

`run_01_build_and_export_pde_fields.m` requires MATLAB PDE Toolbox. The exported field maps are already included in `../data/pde_fields/`, so this step is not required for regenerating figures from saved results.

### Scaling stages

The numbered top-level scripts correspond to the stage labels used in the thesis:

```matlab
run_01_S1_linked_mass_sinusoid
run_02_S2_independent_mass_sinusoid
run_03_S3_long_period_sinusoid
run_04_O1_power_first_ocean
run_05_O2_feasibility_first_ocean
run_06_B1_rao_bumper_diagnostic
run_07_B2_integrated_bumper_ocean
run_08_L1_dynamic_load_top_candidates
run_09_L1b_strict_1p8_confirmation
```

Several of the long sweeps write new reruns to timestamped subfolders under `../results/`. The saved result files included with the repository are the thesis run outputs. If a stage is rerun and later stages should consume the new outputs, update the relevant input path or copy/promote the selected new result files deliberately.

`run_05_O2_feasibility_first_ocean` defaults to a final-only resume mode that uses the saved `../results/05_O2_feasibility_first_ocean/run_20260512_003516/` screen output and writes the final rerun to a new timestamped folder. Keep that source folder in the repository unless the script is reconfigured to run the full O2 workflow from scratch.

## Simulator code

```text
simulator/simulate_scaled_harvester_v8.m
simulator/helpers/
simulator/old_versions/
```

`simulate_scaled_harvester_v8.m` is the current shared simulator. It extends the earlier v7 model with optional time-varying external-load support while preserving fixed-load behaviour when no dynamic load function is supplied.

The `old_versions/` folder is intentionally retained because the earlier sweep scripts use those simulator versions for regression checks and for consistency with the saved stage outputs. Do not delete it unless the corresponding scripts are also edited and rerun.

## MATLAB requirements

Expected MATLAB functionality:

- tables: `readtable`, `writetable`, table joins/grouping,
- JSON: `jsonencode`, `jsondecode`,
- NetCDF: `ncread`, `ncreadatt`,
- numerical integration/interpolation and plotting,
- Parallel Computing Toolbox for practical runtimes on long sweeps,
- PDE Toolbox only for rebuilding the electromagnetic field maps.

The included saved `../results/` files are the recommended way to reproduce the final thesis figures without rerunning the long sweeps.
