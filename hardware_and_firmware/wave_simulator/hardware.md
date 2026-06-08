# Wave Simulator – Hardware Reference

> Quick-reference for developers writing control software for the rope-driven wave simulator.

---

## 1. System Overview

A DC motor turns a drum/wheel that pulls and releases a rope, moving a suspended load vertically. The wheel includes a counterbalance that partially offsets the weight of the load, reducing the motor effort required and making the up and down commands more symmetric around neutral.

A Raspberry Pi Zero 2 W runs the dashboard and control loops, using:

- **two unipolar Hall effect sensors** (opposite-polarity pair) for edge counting
- an **FXOS8700** used as a **magnetometer** for sub-Hall position interpolation and direction estimation

---

## 2. Controller

| Detail | Value |
|---|---|
| Board | Raspberry Pi Zero 2 W |
| OS | Raspberry Pi OS (Linux) |
| Logic level | 3.3 V GPIO |

---

## 3. Motor & Driver

| Detail | Value |
|---|---|
| Motor | 160 W, 24 V DC |
| Driver | ZeroLAG single-channel (1 × 40 A) |
| Driver logic | 5 V (level converter used between Pi and driver) |
| Power supply | 24 V, 17 A |
| PWM frequency | 31 kHz |
| Neutral command | 50 % duty cycle |
| Command range | Limited in software to a safe window around 50 % |

**Motor driver behaviour used by the software:**

- **Duty < 50 %** → motor pulls rope **up**
- **Duty > 50 %** → motor drives rope **down**
- **Duty = 50 %** → neutral
- **Idle hold trim** may intentionally bias duty slightly above or below 50 % while the dashboard is in IDLE, so the motor can hold a heavy load against gravity or compensate for residual imbalance

The further the duty cycle is from 50 %, the more torque the motor applies. Because the wheel has a counterbalance, the load on the motor is more symmetric than a pure gravity load, but some asymmetry still remains depending on counterbalance match, friction, and rope angle.

---

## 4. GPIO Pin Map

| Function | GPIO | Pi Pin | Direction | Notes |
|---|---|---|---|---|
| Hardware PWM (Ch 0) | GPIO 18 | 12 | Output | 31 kHz PWM to motor driver |
| Motor enable | GPIO 23 | 16 | Output | HIGH = driver enabled |
| Hall sensor A | GPIO 21 | 40 | Input | AH3390Q — detects one magnet polarity |
| Hall sensor B | GPIO 20 | 38 | Input | AH3390Q — opposite orientation, detects other polarity |
| I²C SDA (FXOS8700) | GPIO 2 | 3 | Bidir | Magnetometer data line |
| I²C SCL (FXOS8700) | GPIO 3 | 5 | Bidir | Magnetometer clock line |

---

## 5. Hall Effect Sensors

| Detail | Value |
|---|---|
| Type | Two unipolar non-latching Hall effect sensors |
| Part | [Diodes AH3390Q](https://www.diodes.com/datasheet/download/AH3390Q.pdf) ×2 |
| Input GPIOs | A = 21, B = 20 |
| Output stage | Open-drain, operate typ. 210 G, release typ. 185 G |
| Pull-up | Internal Pi pull-up enabled in software (see `RpiHardware.start` in `app.py`). External 10 kΩ pull-ups are optional but harmless if present. |
| Magnets on wheel | 72, alternating N-S-N-S around circumference |
| Activations per revolution (combined) | 72 |
| Travel per activation | ~0.01745 m (based on 20 cm wheel radius) |

**Why two unipolar sensors:**

Each AH3390Q responds to only one magnetic pole polarity — an active-low pulse while a magnet of the correct polarity is in front of it, and an inactive output at all other times. A single sensor on its own would only activate on 36 magnets per revolution (half the rim), producing tightly paired rising/falling edges that cluster around each of its 36 active magnets rather than evenly-spaced tick events.

Mounting the second sensor flipped 180° relative to the first causes it to respond to the opposite polarity. The two sensors' activation edges therefore **interleave**, producing 72 evenly-spaced activation events per revolution — the same angular resolution as the original SS41 latching sensor.

**How it works in the current code:**

The controller treats the **activation edge** of either sensor — the raw GPIO falling edge, since the outputs are active-low — as a single tick. Release (rising) edges are still recorded on the trace for diagnostics but do not advance the position estimate. The bounce filter (`MIN_VALID_TICK_DT`) applies to the activation events, preserving the previously-supported top-speed envelope.

Crucially, a **software-side A↔B alternation rule** is applied: because the rim magnets alternate N-S-N-S, a physically-consistent rotation (in either direction) must produce strictly alternating A-B-A-B activations. If the same sensor activates twice in a row, the wheel oscillated back and forth over one magnet's detection zone without actually crossing to the adjacent magnet — a situation that occurs readily at motion reversals due to motor-torque reversal combined with rope + counterbalance + motor-inertia judder. The old latching SS41 was naturally immune to this; the unipolar AH3390Q is not, so this rule recreates the same immunity in software. Repeat-same-sensor activations are rejected and counted in the `rejected_same_sensor_activations` counter (surfaced in the status API `meta` block) — a persistently growing count is a cue to check sensor-to-magnet alignment or excessive mechanical slop at reversal points.

Configuration constants in `app.py`:

- `HALL_A_PIN = 21`, `HALL_B_PIN = 20` — pin assignments for the two sensors
- `HALL_ACTIVE_LOW = True` — set to `False` if the sensor wiring delivers active-high output instead

As before, the Hall sensors themselves do **not** provide direction. Direction is inferred using the fallback order:

1. **EMA cross-product magnetometer direction detector**, once calibrated
2. **applied motion intent**
3. **last measured motion sign**
4. final **gravity-sag fallback assumption** if no better information is available

---

## 6. FXOS8700 Magnetometer

| Detail | Value |
|---|---|
| Sensor | NXP FXOS8700CQ |
| Interface | I²C |
| I²C address | 0x1F |
| SDA | GPIO 2 |
| SCL | GPIO 3 |
| Operating mode in this repo | Magnetometer-only |
| Magnetometer polling rate | 800 Hz |

**How it is used in the current code:**

The 72 alternating magnets on the wheel create a rotating magnetic field at the sensor. The software uses the **X and Y magnetometer axes** to track the field phase with `atan2`, unwrap that phase over time, and estimate motion between Hall edges.

The magnetometer is used for two separate purposes:

1. **Sub-Hall position interpolation**
   - Hall edges remain the primary anchors.
   - Once the magnetic envelope is large enough and calibration has completed, the phase signal is used to interpolate position smoothly between Hall edges.

2. **Direction estimation**
   - The code computes an **EMA cross-product direction signal** from the filtered magnetic vector.
   - It auto-calibrates that signal against known Hall-tick motion over **several consistent Hall ticks**.
   - After calibration, it can provide the primary motion-sign estimate for Hall tick integration.

The dashboard can also show magnetometer history in the optional sensor detail plots.

---

## 7. Drum / Wheel Geometry

| Detail | Value |
|---|---|
| Radius | 20 cm (0.20 m) |
| Circumference | ~1.257 m |
| Magnets | 72, evenly spaced, alternating polarity |
| Arc per magnet | 5 ° |
| Rope travel per revolution | ~1.257 m |
| Counterbalance | Yes — partially offsets load weight |

---

## 8. Safety and Control Behaviors Relevant to Hardware

| Item | Current behavior in code |
|---|---|
| UI heartbeat timeout | 2.0 s |
| Manual hold timeout | 0.5 s |
| Soft limits | Checked against displayed zeroed position; violations latch a fault |
| Kill button | Latches a fault and disables output once neutral is reached |
| Fault recovery | Requires explicit **Clear Fault** command |
| Manual reversals | Normally forced through neutral first |
| Wave mode reversals | PID duty is applied directly; no neutral-first pause |
| Idle hold | May apply a signed effort bias around neutral while in IDLE |
| Simulation fallback | If real hardware init fails, backend falls back to simulation mode |

---

## 9. Wiring Diagram (text)

```text
 24 V / 17 A PSU
       │
       ▼
 ┌───────────┐
 │  ZeroLAG  │◄──── Level Converter ◄──── GPIO 18 (PWM)
 │  Motor    │                       ◄──── GPIO 23 (Enable)
 │  Driver   │
 └─────┬─────┘
       │
       ▼
   DC Motor ──► Drum/Wheel ──► Rope ──► Load
                   │
                   │  (72 magnets on rim)
                   │
          ┌────────┼────────┐
          │        │        │
   Hall A ──┐  Hall B ──┐  FXOS8700
  (GPIO 21) │ (GPIO 20) │  (I²C: 0x1F)
            │           │  SDA = GPIO 2
     N-pole-active  S-pole-active
     (oriented one way)  (flipped)      SCL = GPIO 3
```

