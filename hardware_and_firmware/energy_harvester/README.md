# Energy Harvester Dashboard

ESP32-S2 + ADS1115 firmware for the bench-scale internal wave energy harvester. The system measures generator voltage before switching, rectified voltage and shunt current after the rectifier, Hall-based carriage speed, and battery state. It serves a browser dashboard over Wi-Fi and can also receive experiment metadata so harvester logs can be aligned with the external wave simulator.

## What this firmware does

- Measures the **signed generator terminal voltage** before the DPDT path selection
- Measures **rectified voltage** and **shunt current** through the ADS1115 measurement cycle
- Computes derived quantities such as:
  - `Vgen_rms`
  - `Vgen_pk`
  - `Ishunt`
  - `Iest`
  - `P_rect`
  - `P_bypass`
  - Hall-based average and instantaneous speed
  - Continuous carriage translation (magnetometer phase + Hall edge fusion)
- Shows live data on the Feather TFT when TFT output is enabled
- Hosts a browser dashboard with plots, controls, TFT enable/disable control, and CSV export
- Automatically disables the Feather TFT while browser logging is active to preserve translation timing
- Accepts experiment metadata such as `run_id`, commanded amplitude, period, and repeat index

## Main hardware

- **Controller:** Adafruit ESP32-S2 TFT Feather
- **ADC:** ADS1115 on I2C (Wire), typically address `0x48`
- **Battery monitor:** LC709203F on I2C (Wire), address `0x0B`
- **IMU:** FXOS8700 on I2C (Wire1, GPIO6/GPIO9), address `0x1F` — 400 Hz hybrid magnetometer + accelerometer
- **Hall sensor:** AH3390Q on Feather `D5`
- **Generator:** segmented magnetic rod with a three-coil carriage
- **Default external load value in firmware/dashboard:** `10.0 ohm`
- **Default shunt value in firmware/dashboard:** `0.2 ohm`

## Measurement architecture

### 1. Generator voltage, always before the DPDT switch

The generator terminals `GEN_A` and `GEN_B` are measured through a biased differential front-end on ADS1115 `AIN0/AIN1`.

- `GEN_A -> 470k -> AIN0`
- `GEN_B -> 470k -> AIN1`
- `AIN0 -> 10k -> VBIAS`
- `AIN1 -> 10k -> VBIAS`
- `VBIAS` is generated from a `10k / 10k` divider from `3.3 V` to GND and filtered with about `15 uF`

Scaling used in code:

- per-side attenuation: `10k / (470k + 10k) = 1/48`
- `Vgen ~= 48 * (V(AIN0) - V(AIN1))`

This preserves the **signed pre-rectifier waveform** in both operating modes.

### 2. Rectified voltage

In rectified mode, `DC+` is monitored by ADS1115 `AIN2` through a fixed divider:

- `DC+ -> 220k -> node -> 10k -> GND`
- `AIN2 -> divider node`

Scaling used in code:

- `Vrect ~= 23 * V(AIN2)`

### 3. Shunt current

		
In rectified mode, the current is measured through the low-side shunt on ADS1115 `AIN3`.

- active path: `DC+ -> load -> shunt -> DC- / GND`
- `AIN3` monitors the node at the top of the shunt

Scaling used in code:

- `Ishunt = Vshunt / Rshunt`
- with the default `0.2 ohm` shunt: `Ishunt = 5 * V(AIN3)`

### 4. Hall-based speed

The AH3390Q output is treated as **active-low** and the firmware counts **both signal edges** on `D5`.

The motion scaling used by the code is:

- `0.03 m per counted edge`

This comes from the rod geometry used in the project:

- one magnet section plus spacer: `23 mm + 7 mm = 30 mm`
- one full magnetic period: `60 mm`
- the Hall output changes state twice per full period
- therefore one counted transition corresponds to `30 mm = 0.03 m`

The firmware reports both:

- **windowed average speed** from counted edges over the stats window
- **instantaneous speed** from the time since the last edge

### 5. Translation measurement (FXOS8700 + Hall fusion)

The carriage position along the magnetic rod is measured by fusing the FXOS8700 magnetometer with the Hall sensor edges. The FXOS8700 runs on a dedicated I2C bus (Wire1 on GPIO6/GPIO9) at 400 Hz, separate from the ADS1115 bus.

The algorithm works as follows:

- The magnetometer X and Y axes see a sinusoidal field pattern as the carriage moves along the rod. The phase angle from `atan2(y_norm, x_norm)` is unwrapped to give a continuous position estimate.
- The center and amplitude of the magnetic field are auto-calibrated from a running min/max envelope once the carriage has moved enough to span about 40% of the signal range.
- Before calibration, the code uses `center=(0,0)` with nominal amplitudes so the phase estimate is stable from power-on.
- Phase updates are gated on the normalized signal radius to prevent noise accumulation.
- A prediction-corrected unwrapping step uses the current velocity estimate to resolve ±π ambiguity at higher speeds.
- Hall sensor edges provide discrete 30 mm anchors that periodically re-align the magnetometer phase.
- Hall edge direction is assigned using the filtered direction estimate together with the magnetometer position excursion from the last accepted edge, including a large-excursion override that improves reversal handling.
- The FXOS8700 provides raw acceleration including gravity. A slow IIR filter extracts the gravity component, and the linear acceleration is used for stationary detection.

The translation output `translation_cm` is available in the `/data` JSON, the dashboard translation chart, and the CSV log. The position can be zeroed via the dashboard button or the `/zero` endpoint.

## Operating modes

### Bypass mode

The generator remains unrectified and the dashboard shows the raw signed generator waveform.

Derived estimate used in firmware:

- `Iest = Vgen_rms / (Rload + Rshunt)`
- `P_bypass = Vgen_rms * Iest`

### Rectified mode

The generator is routed through a bridge rectifier and the dashboard shows `Vrect`, `Vshunt`, and `Ishunt`.

Derived values used in firmware:

- `Iest = Vrect / (Rload + Rshunt)`
- `P_rect` is computed from sampled `Vrect * Ishunt` and averaged over the stats window

## Important note about `Iest`

`Iest` is a **simple external-path estimate** based on the configured load and shunt values only.

It does **not** include the generator coil internal resistance, even though the harvester itself has known internal resistance values. For reference, the three-coil assembly is approximately:

- **series:** `27.3 ohm`
- **parallel:** `3.03 ohm`

Those values are useful for system interpretation, but they are **not currently included** in the firmware's `Iest` calculation.

## Sampling behavior

Current timing and measurement behavior in the code:

- ADS1115 data rate: `860 SPS`
- ADS1115 service model: **non-blocking round-robin conversion cycle**
- ADS1115 conversion order:
  - differential `AIN0/AIN1` for `Vgen`
  - `AIN2` for `Vrect`
  - `AIN3` for `Vshunt`
- effective update rate per ADC slot: about `860 / 3 ≈ 287 SPS` when all three measurement slots are active in the cycle
- FXOS8700 magnetometer + accelerometer: `400 Hz` on dedicated `Wire1` bus
- battery update period: `15 s`
- derived-statistics window: `500 ms`
- TFT refresh target: `50 ms` when TFT output is enabled and logging is inactive

The code uses two independent I2C buses:

- **Wire** (default SDA/SCL): ADS1115 at `400 kHz`, LC709203F at `100 kHz` with dynamic switching
- **Wire1** (GPIO6/GPIO9): FXOS8700 at `400 kHz`

The separate buses remove direct I2C contention between the IMU and ADS1115/LC709203F, although overall CPU load still matters for real-time translation performance.

## TFT behavior

The Feather TFT can be controlled from the browser dashboard.

- The dashboard can enable or disable the TFT explicitly.
- The firmware keeps track of the user TFT preference.
- While browser-side logging is active, the TFT is forced off automatically.
- When logging stops, the TFT returns to the user-selected state.

This behavior is used to reduce display-related timing load during data capture.

## Network behavior

On startup the firmware first tries to join the configured Wi-Fi network in station mode. If that fails, it starts its own fallback access point.

- **STA mode:** connects to the configured SSID/password
- **Fallback AP:** `FeatherGenMon`
- **mDNS hostname:** `http://feather-genmon.local/`

The serial monitor also prints the active URL.

## Browser dashboard

The dashboard includes:

- live status cards
- voltage, current, translation, and power plots
- zero position button for translation
- TFT enable/disable button
- mode selection (`bypass` / `rectified`)
- editable load and shunt values
- experiment metadata display
- browser-side logging and CSV export
- visible-time power summary for the power chart

### Logging behavior

Logging is done in the **browser**, not on the Feather filesystem.

Each logged row includes fixed columns such as:

- receive timestamps from the PC/browser
- device time `t_ms`
- experiment state and metadata
- mode, load, and shunt values
- voltage/current/power values
- Hall edge totals and speed values
- translation position and average speed
- battery values

The CSV schema is fixed and mode-specific fields are left blank when not applicable.

While browser logging is active, the browser sends a periodic heartbeat to the device so the firmware can keep the TFT disabled during the logging session.

## Experiment coordination

The firmware can be driven manually from the dashboard or by another system such as the external wave simulator.

Supported experiment metadata:

- `run_id`
- `amplitude_cmd_m`
- `period_cmd_s`
- `repeat_idx`

This makes it possible to align harvester measurements with simulator-side logs.

## HTTP endpoints

### `GET /`
Serves the dashboard page.

### `GET /data`
Returns the current measurement snapshot as JSON.

### `GET /zero`
Zeroes the translation position estimate. The current carriage position becomes the new origin.

### `GET /tft`
Reads or updates the TFT user-enabled state.

Accepted query parameter:

- `enable=1` or `enable=0`

### `GET /logging`
Updates the device-side logging-active state used to force the TFT off during browser logging.

Accepted query parameter:

- `active=1` or `active=0`

### `GET /config`
Reads or updates mode/load/shunt configuration.

Accepted query parameters:

- `mode=bypass` or `mode=rectified`
- `load=` or `rload=`
- `shunt=` or `rshunt=`

### `GET /experiment/status`
Returns the current experiment metadata and whether an experiment is active.

### `GET /experiment/start`
Starts an experiment state and stores metadata.

Accepted query parameters:

- `run_id=`
- `amp=` or `amplitude=` or `amplitude_cmd_m=`
- `period=` or `period_cmd_s=`
- `repeat=` or `repeat_idx=`

### `GET /experiment/stop`
Clears the current experiment state.

## Optional hardware not currently used by the firmware

A WPSE355 current sensor is documented in the wiring notes as an optional analog current-proxy path on `A5`. That path is not currently sampled or exposed by the present firmware/dashboard.

## Companion document

For the exact wiring, node names, resistor values, and measurement scaling, see **`connections.md`**.
