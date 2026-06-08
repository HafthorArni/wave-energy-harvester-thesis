# Generator Monitor — Connection and Scaling Summary

This document describes the current wiring assumptions and scaling used by the ESP32-S2 harvester monitor firmware.

## 0. Hardware and node names

### Main hardware

- **Controller:** Adafruit ESP32-S2 TFT Feather
- **Power:** (3.7 V  4400mah) battery pack through the Feather JST connector
- **Battery monitor:** LC709203F on I2C (Wire), typically address `0x0B`
- **ADC:** ADS1115 on I2C (Wire), typically address `0x48`
- **IMU:** FXOS8700 on I2C (Wire1, D6/D9), address `0x1F`
- **Hall sensor:** AH3390Q on Feather `D5`
- **Generator:** segmented magnetic rod with three identical coils

### Coil reference values

These are useful system-level reference values for the present harvester:

- number of coils: `3`
- turns per coil: about `800`
- winding length per coil: `27 mm`
- reel inner diameter: `29.2 mm`
- estimated wound outer diameter: about `45.8 mm`
- estimated wire length per coil: about `93.5 m`
- estimated DC resistance per coil: about `9.1 ohm`
- three-coil resistance in **series**: about `27.3 ohm`
- three-coil resistance in **parallel**: about `3.03 ohm`

### Node names

- **GEN_A, GEN_B:** floating generator terminals from the coil assembly
- **VBIAS:** mid-bias reference, about `1.65 V`
- **DC+:** bridge-rectifier positive output
- **DC-:** bridge-rectifier negative output, tied to system ground
- **HALL_OUT:** Hall sensor output

## 1. I2C connections

### Wire (default I2C bus — SDA/SCL)

- Feather `SDA` -> ADS1115 `SDA`
- Feather `SCL` -> ADS1115 `SCL`
- Feather `3.3 V` -> ADS1115 `VDD`
- Feather `GND` -> ADS1115 `GND`
- LC709203F is on the same I2C bus through the Feather setup

The firmware switches the Wire clock rate dynamically:

- `100 kHz` for LC709203F access
- `400 kHz` for ADS1115 access

### Wire1 (dedicated IMU I2C bus — D6/D9)

- Feather `D6` (GPIO6) -> FXOS8700 `SDA`
- Feather `D9` (GPIO9) -> FXOS8700 `SCL`
- Feather `3.3 V` -> FXOS8700 `VIN`
- Feather `GND` -> FXOS8700 `GND`

Wire1 runs at a fixed `400 kHz` and is separate from Wire, so the FXOS8700 does not share I2C transactions with the ADS1115 or LC709203F. This removes direct bus contention, although heavy CPU-side work can still affect overall timing.

## 2. Generator terminal voltage — ADS1115 AIN0/AIN1

This path measures the **signed generator voltage before the DPDT switch**, so it is available in both bypass and rectified operation.

### Mid-bias network

- `10k`: `3.3 V -> VBIAS`
- `10k`: `VBIAS -> GND`
- about `15 uF`: `VBIAS -> GND` with the capacitor positive terminal at `VBIAS`

### Signal connections

- `GEN_A -> 470k -> AIN0`
- `GEN_B -> 470k -> AIN1`
- `AIN0 -> 10k -> VBIAS`
- `AIN1 -> 10k -> VBIAS`

### Scaling

Per-side attenuation:

`10k / (470k + 10k) = 1 / 48`

Differential ADC voltage:

`Vadc_diff = V(AIN0) - V(AIN1)`

Generator voltage reconstruction used by the firmware:

`Vgen ~= 48 * Vadc_diff`

## 3. DPDT path selection

The DPDT routes both generator terminals into one of two operating paths.

### Bypass mode

- generator remains unrectified
- output goes to the external load path directly
- used for observing raw generator behavior

### Rectified mode

- `GEN_A` and `GEN_B` are routed into a bridge rectifier
- bridge output becomes `DC+` and `DC-`
- `DC-` is tied to system ground
- active return path uses the external load and shunt resistor

## 4. Rectified voltage — ADS1115 AIN2

This path monitors the rectified voltage through a divider across `DC+` and `DC-`.

### Connections

- `DC+ -> 220k -> node -> 10k -> GND`
- `AIN2 -> divider node`

### Scaling

Divider factor:

`(220k + 10k) / 10k = 23`

Rectified voltage reconstruction used by the firmware:

`Vrect ~= 23 * V(AIN2)`

## 5. Rectified shunt current — ADS1115 AIN3

This path is used when the shunt is installed in the return path.

### Connections

Active path:

`DC+ -> load -> shunt -> DC- / GND`

Voltage sensing:

- `AIN3` measures the node at the top of the shunt
- a small series resistor to `AIN3` may be present as input protection; this does not change the intended scaling at the ADC input

### Scaling

Let `Rshunt` be the configured shunt resistance.

- `Vshunt = V(AIN3)`
- `Ishunt = Vshunt / Rshunt`

With the default `0.2 ohm` shunt:

- `Ishunt = 5 * V(AIN3)`

## 6. External load and configured values

The firmware treats the external electrical path through two configurable values:

- `Rload`, default `10.0 ohm`
- `Rshunt`, default `0.2 ohm`

These values can be changed from the dashboard or through `/config`.

## 7. Derived current estimate used in firmware

The current firmware computes a simple estimate `Iest` using only the configured external-path resistance.

### Bypass mode

- `Iest = Vgen_rms / (Rload + Rshunt)`

### Rectified mode

- `Iest = Vrect / (Rload + Rshunt)`

## 8. Hall sensor — AH3390Q on Feather D5

### Connections

- `AH3390Q VCC -> 3.3 V`
- `AH3390Q GND -> GND`
- `AH3390Q OUT -> D5`
- D5 uses a pull-up to `3.3 V`

### Output behavior used by the firmware

- the sensor output is treated as **active-low**
- the firmware interrupt is attached on **`CHANGE`**
- both rising and falling edges are counted
- duplicate interrupts at the same logic level are ignored
- each edge is assigned a direction using fused logic that combines phase direction with magnetometer position excursion from the last accepted edge
- a large magnetometer excursion can override stale direction near reversals
- the firmware maintains a signed absolute position from the direction-aware edge counting

### Motion scaling

The current speed estimate uses:

- `0.03 m per counted edge`

System-level logic for that value:

- one magnet plus spacer section is `23 mm + 7 mm = 30 mm`
- the rod has a `60 mm` full magnetic period
- the Hall output changes state twice over one full period
- therefore one counted transition corresponds to `30 mm = 0.03 m`

### Speed outputs

The firmware reports both:

- **average speed**, from counted edges over the statistics window
- **instantaneous speed**, from the time between the most recent edges

## 9. FXOS8700 IMU — translation measurement

### Connections

- `FXOS8700 SDA -> D6` (GPIO6, Wire1)
- `FXOS8700 SCL -> D9` (GPIO9, Wire1)
- `FXOS8700 VIN -> 3.3 V`
- `FXOS8700 GND -> GND`
- I2C address: `0x1F`

### Sensor configuration

- Mode: hybrid (magnetometer + accelerometer in one read)
- Output data rate: `400 Hz`
- Accelerometer range: `2G`
- Magnetometer output: micro-Tesla (uT)
- Accelerometer output: m/s^2 (raw, includes gravity)

### Rod axis mapping

The FXOS8700 is mounted on the carriage with its Y axis aligned along the magnetic rod translation direction. The magnetometer X and Y channels see a sinusoidal field pattern from the bucking-magnet rod, and their phase angle tracks the carriage position within each 60 mm magnetic period.

### Translation algorithm

The firmware fuses the FXOS8700 magnetometer with the Hall sensor edges:

1. **Magnetometer phase tracking**: `atan2(y_norm, x_norm)` of the centered/normalized magnetometer signal is unwrapped to give continuous sub-edge position. A min/max envelope auto-calibrates the center and amplitude once sufficient motion is observed.

2. **Prediction-corrected unwrapping**: at higher carriage speeds, the phase step between consecutive samples can approach pi. The algorithm uses the current velocity estimate to predict the expected phase step, and corrects the unwrapping when the raw step disagrees with the prediction by more than pi.

3. **Hall edge fusion**: each Hall sensor edge corresponds to exactly 30 mm of travel. When an edge is accepted, the magnetometer position is re-anchored to the discrete Hall position.

4. **Reversal handling**: near turnarounds, the direction estimate can lag briefly. The fusion logic therefore also uses the magnetometer excursion relative to the last accepted Hall edge, including a large-delta override, to improve edge direction assignment.

5. **Gravity subtraction**: the FXOS8700 reports raw acceleration including gravity. A slow IIR filter (alpha = 0.001) tracks the DC gravity component, and linear acceleration is computed as raw minus gravity. This is used for stationary detection and velocity decay.

### Translation outputs

- `translation_cm`: continuous fused position estimate (cm), available in `/data` JSON and CSV log
- `translation_avg_speed_mps`: windowed average speed from Hall edges (m/s)

## 10. ADS1115 service model

The ADC now runs as a non-blocking round-robin conversion cycle at `860 SPS` total.

Conversion order:

1. differential `AIN0/AIN1` for `Vgen`
2. `AIN2` for `Vrect`
3. `AIN3` for `Vshunt`

This gives a current effective per-slot update rate of about:

- `860 / 3 ≈ 287 SPS`

with all three measurement slots active in the cycle.

## 11. Battery monitor

The Feather battery state is read through the LC709203F.

Reported values:

- battery voltage
- battery percentage

Battery polling is intentionally slow compared with the ADC and IMU paths.

## 12. Optional current-proxy sensor

A WPSE355 current sensor may be present in the hardware as an optional pre-DPDT current-proxy path.

Typical documented connection:

- `WPSE355 S -> A5`
- `WPSE355 - -> GND`
- one generator lead passes through the sensor opening

Reference scale from the sensor documentation:

- sensitivity about `0.4 V/A`
- nominal estimate `I ~= V(A5) / 0.4`

This path is **not currently sampled or exposed** by the present firmware/dashboard.
