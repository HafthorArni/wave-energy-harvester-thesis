# Chapter 4 — Electromagnetic Modelling and Coil Optimisation

This folder contains the scripts, exported field maps, and generated outputs used for Chapter 4 of the thesis, *Electromagnetic Modelling and Coil Optimisation*.

The workflow reconstructs the magnetic field of the segmented LinMot magnetic rod, validates the modelled field against Hall-probe measurements, and uses the validated maps to evaluate coil outer diameter and fill-factor sensitivity.

## Folder layout

```text
ch04_electromagnetic_model/
├── ansys_build_and_export.py           ANSYS Maxwell / PyAEDT field export workflow
├── matlab_build_and_export.m           MATLAB PDE Toolbox field export workflow
├── magnetic_rod_characterization.m     analytical rod-field interpretation from measurements
├── validate_and_analyze.m              field-map validation and full-rod plots
├── coil_od_analysis.m                  coil outer-diameter and fill-factor sweep
├── exports_ansys/                      precomputed ANSYS field map and metadata
├── exports_pde/                        precomputed MATLAB PDE field maps and metadata
└── output/                             generated validation and coil-optimisation outputs
```

## Reproduction workflow

Run scripts from this folder as the working directory.

1. `magnetic_rod_characterization.m` reproduces the analytical interpretation of the surface-field measurements used to determine the magnetic-rod geometry and effective remanence.
2. `ansys_build_and_export.py` can regenerate the ANSYS Maxwell field map. This requires ANSYS Electronics Desktop and PyAEDT.
3. `matlab_build_and_export.m` can regenerate the MATLAB PDE field maps. This requires MATLAB with PDE Toolbox.
4. `validate_and_analyze.m` reads `exports_ansys/` and `exports_pde/`, then writes field-validation plots and `field_validation_summary.csv` to `output/output_validate_and_analyze/`.
5. `coil_od_analysis.m` reads the exported field maps and writes the coil-OD plots and numerical summaries to `output/output_coil_OD/`.

The exported field maps are included, so steps 4 and 5 can be rerun without access to ANSYS or without rebuilding the PDE solutions.

## Main thesis outputs

| Thesis item | Generated file |
|---|---|
| FEM radial-field heatmap | `output/output_validate_and_analyze/pde_full_rod_Br_heatmap.png` |
| FEM axial/radial line scan | `output/output_validate_and_analyze/pde_full_rod_linescan.png` |
| Dual-FEM radial validation | `output/output_validate_and_analyze/validation_radial_field_dual_FEM.png` |
| Dual-FEM axial validation | `output/output_validate_and_analyze/validation_axial_field_dual_FEM.png` |
| Field-validation summary table | `output/output_validate_and_analyze/field_validation_summary.csv` |
| Coil OD optimisation figure | `output/output_coil_OD/Pmax_vs_OD_dual_FEM_with_optima.png` |
| Coil OD optimisation summary | `output/output_coil_OD/coil_od_results_summary.csv` |
| Fill-factor sensitivity figure | `output/output_coil_OD/pde_power_vs_OD_sensitivity.png` |
| Fill-factor sensitivity summary | `output/output_coil_OD/pde_fill_factor_summary.csv` |

## Notes on included exports

- `exports_ansys/` contains a representative high-resolution subsection export from ANSYS Maxwell.
- `exports_pde/` contains a coil-window export and a full-rod export from the MATLAB PDE model.
- The field maps are stored as CSV plus JSON metadata so that the downstream analysis can be rerun directly.

## Software requirements

- MATLAB for `.m` scripts.
- MATLAB PDE Toolbox for `matlab_build_and_export.m`.
- ANSYS Electronics Desktop and PyAEDT for `ansys_build_and_export.py`.
- Standard MATLAB plotting/export functions for the validation and coil-OD scripts.
