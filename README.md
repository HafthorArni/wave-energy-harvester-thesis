# Internal Wave Energy Harvester — MSc Thesis

**Design and Optimisation of an Internal Wave Energy Harvester for a Self-Powered Monitoring Buoy**

A linear electromagnetic generator that turns the motion of a floating buoy into electrical power, intended to keep a remote ocean-monitoring buoy self-powered.


Author: Hafþór Árni Hermannsson  
Institution: Reykjavík University  
Degree: MSc in Mechatronics Engineering  
Year: 2026

## Project overview

The harvester is a linear permanent-magnet generator sealed inside a monitoring buoy. As the buoy heaves, a sprung internal mass — a three-coil carriage — slides along a segmented magnet rod fixed to the structure and induces a voltage, with a long-term target of about 10 W of average electrical power to run the buoy's sensor payload.

The work covers the full mechatronic chain: selecting the architecture, reverse-engineering and modelling the magnet rod and coils, designing and building a bench-scale prototype and a rope-driven wave simulator, running an experimental campaign, and building a coupled electromechanical model that is calibrated against the measurements. The calibrated model then drives a scaling study — a simulation sweep over the main design parameters (moving mass, coil count, electromagnetic coupling, electrical load, natural frequency, and package length) under real sea states — to find what it would take for the architecture to approach the 10 W target.

![Prototype assembly (CAD)](cad/figures/assembled_prototype.jpg)

## Scope and disciplines

- **Electromagnetics** — FEM/PDE field modelling (ANSYS Maxwell, MATLAB PDE Toolbox), magnet-rod characterisation, and coil-geometry optimisation.
- **Mechanical design & CAD** — prototype carriage, elastic restoring-rope mechanism, and test-rig structure (Autodesk Fusion).
- **Embedded systems & instrumentation** — an ESP32-S2 generator monitor with ADS1115 sensing and Hall + IMU sensor fusion for motion tracking (C++ / PlatformIO).
- **Control systems** — closed-loop PID wave generation and automated test sequencing on a Raspberry Pi rig.
- **Experimental methods** — free-decay, resonance, and frequency/amplitude-sweep campaigns with paired logging.
- **Modelling & data analysis** — coupled system simulation, model calibration, and ocean-scaling studies (MATLAB, Python).

## Key results

- **Reverse-engineered and FEM-modelled the magnet rod.** The undocumented segmented LinMot rod (31 opposed magnets) was characterised from surface gaussmeter measurements and modelled in ANSYS Maxwell and MATLAB PDE Toolbox, driving the coil design to an optimum outer diameter near 48.7 mm and three 800-turn coils.
- **Built and instrumented a working bench prototype,** plus a custom coil winder and a rope-driven wave simulator (Raspberry Pi, PID-controlled) for repeatable excitation. The experimental campaign covered 6 test sets, 33 conditions, and 108 logged runs.
- **Characterised the system experimentally:** finite-amplitude natural frequency ≈ 0.83 Hz, voltage–speed constant K_emf ≈ 12.7 V·s/m, electromagnetic damping scaling as 1/R (R² ≈ 0.997), and a Coulomb-plus-viscous mechanical-loss model. The prototype produced a mean bypass-path power of ≈ 4.8 W at its best load (9.8 Ω) under resonance-region excitation.
- **Validated a coupled electromechanical model** against the measurements: with measured motion prescribed, the electromagnetic model predicted power to within ~1–2 % (mean ratio 1.013, slope 0.992); the fully coupled model reached a median power ratio of 0.941 and a median carriage-motion agreement of q_R² = 0.905.
- **Scaled the validated model to measured sea states.** The best candidate within a strict 1.8 m (man-portable) package reached ≈ 8.8 W, with 10 W-class output achievable in a larger ≈ 2.5–2.7 m package. The study concludes that the 10 W target is conditionally plausible, that stroke and packaging are the binding constraints, and that electrical-load tuning is a major final design lever.

The scaling results are model-based screening estimates; see the thesis for the full assumptions and limitations.

## Repository contents

This repository is a reproducibility and documentation archive for the thesis. It includes the thesis and supporting report PDFs, cleaned experimental data, analysis scripts, model outputs, generated figures, CAD models, wave-simulator software, and energy-harvester firmware/dashboard code.

Start with `thesis/Thesis.pdf` for the full write-up; the folders below hold the supporting material.

## Repository layout

```text
thesis/                         Thesis PDF
supplementary_reports/          Supporting report PDFs
chapter_support/                Data, scripts, and outputs grouped by thesis chapter
  ch04_electromagnetic_model/   Electromagnetic field modelling and coil optimisation
  ch05_elastic_model/           Elastic/stiffness model script
  ch07_experimental_campaign/   Analysis scripts and generated outputs (Chapter 7)
  ch08_ch09_system_model_and_scaling/
                                 System model, coupled validation, scaling studies,
                                 ocean simulations, saved results, and figures
experimental_data/              Organized experimental input data, shared across chapters
hardware_and_firmware/          Plain-file snapshots for the laboratory hardware
  wave_simulator/               Raspberry Pi wave simulator dashboard/control software
  energy_harvester/             ESP32-S2 energy harvester monitor firmware/dashboard
cad/                            CAD models (STEP + Fusion source) and render figures
```

## What is included

- Thesis PDF and supporting report PDFs.
- Chapter 4 electromagnetic modelling scripts and exported field maps.
- Chapter 5 elastic model script.
- Chapter 7 cleaned experimental logs, analysis scripts, and generated outputs.
- Chapters 8 and 9 system-model scripts, calibration outputs, ocean simulation outputs, saved sweep results, and generated figures.
- Supplementary Chapter 9 candidate-parameter views for the 251 candidates behind the combined Pareto/design-space figure.
- Plain-file snapshots of the wave simulator and energy harvester code used with the laboratory hardware.
- CAD models of the prototype (full assembly and the as-built coil reel) in STEP and Autodesk Fusion formats.

## Supporting reports

The `supplementary_reports/` folder contains three standalone PDF reports that document the prototype hardware and the test platform in more construction-level detail than the thesis. See `supplementary_reports/README.md` for the full breakdown.

- `Magnetic_Rod_Characterization.pdf` — Characterisation of the segmented LinMot magnetic rod: Gauss-probe field measurements, the analytical correction used to derive the effective remanence, and the resulting FEM modelling strategy. Background for Chapter 4.
- `Energy_harvester.pdf` — Physical and electrical construction report for the bench-scale harvester prototype: mechanical arrangement, magnetic rod and three-coil assembly, restoring ropes, and the onboard ESP32-S2 measurement electronics. Companion to `hardware_and_firmware/energy_harvester/`.
- `wave_simulator.pdf` — System report for the rope-driven wave simulator test platform: mechanics, sensing, control law, and experiment orchestration. Companion to `hardware_and_firmware/wave_simulator/`.

## CAD models

The `cad/` folder contains the prototype CAD: the full assembly and the as-built single coil reel, each in STEP (portable) and Autodesk Fusion (`.f3d`, editable) formats, plus render figures. See `cad/README.md` for details.

## Hardware and firmware snapshots

The `hardware_and_firmware/` folders are included as plain-file snapshots. Their original `.git/` histories were removed so the thesis material can be published as one clean repository.

## Chapter 9 supplementary design-space material

Additional plots and tables describing the candidate design parameters are included at:

```text
chapter_support/ch08_ch09_system_model_and_scaling/figures/supplementary/candidate_parameter_views/
```

This folder includes a CSV table with one row per unique candidate, static parameter-distribution plots, a candidate-parameter matrix, and an interactive HTML parallel-categories view.

## Software requirements

The repository contains MATLAB, Python, PlatformIO/C++, CAD, and report material. The main analysis scripts require MATLAB and Python; some electromagnetic modelling scripts require MATLAB PDE Toolbox and/or ANSYS Maxwell. Some large parameter sweeps were run with MATLAB Parallel Computing Toolbox, but saved outputs are included so that the full sweeps do not need to be rerun to inspect the results.

## Licence

The source code and analysis scripts written for this thesis repository are licensed under the MIT License. See `LICENSE`.

The thesis PDF in `thesis/` is included for reference and remains © 2026 Hafþór Hermannsson. All rights reserved unless otherwise stated in the document.

All non-code material, including documentation, generated figures, generated reports, datasets, CAD files, images, and other supporting material, remains © 2026 Hafþór Hermannsson. Reuse, redistribution, or adaptation requires permission unless a separate licence is stated.

Third-party material, software dependencies, and external tools remain under their original licences.
