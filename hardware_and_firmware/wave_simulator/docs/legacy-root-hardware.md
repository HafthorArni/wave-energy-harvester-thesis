# Wave Simulator – Hardware Reference

> Quick-reference for developers writing control software for the rope-driven wave simulator.

---

## 1. System Overview

A DC motor turns a drum/wheel that pulls and releases a rope, moving a suspended load vertically. A Raspberry Pi Zero 2 W closes the control loop using a Hall effect sensor and an IMU mounted at the wheel.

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
| Driver logic | 5 V (level converter sits between Pi and driver) |
| Power supply | 24 V, 17 A |
| PWM frequency | 31 kHz |
| Neutral command | 50 % duty cycle |
| Command range | Limited to a safe window around 50 % (exact bounds set in software) |

**Motor driver behaviour:**

- **Duty < 50 %** → motor pulls rope **up** (lifts the load)
- **Duty > 50 %** → motor drives rope **down** (lowers the load)
- **Duty = 50 %** → motor stopped (neutral)

The further the duty cycle is from 50 %, the more torque the motor applies. The required commands are highly load-dependent: with a heavy load, gravity assists the downward stroke, so both up and down commands may sit below 50 % (pulling hard to lift, pulling gently to control descent). With little or no load, the commands straddle neutral — below 50 % to pull up, above 50 % to actively push down. The controller must account for this asymmetry.

---

## 4. GPIO Pin Map

| Function | GPIO | Pi Pin | Direction | Notes |
|---|---|---|---|---|
| Hardware PWM (Ch 0) | GPIO 18 | 12 | Output | 31 kHz PWM to motor driver (via level converter) |
| Motor enable | GPIO 23 | 16 | Output | HIGH = driver enabled |
| Hall effect sensor | GPIO 21 | 40 | Input | Latching Hall sensor, 10 kΩ pull-up to 3.3 V |
| I²C SDA (IMU) | GPIO 2 | 3 | Bidir | FXOS8700 data line |
| I²C SCL (IMU) | GPIO 3 | 5 | Bidir | FXOS8700 clock line |

---

## 5. Hall Effect Sensor

| Detail | Value |
|---|---|
| Type | Latching Hall effect sensor |
| Datasheet | [Farnell 2619483](https://www.farnell.com/datasheets/2619483.pdf) |
| Input GPIO | 21 |
| Pull-up | 10 kΩ to 3.3 V (already wired) |
| Magnets on wheel | 24, alternating N-S-N-S around circumference |
| Transitions per revolution | 24 (one per magnet boundary) |
| Travel per transition | 0.0523 m (based on 20 cm drum radius) |

**How it works:** Each magnet boundary crossing toggles the sensor output. Software counts transitions and multiplies by the travel increment to estimate rope position. Speed is derived from the time between transitions. Direction is inferred from the currently commanded motor direction.

---

## 6. IMU – FXOS8700

| Detail | Value |
|---|---|
| Sensor | NXP FXOS8700CQ (6-axis: accelerometer + magnetometer) |
| Interface | I²C |
| I²C address | 0x1F |
| Mounting location | At the wheel, same location as the Hall sensor |
| SDA | GPIO 2 |
| SCL | GPIO 3 |

**Use in control:**

- **Magnetometer** – The 24 alternating magnets on the wheel create a rotating magnetic field at the sensor. The IMU is oriented so that the **X axis** has the strongest magnetic response to the wheel magnets — only the X-axis magnetometer reading is needed for wheel position sensing. The magnetometer can resolve finer wheel position between Hall transitions, enabling higher-resolution position and velocity estimates.

---

## 7. Drum / Wheel

| Detail | Value |
|---|---|
| Radius | 20 cm (0.20 m) |
| Circumference | ~1.257 m |
| Magnets | 24, evenly spaced, alternating polarity |
| Arc per magnet | ~15 ° |
| Rope travel per revolution | ~1.257 m |

---

## 8. Wiring Diagram (text)

```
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
                   │  (24 magnets on rim)
                   │
          ┌────────┴────────┐
          │                 │
   Hall Sensor        FXOS8700 IMU
   (GPIO 21)          (I²C: 0x1F)
   10 kΩ → 3.3 V      SDA = GPIO 2
                       SCL = GPIO 3
```

---