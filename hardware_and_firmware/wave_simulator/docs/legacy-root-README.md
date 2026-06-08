# Wave Simulator Control Goal

## Purpose
Build a closed-loop controller for a rope-driven wave simulator so a suspended load follows a configurable vertical wave motion as accurately and repeatably as possible.

The controller should eventually support user-defined motion profiles such as different stroke lengths and frequencies. A representative target is a **1 m wave at 0.1 Hz**, but the system should not be limited to that case.

## Current Mechanical Setup
- **Motor:** 160 W, 24 V DC motor
- **Motor driver:** ZeroLAG single-channel motor driver
- **Controller:** Raspberry Pi Zero 2 W
- **Logic interface:** level converter between the Pi and the 5 V driver interface
- **Power supply:** 24 V, 17 A
- **Drum / wheel radius:** 20 cm
- **Rope drive:** the wheel pulls and releases a rope connected to a vertical load

## Position and Speed Feedback
The wheel has **24 alternating magnets** mounted around it in **N-S-N-S** order.
A **latching Hall effect sensor** reads these transitions.

Current sensing concept:
- each Hall state change corresponds to a fixed increment of rope travel
- speed is estimated from the time between transitions
- position / height is estimated by accumulating those increments with sign

In the current test code:
- Hall input is on **GPIO 21**
- the code uses **0.0523 m per Hall transition** as the travel increment
- direction is inferred from commanded motor behavior / current PWM side of neutral

## Electrical Notes
- The Hall sensor output is connected to the Raspberry Pi GPIO input
- The signal line is also pulled up to **3.3 V** with a **10 kOhm resistor**
- The Pi therefore reads a 3.3 V logic signal rather than 5 V directly

## Core Control Problem
The main challenge is that the motor command required to produce a given motion changes dramatically with load.

Examples:
- **With little or no load:** the motor may need to actively drive in both directions to create the desired up/down motion.
- **With a heavy load:** gravity changes the behavior enough that the motor may need to spend much more time pulling than releasing, maybe even only pulling.

This means the system cannot rely on fixed PWM values if it is expected to reproduce the same motion under different loading conditions.

## Current Software Status
The current Python code is still **prototype / test code**, but it already demonstrates the basic structure needed for closed-loop control:

- hardware PWM output from the Raspberry Pi
- enable control for the motor driver
- Hall-based speed and height estimation
- manual motor control for testing
- a basic wave mode with direction switching at motion limits
- an early **PID-based speed controller** for wave motion

Important details from the latest test code:
- PWM frequency is **31 kHz**
- neutral command is **50% duty cycle**
- the driver command is limited to a safe operating window
- the current wave test uses a **speed target** and switches direction at position limits
- the latest code currently tests a stroke between **0.0 m and 1.5 m** at approximately **0.2 m/s** target speed

## Control Goal
The long-term goal is to move from manual tuning and fixed PWM guesses to a controller that can:

1. track a requested wave motion accurately
2. adapt to different attached loads
3. maintain repeatable stroke length and timing
4. avoid stalling or drifting mid-stroke
5. handle asymmetric behavior between upward and downward motion
6. support configurable amplitude, stroke limits, and frequency

## What the Controller Will Likely Need To Do
A useful final controller will probably need some combination of:
- **position control** so the load reaches the correct top and bottom points
- **speed control** so motion timing matches the requested wave frequency
- **feedforward or bias compensation** to handle gravity and load-dependent imbalance
- **different control behavior in each direction** if upward and downward dynamics are not symmetric
- **safe ramping and saturation handling** so the motor does not jerk, overshoot, or wind up the controller

## Immediate Development Objective
Use the Hall sensor feedback to build a reliable closed-loop controller that can reproduce a target vertical oscillation even when the attached load changes.

In other words:
**given a requested stroke and frequency, the simulator should move the load up and down with the correct distance, timing, and repeatability without needing to manually retune PWM every time the load changes.**

## Useful References
- Hall sensor datasheet: `https://www.farnell.com/datasheets/2619483.pdf`
- ZeroLAG motor driver: `https://www.jsumo.com/zerolag-motor-driver-single-1-x-40a`

## Web Dashboard

A Streamlit dashboard is available so calibration and runtime control can be
driven from a browser UI instead of CLI commands.

### Features
- Start / stop `calibrate.py` and `controller.py` from the web UI
- Switch controller modes (disable, hold, position, velocity, wave, manual)
- Tune all key control parameters at runtime (`set <name> <value>` under the hood)
- Live telemetry plots (position, velocity, target)
- Optional telemetry logging to CSV for later analysis
- Calibration map visualisation (`calibration_map.json`) by direction + segment

### Run
```bash
pip install -r requirements.txt
streamlit run main/dashboard.py
```

Then open the URL printed by Streamlit (typically `http://localhost:8501`).

## Open Clarifications
These points still matter for final controller design:
- whether “wave amplitude” means **total peak-to-peak travel** or **center-to-peak amplitude**
- whether the final desired motion is sinusoidal, triangular, or another profile
- whether rope stretch, backlash, slip, or changing reel radius need to be modeled
- whether the Hall transition distance has already been calibrated precisely from the real mechanism
