# Wave Simulator Dashboard

A single-page motor dashboard for the Raspberry Pi Zero 2 W wave simulator.

## What it does

- Press-and-hold **Up** and **Down** controls for manual motion, using an operator-friendly **effort from neutral** scale in the UI.
- Adjustable **calibrated neutral hold** trim for heavy loads, nudged safely in **1 %** steps from the dashboard.
- Live plots for **speed** and **position**:
  - **speed** is a **windowed Hall-based estimate**
  - **position** uses Hall sensor ticks with **magnetometer-based sub-Hall interpolation** between edges
- Optional **sensor detail plots** toggle that reveals:
  - raw **Hall effect sensor transitions**
  - live **FXOS8700 magnetometer field history**
- **Wave mode** — PID controller tracking a sinusoidal position reference, with tunable:
  - amplitude and period
  - Kp, Ki, Kd gains
  - gravity feedforward and velocity feedforward
  - max effort clamp
  - live wave reference overlay on the position plot and PID output readout
- **Set current position to 0 m**
- **Upper and lower soft limits**
- **Kill motor** button with latched fault
- **Clear Fault** button to recover from a latched fault after the cause is addressed
- Browser **heartbeat watchdog**: if the page disconnects while the motor is active, the controller ramps to neutral, disables the driver, and latches a fault
- **Experiment logging** — cycle-synchronised paired CSV capture of simulator and generator data:
  - logging starts at the next **peak** or **trough** of the wave reference (selectable), so every log begins at a well-defined phase point
  - runs for a configurable number of **complete cycles** (default 6), then **auto-stops** — both simulator and generator logging end together
  - the generator ESP32 is notified at trigger time so both logs start at the same wave phase
  - each CSV row includes the current **cycle number** for easy post-processing
- **Frequency sweep** — automated stepped frequency-response characterisation:
  - configurable **start period**, **end period**, and **number of steps** (evenly spaced)
  - at each step the runner changes the wave period, waits for **settle cycles** (transient decay), then triggers a cycle-synchronised log for **log cycles**
  - period changes happen at the peak/trough with a **phase-anchor reset** of `wave_phase_time` so the position reference stays continuous and the velocity starts at zero — no jerk
  - each step produces its own CSV pair with step index and period encoded in the run ID
  - CSV rows include `sweep_step`, `sweep_total_steps`, and `sweep_period_s` columns
- Keyboard shortcuts:
  - **↑** up
  - **↓** down
  - **Space** stop
  - **K** kill

## Important control behavior

The current hardware uses **72 alternating rim magnets** around the 20 cm wheel and **two unipolar AH3390Q Hall sensors** mounted on opposite polarities — one on GPIO 21, the other on GPIO 20. Each sensor activates on 36 magnets per revolution, and because the two polarities interleave, the combined activation rate is **72 evenly-spaced tick events per revolution**, giving the same **5° per tick** and **~0.01745 m rope travel per tick** as the previous latching sensor. Only the raw-GPIO activation edges count as ticks (see `HALL_ACTIVE_LOW` in `app.py`); release edges are still traced for diagnostics but do not advance position. The backend constants are configured for this geometry, including the Hall edge timing rejection threshold that protects against bounce without discarding valid transitions at higher wheel speeds.

The wheel includes a **counterbalance** that partially offsets the weight of the load, reducing the effort required from the motor and making the up and down commands more symmetric around neutral than they would be with an unbalanced gravity load.

The dashboard treats **motion intent** separately from **PWM duty**.

The dashboard UI shows **effort from neutral** for up and down commands. For example, entering **10% up** means the backend applies **40% duty**, and entering **10% down** means it applies **60% duty**. The same neutral-centered idea is used for the **calibrated neutral hold** trim, which lets idle output sit slightly above or below 50 % duty so the motor can hold the load without drifting. Internally, the controller still uses real duty cycle values for hardware output and safety logic.

The control core keeps **motion intent** separate from duty cycle so the safety logic, Hall direction handling, and neutral transitions stay robust. In manual mode, commanded reversals are normally forced through neutral first. Two important exceptions are:

- **wave mode**, where PID output is applied directly without the neutral-first pause
- transitions into **idle hold**, where the controller may move directly into the configured hold bias instead of pausing at neutral first

The FXOS8700 is used here in **magnetometer-only mode at 800 Hz**. The software uses the **X and Y magnetometer axes** to estimate the rotating field phase produced by the wheel magnets. Once the magnetic envelope is large enough and the direction mapping has auto-calibrated over several consistent Hall ticks, the magnetometer is used to:

- refine **position** between Hall edges
- provide an independent **direction estimate**

The live **speed** plot remains Hall-based.

## Files

- `app.py` — Flask backend, control loops, sensor handling, safety logic, and simulation fallback
- `templates/index.html` — dashboard UI
- `static/style.css` — layout and styling
- `static/app.js` — frontend control logic and live plots
- `hardware.md` — hardware and control-reference notes
- `requirements.txt`

## Install

From the Raspberry Pi:

```bash
cd ~/wave_dashboard
python3 -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt
```

## Run

```bash
cd ~/wave_dashboard
source .venv/bin/activate
python3 app.py
```

Then open from another computer:

```text
http://<RASPBERRY_PI_IP>:8000
```

Example:

```text
http://192.168.1.42:8000
```

## Simulation mode

To force simulation mode manually:

```bash
WAVE_SIM_DASHBOARD_SIM=1 python3 app.py
```

The backend also falls back to simulation mode automatically if real hardware initialization fails at startup.

## Safety notes

- Idle/disconnect behavior is **EN LOW**.
- Soft limits are checked against the **zeroed displayed position**.
- The Hall sensors do **not** provide direction by themselves.
- Direction is inferred in this order:
  1. **magnetometer EMA cross-product direction detector**, once calibrated
  2. **applied motion intent**
  3. **last measured motion sign**
  4. a final **gravity-sag fallback assumption** if no better information is available
- Manual motion depends on both a browser heartbeat and repeated manual-hold updates. If those stop arriving, the command releases.
- With no physical end stops, start with conservative duty values and tight soft limits.

## Suggested first-use setup

1. Start the dashboard.
2. Press **Set Current Position = 0 m** at a safe reference point.
3. Set conservative soft limits, for example `+0.30 m` and `-0.30 m`.
4. Test manual **Up** and **Down** using low effort values.
5. Adjust **Calibrated neutral hold** if the load drifts at idle.
6. Only then try wave mode.

## Running an experiment

1. Start **wave mode** and let the system settle for several cycles.
2. In the **Experiment Logging** panel, set the **Run ID**, **Cycles to log** (default 6), and **Trigger at** (peak or trough).
3. Press **Start Experiment**. The status shows "Waiting for peak…" until the wave reference reaches the trigger point.
4. Recording runs for exactly the configured number of cycles, then auto-stops. Both the simulator CSV and the generator CSV share the same run ID.
5. Download the paired CSV files from the log list.

## Running a frequency sweep

1. Start **wave mode** at any period — the sweep will take over the period setting.
2. In the **Frequency Sweep** panel, configure:
   - **Start / End period** — the sweep direction is determined by these values (e.g., 3.0 → 1.0 s sweeps from low to high frequency)
   - **Steps** — number of discrete period points (evenly spaced)
   - **Settle cycles** — cycles to wait after each period change for transients to decay (default 4)
   - **Log cycles** — cycles to record at each step (default 6)
3. Press **Start Sweep**. The runner changes the period at each step, waits for settling, then triggers a cycle-synchronised log. Period changes happen at the peak/trough with a phase reset, so there is no reference discontinuity.
4. Each step produces its own CSV pair. The sweep panel shows progress and the current step's period.
5. Press **Stop Sweep** to abort early — any in-progress experiment is stopped cleanly.

## Optional systemd service

Create `/etc/systemd/system/wave-dashboard.service`:

```ini
[Unit]
Description=Wave Simulator Dashboard
After=network.target

[Service]
User=pi
WorkingDirectory=/home/pi/wave_dashboard
Environment=WAVE_SIM_DASHBOARD_HOST=0.0.0.0
Environment=WAVE_SIM_DASHBOARD_PORT=8000
ExecStart=/home/pi/wave_dashboard/.venv/bin/python3 /home/pi/wave_dashboard/app.py
Restart=always
RestartSec=2

[Install]
WantedBy=multi-user.target
```

Then:

```bash
sudo systemctl daemon-reload
sudo systemctl enable wave-dashboard
sudo systemctl start wave-dashboard
sudo systemctl status wave-dashboard
```

