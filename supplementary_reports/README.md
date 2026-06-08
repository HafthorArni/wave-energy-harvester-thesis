# Supporting Reports

Three standalone PDF reports that document the prototype hardware and the test platform in more depth than the thesis. They were written as self-contained engineering references, so there is some overlap with the thesis, but each goes further into construction detail, wiring, and the underlying derivations. None of them contain the experimental results or scaling analysis; those are in the thesis.

## `Magnetic_Rod_Characterization.pdf`

*Magnetic Rod Characterization and FEM Model Derivation* (8 pages)

Characterisation of the segmented magnetic rod that acts as the generator's field source. The rod is a custom OEM LinMot PL01-family slider (part `0150-2889`, built for Valka) with no public datasheet, so its geometry and magnetic properties are reverse-engineered from physical metrology and field measurements.

Covers:

- Component identification and measured geometry of the 31-magnet bucking-configuration rod.
- Radial and axial Gauss-probe field measurements and analysis of the field characteristics.
- A current-sheet (Biot–Savart) analytical model used to correct measurement artefacts and derive the effective material remanence.
- Validation against OEM specifications, including the finding of a non-standard thin-wall construction.
- The proposed FEM strategy (EMF generation and loss quantification) used in the later modelling.

Background for the Chapter 4 electromagnetic model (`chapter_support/ch04_electromagnetic_model/`).

## `Energy_harvester.pdf`

*Physical and Electrical Construction Report — Bench-Scale Internal Wave Energy Harvester Prototype* (26 pages)

Construction reference for the harvester prototype: a three-coil carriage that translates along the segmented magnetic rod, with attached masses for inertia and two elastic ropes providing the restoring force.

Covers:

- Mechanical architecture: support plates, rope anchors, the moving coil carriage, attached masses, and the elastic restoring-rope arrangement, including the static rope-length measurements and the unified strain model.
- The magnetic rod assembly and the three-coil reel/carriage: coil geometry, fabrication, and series/parallel electrical configuration.
- The onboard measurement and data-acquisition system built around an ESP32-S2 Feather, ADS1115 ADC, AH3390Q Hall sensor, and FXOS8700 IMU — differential pre-switch generator voltage, rectified voltage, shunt current, battery state, and Hall + IMU motion/translation estimation.

Companion to the firmware in `hardware_and_firmware/energy_harvester/`.

## `wave_simulator.pdf`

*Wave Simulator System Report — Rope-Driven Test Platform and Experiment Orchestrator* (29 pages)

System report for the laboratory rig that imposes controlled vertical wave motion on the harvester. A 24 V DC motor drives a rope-driven wheel, controlled by a Raspberry Pi Zero 2 W that also hosts the browser dashboard and orchestrates coupled experiments.

Covers:

- Mechanical architecture: rope-driven motion, counterbalance, and the wheel magnet layout.
- Electrical and embedded hardware: controller, the pair of oppositely oriented Hall sensors, motor driver command convention, and the FXOS8700 magnetometer (magnetometer-only at 800 Hz).
- Software architecture: backend threads, Flask API, persistent configuration, experiment logging, and the automated frequency sweep.
- The state machine (manual, idle/neutral-hold, wave, fault) and the control law for PID wave generation with feedforward.
- Hall-based odometry and magnetometer phase estimation for sub-Hall position interpolation.
- Experiment orchestration: cycle-synchronised paired logging with the networked ESP32 generator monitor.

Companion to the dashboard/control code in `hardware_and_firmware/wave_simulator/`.
