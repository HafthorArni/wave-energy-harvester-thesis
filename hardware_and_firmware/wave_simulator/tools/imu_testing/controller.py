#!/usr/bin/env python3
"""
Wave Simulator – Runtime Controller
====================================

Loads the calibration map produced by calibrate_wheel.py and runs a real-time
control loop that fuses Hall sensor edges with magnetometer interpolation for
high-resolution wheel position and velocity estimation.

Position model:
    Total position = (revolution * 24 + segment + fractional) * travel_per_transition
    Where:
        revolution  — full turn count (from Hall edge counting)
        segment     — 0–23 (from Hall edge counting)
        fractional  — 0.0–1.0 (from magnetometer lookup within current segment)

Velocity estimation:
    Primary: differentiated position with a low-pass filter.
    Cross-check: time between Hall transitions for coarse velocity.

Control modes:
    DISABLED  — driver off, no output
    HOLD      — driver enabled at neutral (dynamic braking)
    POSITION  — closed-loop position control (PID)
    VELOCITY  — closed-loop velocity control (PI)
    WAVE      — follows a sine-wave position trajectory
    MANUAL    — direct duty cycle command (for testing)

Usage:
    sudo python3 controller.py

    (requires pigpiod running and calibration_map.json present)
"""

import json
import math
import signal
import sys
import time
import threading
from dataclasses import dataclass, field
from enum import Enum, auto
from pathlib import Path
from typing import Optional

try:
    import pigpio
    import smbus2
except ImportError as exc:
    print(f"Missing library: {exc}")
    sys.exit(1)


# ===========================================================================
# HARDWARE CONSTANTS (must match calibrate_wheel.py)
# ===========================================================================

PWM_GPIO        = 18
ENABLE_GPIO     = 23
PWM_FREQUENCY   = 31000
PWM_NEUTRAL     = 500_000

HALL_GPIO       = 21
MAGNETS         = 24

I2C_BUS         = 1
IMU_ADDR        = 0x1F

# FXOS8700 registers (subset needed for runtime)
FXOS_M_OUT_X_MSB = 0x33
FXOS_M_CTRL_REG1 = 0x5B
FXOS_M_CTRL_REG2 = 0x5C
FXOS_CTRL_REG1   = 0x2A
FXOS_WHO_AM_I    = 0x0D
FXOS_WHO_AM_I_VAL = 0xC7


# ===========================================================================
# CONTROLLER SETTINGS
# ===========================================================================

# Main control loop rate
CONTROL_LOOP_HZ = 200          # 200 Hz = 5 ms period
CONTROL_LOOP_DT = 1.0 / CONTROL_LOOP_HZ

# Magnetometer read rate (can be faster than control loop;
# we read in the control loop so this is effectively CONTROL_LOOP_HZ)
# If you want faster mag reads, run them in a separate thread.

# Position PID gains (tune for your system!)
POS_KP = 5.0
POS_KI = 0.5
POS_KD = 1.0
POS_INTEGRAL_LIMIT = 20.0     # Clamp integral windup (% motor command)

# Velocity PI gains
VEL_KP = 3.0
VEL_KI = 1.0
VEL_INTEGRAL_LIMIT = 15.0

# Motor command limits (% away from neutral, same convention as calibration)
MAX_MOTOR_CMD_PERCENT = 50.0
MIN_MOTOR_CMD_PERCENT = 1.0

# PWM ramping (per control loop tick)
PWM_RAMP_STEP = 5000           # pigpio duty units per tick

# Velocity estimation low-pass filter coefficient (0–1, lower = more smoothing)
VELOCITY_ALPHA = 0.3

# Wave mode defaults
WAVE_AMPLITUDE_M = 0.15        # ±15 cm
WAVE_PERIOD_S = 3.0            # 3-second wave period

# Status print interval
STATUS_INTERVAL_S = 0.25

TUNABLES = {
    "pos_kp": "POS_KP",
    "pos_ki": "POS_KI",
    "pos_kd": "POS_KD",
    "pos_integral_limit": "POS_INTEGRAL_LIMIT",
    "vel_kp": "VEL_KP",
    "vel_ki": "VEL_KI",
    "vel_integral_limit": "VEL_INTEGRAL_LIMIT",
    "max_motor_cmd_percent": "MAX_MOTOR_CMD_PERCENT",
    "min_motor_cmd_percent": "MIN_MOTOR_CMD_PERCENT",
    "pwm_ramp_step": "PWM_RAMP_STEP",
    "velocity_alpha": "VELOCITY_ALPHA",
    "wave_amplitude_m": "WAVE_AMPLITUDE_M",
    "wave_period_s": "WAVE_PERIOD_S",
    "status_interval_s": "STATUS_INTERVAL_S",
}


# ===========================================================================
# ENUMS & DATA
# ===========================================================================

class ControlMode(Enum):
    DISABLED = auto()
    HOLD     = auto()
    POSITION = auto()
    VELOCITY = auto()
    WAVE     = auto()
    MANUAL   = auto()


@dataclass
class WheelState:
    """Complete estimated state of the wheel."""
    # Coarse tracking (Hall-based)
    segment: int = 0
    revolution: int = 0
    total_transitions: int = 0
    hall_direction: int = 1          # Last known direction from motor command

    # Fine position (fused)
    fractional: float = 0.0          # 0.0–1.0 within current segment
    position_m: float = 0.0          # Continuous rope position in meters
    velocity_mps: float = 0.0        # Estimated velocity in m/s

    # Raw
    last_mag_x: float = 0.0
    last_hall_level: Optional[int] = None
    last_hall_time: float = 0.0
    hall_velocity_mps: float = 0.0   # Coarse velocity from Hall timing

    # Index tracking
    index_seen: bool = False


@dataclass
class PIDState:
    """PID controller state with anti-windup."""
    integral: float = 0.0
    last_error: float = 0.0
    last_time: float = 0.0

    def reset(self):
        self.integral = 0.0
        self.last_error = 0.0
        self.last_time = 0.0


# ===========================================================================
# IMU (minimal runtime driver)
# ===========================================================================

class FXOS8700Runtime:
    """Lightweight IMU driver for runtime mag reads."""

    MAG_UT_PER_LSB = 0.1

    def __init__(self):
        self.bus = smbus2.SMBus(I2C_BUS)

    def init(self):
        who = self.bus.read_byte_data(IMU_ADDR, FXOS_WHO_AM_I)
        if who != FXOS_WHO_AM_I_VAL:
            raise RuntimeError(f"FXOS8700 not found (got 0x{who:02X})")

        self.bus.write_byte_data(IMU_ADDR, FXOS_CTRL_REG1, 0x00)
        time.sleep(0.01)
        self.bus.write_byte_data(IMU_ADDR, FXOS_M_CTRL_REG1, 0b00011111)
        self.bus.write_byte_data(IMU_ADDR, FXOS_M_CTRL_REG2, 0b00100000)
        self.bus.write_byte_data(IMU_ADDR, FXOS_CTRL_REG1, 0b00000101)
        time.sleep(0.05)

    def read_mag_x(self) -> float:
        data = self.bus.read_i2c_block_data(IMU_ADDR, FXOS_M_OUT_X_MSB, 2)
        raw = (data[0] << 8) | data[1]
        if raw >= 32768:
            raw -= 65536
        return raw * self.MAG_UT_PER_LSB

    def close(self):
        try:
            self.bus.write_byte_data(IMU_ADDR, FXOS_CTRL_REG1, 0x00)
        except Exception:
            pass
        self.bus.close()


# ===========================================================================
# CALIBRATION MAP LOADER
# ===========================================================================

class CalibrationMap:
    """
    Loads and queries the calibration map.

    The map contains a resampled magnetometer curve for each of the 24 segments,
    for both forward and reverse directions. Given a segment ID and a mag_x
    reading, this class finds the fractional position within that segment by
    searching for the closest match on the calibration curve.
    """

    def __init__(self, path: str = "calibration_map.json"):
        with open(path, "r") as f:
            self.data = json.load(f)

        self.metadata = self.data["metadata"]
        self.resolution = self.metadata["map_resolution"]
        self.index_segment = self.data.get("index_segment")
        self.travel_per_transition = self.metadata["travel_per_transition_m"]

        # Parse curves into lists of floats for fast lookup
        self.forward_curves: dict[int, list[float]] = {}
        self.reverse_curves: dict[int, list[float]] = {}

        for seg_str, seg_data in self.data["forward"].items():
            self.forward_curves[int(seg_str)] = seg_data["curve"]

        for seg_str, seg_data in self.data["reverse"].items():
            self.reverse_curves[int(seg_str)] = seg_data["curve"]

        print(f"Calibration map loaded: {MAGNETS} segments, {self.resolution} pts/seg")
        if self.index_segment is not None:
            print(f"Index magnet (nr. 1) at segment {self.index_segment}")

    def lookup_fractional(self, segment: int, direction: int, mag_x: float) -> float:
        """
        Given the current segment, motor direction, and magnetometer reading,
        return the estimated fractional position (0.0–1.0) within the segment.

        Uses nearest-match search along the calibration curve. When the curve
        is monotonic within a segment (typical), this gives a unique answer.
        When not perfectly monotonic, we pick the best match.
        """
        curves = self.forward_curves if direction == 1 else self.reverse_curves
        curve = curves.get(segment)
        if curve is None:
            return 0.5  # Fallback: midpoint

        # Find the index with minimum |curve[i] - mag_x|
        best_idx = 0
        best_diff = abs(curve[0] - mag_x)

        for i in range(1, len(curve)):
            diff = abs(curve[i] - mag_x)
            if diff < best_diff:
                best_diff = diff
                best_idx = i

        # Refine with linear interpolation between best_idx and its neighbor
        if best_idx > 0 and best_idx < len(curve) - 1:
            # Check which neighbor is closer
            diff_left = abs(curve[best_idx - 1] - mag_x)
            diff_right = abs(curve[best_idx + 1] - mag_x)

            if diff_left < diff_right:
                neighbor = best_idx - 1
            else:
                neighbor = best_idx + 1

            v0 = curve[min(best_idx, neighbor)]
            v1 = curve[max(best_idx, neighbor)]
            idx0 = min(best_idx, neighbor)

            if v1 != v0:
                t = (mag_x - v0) / (v1 - v0)
                t = max(0.0, min(1.0, t))
                refined_idx = idx0 + t
            else:
                refined_idx = float(best_idx)
        else:
            refined_idx = float(best_idx)

        return refined_idx / (self.resolution - 1)

    def get_index_peak_value(self, direction: int = 1) -> Optional[float]:
        """Return the peak mag value at the index segment (for verification)."""
        if self.index_segment is None:
            return None
        curves = self.forward_curves if direction == 1 else self.reverse_curves
        curve = curves.get(self.index_segment, [])
        if curve:
            return max(abs(v) for v in curve)
        return None


# ===========================================================================
# MAIN CONTROLLER
# ===========================================================================

class WaveController:
    """
    Main runtime controller.

    Runs a control loop at CONTROL_LOOP_HZ that:
    1. Reads the magnetometer
    2. Fuses with Hall count to estimate position and velocity
    3. Computes motor command based on active control mode
    4. Applies command with ramping
    """

    def __init__(self, cal_path: str = "calibration_map.json", telemetry_json: bool = False):
        self.pi: Optional[pigpio.pi] = None
        self.imu: Optional[FXOS8700Runtime] = None
        self.cal: Optional[CalibrationMap] = None
        self.state = WheelState()
        self.mode = ControlMode.DISABLED
        self._hall_callback = None
        self._shutdown = False

        # PID states
        self.pos_pid = PIDState()
        self.vel_pid = PIDState()

        # Control targets
        self.target_position_m = 0.0
        self.target_velocity_mps = 0.0

        # Wave parameters
        self.wave_amplitude = WAVE_AMPLITUDE_M
        self.wave_period = WAVE_PERIOD_S
        self.wave_start_time = 0.0
        self.wave_center_m = 0.0

        # Manual mode
        self.manual_duty = PWM_NEUTRAL

        # Motor output
        self.current_duty = PWM_NEUTRAL
        self.motor_direction = 1  # Tracks which direction we're commanding

        # Status tracking
        self.last_status_time = 0.0

        # Load calibration
        self.cal_path = cal_path
        self.telemetry_json = telemetry_json

    def _get_tunables_snapshot(self) -> dict[str, float]:
        return {
            key: float(globals()[global_name])
            for key, global_name in TUNABLES.items()
        }

    def _set_tunable(self, name: str, value: float) -> bool:
        key = name.strip().lower()
        if key not in TUNABLES:
            return False
        globals()[TUNABLES[key]] = float(value)

        if key == "wave_amplitude_m":
            self.wave_amplitude = float(value)
        elif key == "wave_period_s":
            self.wave_period = float(value)
        return True

    def _telemetry_payload(self) -> dict:
        s = self.state
        duty_pct = (self.current_duty / 1_000_000) * 100
        payload = {
            "time": time.time(),
            "mode": self.mode.name,
            "position_m": s.position_m,
            "velocity_mps": s.velocity_mps,
            "hall_velocity_mps": s.hall_velocity_mps,
            "segment": s.segment,
            "fractional": s.fractional,
            "revolution": s.revolution,
            "mag_x_ut": s.last_mag_x,
            "duty_percent": duty_pct,
            "total_transitions": s.total_transitions,
            "index_seen": s.index_seen,
            "target_position_m": self.target_position_m,
            "target_velocity_mps": self.target_velocity_mps,
            "wave_amplitude_m": self.wave_amplitude,
            "wave_period_s": self.wave_period,
            "tunables": self._get_tunables_snapshot(),
        }
        return payload

    # ---- setup / teardown ----

    def setup(self):
        print("\n=== Wave Simulator Controller ===\n")

        if not Path(self.cal_path).exists():
            print(f"ERROR: Calibration file '{self.cal_path}' not found.")
            print("Run calibrate_wheel.py first.")
            sys.exit(1)

        print("[1/4] Loading calibration map...")
        self.cal = CalibrationMap(self.cal_path)

        print("[2/4] Connecting to pigpio...")
        self.pi = pigpio.pi()
        if not self.pi.connected:
            raise RuntimeError("Cannot connect to pigpio daemon.")

        print("[3/4] Initializing IMU...")
        self.imu = FXOS8700Runtime()
        self.imu.init()
        print("  FXOS8700 ready")

        print("[4/4] Setting up GPIO...")
        # Motor at neutral, disabled
        self.pi.hardware_PWM(PWM_GPIO, PWM_FREQUENCY, PWM_NEUTRAL)
        self.pi.set_mode(ENABLE_GPIO, pigpio.OUTPUT)
        self.pi.write(ENABLE_GPIO, 0)

        # Hall sensor
        self.pi.set_mode(HALL_GPIO, pigpio.INPUT)
        self.pi.set_pull_up_down(HALL_GPIO, pigpio.PUD_UP)
        self.state.last_hall_level = self.pi.read(HALL_GPIO)
        self.state.last_hall_time = time.monotonic()

        self._hall_callback = self.pi.callback(
            HALL_GPIO, pigpio.EITHER_EDGE, self._on_hall_edge
        )
        print("  Hall sensor ready")

        signal.signal(signal.SIGINT, self._signal_handler)
        signal.signal(signal.SIGTERM, self._signal_handler)

        print("\nController initialized. Type 'help' for commands.\n")

    def cleanup(self):
        """Stop motor, disable driver, close resources."""
        self._shutdown = True
        print("\nShutting down...")

        if self.pi and self.pi.connected:
            self.pi.hardware_PWM(PWM_GPIO, PWM_FREQUENCY, PWM_NEUTRAL)
            self.pi.write(ENABLE_GPIO, 0)
        if self._hall_callback:
            self._hall_callback.cancel()
        if self.imu:
            self.imu.close()
        if self.pi and self.pi.connected:
            self.pi.stop()

        print("Shutdown complete. Motor disabled.")

    def _signal_handler(self, signum, frame):
        """Handle Ctrl+C / SIGTERM."""
        print("\n\n*** Interrupt — stopping motor ***")
        self.cleanup()
        sys.exit(0)

    # ---- Hall callback ----

    def _on_hall_edge(self, gpio, level, tick):
        if level == 2:
            return

        now = time.monotonic()
        dt = now - self.state.last_hall_time
        self.state.last_hall_time = now
        self.state.last_hall_level = level
        self.state.total_transitions += 1

        # Update segment
        direction = self.motor_direction
        self.state.hall_direction = direction
        self.state.segment += direction

        if self.state.segment >= MAGNETS:
            self.state.segment = 0
            self.state.revolution += 1
        elif self.state.segment < 0:
            self.state.segment = MAGNETS - 1
            self.state.revolution -= 1

        # Coarse velocity from Hall timing
        if dt > 0:
            travel = self.cal.travel_per_transition if self.cal else 0.0523
            self.state.hall_velocity_mps = (travel / dt) * direction

        # Index magnet verification
        if self.cal and self.state.segment == self.cal.index_segment:
            self.state.index_seen = True

    # ---- position / velocity estimation ----

    def _update_position_estimate(self):
        """Read magnetometer and compute fused position + velocity."""
        try:
            mag_x = self.imu.read_mag_x()
        except Exception:
            return  # Skip this tick on I2C error

        self.state.last_mag_x = mag_x

        # Look up fractional position within current segment
        frac = self.cal.lookup_fractional(
            self.state.segment, self.motor_direction, mag_x
        )
        self.state.fractional = frac

        # Compute continuous position in meters
        total_segments = (
            self.state.revolution * MAGNETS
            + self.state.segment
            + frac
        )
        new_position = total_segments * self.cal.travel_per_transition

        # Velocity via differentiated position + low-pass filter
        dt = CONTROL_LOOP_DT
        if dt > 0:
            raw_velocity = (new_position - self.state.position_m) / dt
            self.state.velocity_mps = (
                VELOCITY_ALPHA * raw_velocity
                + (1.0 - VELOCITY_ALPHA) * self.state.velocity_mps
            )

        self.state.position_m = new_position

    # ---- PID controllers ----

    def _compute_position_pid(self, target_m: float) -> float:
        """
        Position PID. Returns motor command in % (signed).
        Positive = pull up, negative = push down.
        """
        error = target_m - self.state.position_m
        now = time.monotonic()
        dt = now - self.pos_pid.last_time if self.pos_pid.last_time > 0 else CONTROL_LOOP_DT
        self.pos_pid.last_time = now

        # Proportional
        p_term = POS_KP * error

        # Integral with anti-windup
        self.pos_pid.integral += error * dt
        self.pos_pid.integral = max(
            -POS_INTEGRAL_LIMIT / POS_KI if POS_KI != 0 else 0,
            min(POS_INTEGRAL_LIMIT / POS_KI if POS_KI != 0 else 0,
                self.pos_pid.integral)
        )
        i_term = POS_KI * self.pos_pid.integral

        # Derivative
        d_term = POS_KD * (error - self.pos_pid.last_error) / dt if dt > 0 else 0
        self.pos_pid.last_error = error

        return p_term + i_term + d_term

    def _compute_velocity_pi(self, target_mps: float) -> float:
        """Velocity PI controller. Returns motor command in %."""
        error = target_mps - self.state.velocity_mps
        now = time.monotonic()
        dt = now - self.vel_pid.last_time if self.vel_pid.last_time > 0 else CONTROL_LOOP_DT
        self.vel_pid.last_time = now

        p_term = VEL_KP * error
        self.vel_pid.integral += error * dt
        self.vel_pid.integral = max(
            -VEL_INTEGRAL_LIMIT / VEL_KI if VEL_KI != 0 else 0,
            min(VEL_INTEGRAL_LIMIT / VEL_KI if VEL_KI != 0 else 0,
                self.vel_pid.integral)
        )
        i_term = VEL_KI * self.vel_pid.integral

        return p_term + i_term

    # ---- motor output ----

    def _apply_motor_command(self, command_percent: float):
        """
        Convert a signed motor command (%) to PWM duty and apply with ramping.

        Positive command → pull up (duty < neutral)
        Negative command → push down (duty > neutral)
        """
        # Clamp
        command_percent = max(-MAX_MOTOR_CMD_PERCENT, min(MAX_MOTOR_CMD_PERCENT, command_percent))

        # Dead zone
        if abs(command_percent) < MIN_MOTOR_CMD_PERCENT:
            command_percent = 0.0

        # Track direction for Hall counting
        if command_percent > 0:
            self.motor_direction = 1
        elif command_percent < 0:
            self.motor_direction = -1

        # Convert to duty
        offset = int((abs(command_percent) / 100.0) * 500_000)
        if command_percent >= 0:
            target_duty = PWM_NEUTRAL - offset  # Pull up
        else:
            target_duty = PWM_NEUTRAL + offset  # Push down

        # Ramp toward target (one step per control tick)
        if self.current_duty < target_duty:
            self.current_duty = min(self.current_duty + PWM_RAMP_STEP, target_duty)
        elif self.current_duty > target_duty:
            self.current_duty = max(self.current_duty - PWM_RAMP_STEP, target_duty)

        self.pi.hardware_PWM(PWM_GPIO, PWM_FREQUENCY, self.current_duty)

    # ---- control loop ----

    def _control_tick(self):
        """Single iteration of the control loop."""
        # Always update position estimate
        self._update_position_estimate()

        if self.mode == ControlMode.DISABLED:
            self.pi.write(ENABLE_GPIO, 0)
            self.current_duty = PWM_NEUTRAL
            self.pi.hardware_PWM(PWM_GPIO, PWM_FREQUENCY, PWM_NEUTRAL)
            return

        # Enable driver for all active modes
        self.pi.write(ENABLE_GPIO, 1)

        if self.mode == ControlMode.HOLD:
            self._apply_motor_command(0.0)

        elif self.mode == ControlMode.POSITION:
            cmd = self._compute_position_pid(self.target_position_m)
            self._apply_motor_command(cmd)

        elif self.mode == ControlMode.VELOCITY:
            cmd = self._compute_velocity_pi(self.target_velocity_mps)
            self._apply_motor_command(cmd)

        elif self.mode == ControlMode.WAVE:
            # Sinusoidal position trajectory
            t = time.monotonic() - self.wave_start_time
            target = self.wave_center_m + self.wave_amplitude * math.sin(
                2.0 * math.pi * t / self.wave_period
            )
            self.target_position_m = target
            cmd = self._compute_position_pid(target)
            self._apply_motor_command(cmd)

        elif self.mode == ControlMode.MANUAL:
            self.current_duty = self.manual_duty
            self.pi.hardware_PWM(PWM_GPIO, PWM_FREQUENCY, self.current_duty)

    # ---- status display ----

    def _print_status(self):
        now = time.monotonic()
        if now - self.last_status_time < STATUS_INTERVAL_S:
            return
        self.last_status_time = now

        s = self.state
        duty_pct = (self.current_duty / 1_000_000) * 100

        parts = [
            f"Mode: {self.mode.name:8s}",
            f"Pos: {s.position_m:+.4f}m",
            f"Vel: {s.velocity_mps:+.3f}m/s",
            f"Seg: {s.segment:2d}+{s.fractional:.2f}",
            f"Rev: {s.revolution}",
            f"Mag: {s.last_mag_x:+.0f}µT",
            f"Duty: {duty_pct:.1f}%",
        ]

        if self.mode == ControlMode.POSITION or self.mode == ControlMode.WAVE:
            parts.append(f"Target: {self.target_position_m:+.4f}m")

        if self.mode == ControlMode.VELOCITY:
            parts.append(f"Target: {self.target_velocity_mps:+.3f}m/s")

        print(" | ".join(parts), end="\r")
        if self.telemetry_json:
            print(f"\nTELEMETRY {json.dumps(self._telemetry_payload(), separators=(',', ':'))}")

    # ---- command interface ----

    def _process_command(self, cmd_str: str):
        """Process a user command string."""
        parts = cmd_str.strip().lower().split()
        if not parts:
            return

        cmd = parts[0]

        if cmd == "help":
            print("\nCommands:")
            print("  disable       — Disable motor driver")
            print("  hold          — Enable driver, hold at neutral (dynamic brake)")
            print("  pos <meters>  — Position control to target (e.g. 'pos 0.5')")
            print("  vel <m/s>     — Velocity control (e.g. 'vel 0.1')")
            print("  wave [amp] [period] — Start wave mode (defaults: 0.15m, 3.0s)")
            print("  manual <pct>  — Direct motor command in % ('manual 10' or 'manual -5')")
            print("  zero          — Reset position to 0 at current location")
            print("  status        — Print full status")
            print("  pid <kp> <ki> <kd> — Set position PID gains")
            print("  velpid <kp> <ki> — Set velocity PI gains")
            print("  set <name> <value> — Set any tunable parameter")
            print("  params        — Print all tunables as JSON")
            print("  kill          — EMERGENCY STOP (immediate neutral + disable)")
            print("  quit / exit   — Clean shut down")
            print()
            return

        if cmd == "disable" or cmd == "x":
            self.mode = ControlMode.DISABLED
            self.pos_pid.reset()
            self.vel_pid.reset()
            print("\n[DISABLED]")

        elif cmd == "kill" or cmd == "k":
            # Immediate emergency stop — bypass ramping
            print("\n*** EMERGENCY STOP ***")
            self.mode = ControlMode.DISABLED
            self.pos_pid.reset()
            self.vel_pid.reset()
            self.current_duty = PWM_NEUTRAL
            if self.pi and self.pi.connected:
                self.pi.hardware_PWM(PWM_GPIO, PWM_FREQUENCY, PWM_NEUTRAL)
                self.pi.write(ENABLE_GPIO, 0)
            print("[KILLED] Motor stopped and driver disabled.")

        elif cmd == "hold" or cmd == "b":
            self.mode = ControlMode.HOLD
            print("\n[HOLD]")

        elif cmd == "pos" or cmd == "p":
            if len(parts) >= 2:
                try:
                    self.target_position_m = float(parts[1])
                except ValueError:
                    print("\n  Usage: pos <meters>")
                    return
            self.pos_pid.reset()
            self.mode = ControlMode.POSITION
            print(f"\n[POSITION] Target: {self.target_position_m:.4f} m")

        elif cmd == "vel" or cmd == "v":
            if len(parts) >= 2:
                try:
                    self.target_velocity_mps = float(parts[1])
                except ValueError:
                    print("\n  Usage: vel <m/s>")
                    return
            self.vel_pid.reset()
            self.mode = ControlMode.VELOCITY
            print(f"\n[VELOCITY] Target: {self.target_velocity_mps:.3f} m/s")

        elif cmd == "wave" or cmd == "w":
            if len(parts) >= 2:
                try:
                    self.wave_amplitude = float(parts[1])
                except ValueError:
                    pass
            if len(parts) >= 3:
                try:
                    self.wave_period = float(parts[2])
                except ValueError:
                    pass
            self.wave_center_m = self.state.position_m
            self.wave_start_time = time.monotonic()
            self.pos_pid.reset()
            self.mode = ControlMode.WAVE
            print(
                f"\n[WAVE] Center: {self.wave_center_m:.4f} m, "
                f"Amp: {self.wave_amplitude:.3f} m, "
                f"Period: {self.wave_period:.1f} s"
            )

        elif cmd == "manual" or cmd == "m":
            if len(parts) >= 2:
                try:
                    pct = float(parts[1])
                    pct = max(-MAX_MOTOR_CMD_PERCENT, min(MAX_MOTOR_CMD_PERCENT, pct))
                    offset = int((abs(pct) / 100.0) * 500_000)
                    if pct >= 0:
                        self.manual_duty = PWM_NEUTRAL - offset
                        if pct > 0:
                            self.motor_direction = 1
                    else:
                        self.manual_duty = PWM_NEUTRAL + offset
                        self.motor_direction = -1
                except ValueError:
                    print("\n  Usage: manual <percent>")
                    return
            self.mode = ControlMode.MANUAL
            print(f"\n[MANUAL] Duty: {(self.manual_duty/1_000_000)*100:.1f}%")

        elif cmd == "zero":
            self.state.revolution = 0
            self.state.segment = 0
            self.state.fractional = 0.0
            self.state.position_m = 0.0
            self.state.velocity_mps = 0.0
            self.state.total_transitions = 0
            self.pos_pid.reset()
            self.vel_pid.reset()
            print("\n[ZERO] Position reset")

        elif cmd == "status" or cmd == "?":
            s = self.state
            duty_pct = (self.current_duty / 1_000_000) * 100
            print(f"\n  Mode:     {self.mode.name}")
            print(f"  Position: {s.position_m:+.4f} m")
            print(f"  Velocity: {s.velocity_mps:+.4f} m/s (Hall: {s.hall_velocity_mps:+.4f})")
            print(f"  Segment:  {s.segment}/23 + {s.fractional:.3f}")
            print(f"  Rev:      {s.revolution}")
            print(f"  Mag X:    {s.last_mag_x:+.1f} µT")
            print(f"  Duty:     {duty_pct:.1f}%")
            print(f"  Hall transitions: {s.total_transitions}")
            print(f"  Index seen: {s.index_seen}")
            if self.mode == ControlMode.POSITION or self.mode == ControlMode.WAVE:
                err = self.target_position_m - s.position_m
                print(f"  Target:   {self.target_position_m:+.4f} m (err: {err:+.4f})")
            print()

        elif cmd == "pid":
            if len(parts) >= 4:
                try:
                    global POS_KP, POS_KI, POS_KD
                    POS_KP = float(parts[1])
                    POS_KI = float(parts[2])
                    POS_KD = float(parts[3])
                    print(f"\n  PID gains: Kp={POS_KP}, Ki={POS_KI}, Kd={POS_KD}")
                except ValueError:
                    print("\n  Usage: pid <kp> <ki> <kd>")
            else:
                print(f"\n  Current PID: Kp={POS_KP}, Ki={POS_KI}, Kd={POS_KD}")

        elif cmd == "velpid":
            if len(parts) >= 3:
                try:
                    global VEL_KP, VEL_KI
                    VEL_KP = float(parts[1])
                    VEL_KI = float(parts[2])
                    print(f"\n  Velocity gains: Kp={VEL_KP}, Ki={VEL_KI}")
                except ValueError:
                    print("\n  Usage: velpid <kp> <ki>")
            else:
                print(f"\n  Current velocity PI: Kp={VEL_KP}, Ki={VEL_KI}")

        elif cmd == "set":
            if len(parts) < 3:
                print("\n  Usage: set <name> <value>")
                return
            try:
                value = float(parts[2])
            except ValueError:
                print("\n  Value must be numeric.")
                return
            if self._set_tunable(parts[1], value):
                print(f"\n  Set {parts[1]} = {value}")
            else:
                options = ", ".join(sorted(TUNABLES.keys()))
                print(f"\n  Unknown tunable '{parts[1]}'. Available: {options}")

        elif cmd == "params":
            print("\n" + json.dumps(self._get_tunables_snapshot(), indent=2, sort_keys=True))

        elif cmd == "telemetry":
            print("\nTELEMETRY " + json.dumps(self._telemetry_payload(), separators=(",", ":")))

        elif cmd in ("quit", "exit", "q"):
            self._shutdown = True

        else:
            print(f"\n  Unknown command: '{cmd}'. Type 'help' for options.")

    # ---- input thread ----

    def _input_thread(self):
        """Runs in a background thread to read commands from stdin or a pipe."""
        while not self._shutdown:
            try:
                line = sys.stdin.readline()
                if line == "":
                    break
                self._process_command(line)
            except EOFError:
                break
            except Exception as exc:
                print(f"\n[input-thread warning] {exc}")
                time.sleep(0.05)

    # ---- main run loop ----

    def run(self):
        """Main entry point — sets up hardware, starts control loop."""
        self.setup()

        # Start command input thread
        input_thread = threading.Thread(target=self._input_thread, daemon=True)
        input_thread.start()

        print("Control loop running at {} Hz. Type 'help' for commands.\n".format(
            CONTROL_LOOP_HZ
        ))

        try:
            while not self._shutdown:
                loop_start = time.monotonic()

                self._control_tick()
                self._print_status()

                # Maintain consistent loop timing
                elapsed = time.monotonic() - loop_start
                sleep_time = CONTROL_LOOP_DT - elapsed
                if sleep_time > 0:
                    time.sleep(sleep_time)

        except Exception as e:
            print(f"\n*** Error in control loop: {e} ***")
            import traceback
            traceback.print_exc()
        finally:
            self.cleanup()


# ===========================================================================
# ENTRY POINT
# ===========================================================================

if __name__ == "__main__":
    import argparse

    parser = argparse.ArgumentParser(description="Wave Simulator Controller")
    parser.add_argument(
        "--cal", default="calibration_map.json",
        help="Path to calibration map file"
    )
    parser.add_argument(
        "--telemetry-json",
        action="store_true",
        help="Emit newline-delimited JSON telemetry frames prefixed with 'TELEMETRY '."
    )
    args = parser.parse_args()

    controller = WaveController(cal_path=args.cal, telemetry_json=args.telemetry_json)
    controller.run()
