# Chapter 5 — Elastic Restoring-Rope Model

This folder contains the MATLAB script used to fit the elastic restoring-rope model in Chapter 5 of the thesis, *Prototype Development and Experimental Platform*.

The model converts measured hanging-mass rope-extension data into strain-normalised tension curves. It fits cubic polynomials constrained through the origin and then builds a pooled unified model for the restoring ropes.

## Contents

```text
ch05_elastic_model/
├── main_elastic_model.m
└── README.md
```

## Model form

The final fitted model has the form

```text
T(eps) = a*eps^3 + b*eps^2 + c*eps
```

where `eps = (L - L0_ref) / L0_ref` is rope strain and `T` is rope tension in newtons. The zero-load point is enforced at zero strain for each dataset.

## Input data

The measurement data are embedded directly in `main_elastic_model.m`. No external input files are required.

The script includes three measured rope-length configurations:

| Dataset tag | Approximate unloaded length | Purpose |
|---|---:|---|
| `M1` | 82 cm | Long-rope measurement set |
| `M2` | 48 cm | Intermediate-rope measurement set |
| `M3` | 36 cm | Short-rope measurement set |

## How to run

Open MATLAB, set this folder as the working directory, and run:

```matlab
main_elastic_model
```

By default, the script prints fit coefficients and fit-quality statistics to the MATLAB console and displays the figures. To export figures, set this option near the top of the script:

```matlab
SAVE_FIGURES = true;
```

The exported figures are written to `rope_model_outputs/`.

## Thesis output

The unified strain-model plot corresponds to the rope-model figure used in Chapter 5. In the thesis graphics folder, this appears as `rope_unified_model.jpg`. If the figure is regenerated from this script, use the exported `unified_strain_model.png` or `unified_strain_model.pdf` as the replacement source.

## Software requirements

- MATLAB.
- No additional MATLAB toolbox is required for the fitted model and plots.
