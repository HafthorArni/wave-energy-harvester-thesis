import atexit
import csv
import json
import os
import signal
import threading
import time
from collections import deque
from dataclasses import dataclass, asdict
from datetime import datetime, timezone
from enum import Enum
from typing import Deque, Dict, List, Optional, Tuple
from urllib.request import urlopen, Request
from urllib.error import URLError
from urllib.parse import urlencode, urlparse

import math

import logging
import sys

import gzip
import io

from flask import Flask, jsonify, render_template, request, make_response, send_file


# ============================================================
# Configuration 
# ============================================================
PWM_CHANNEL = 0            # GPIO 18 hardware PWM channel
PWM_FREQ_HZ = 31_000
EN_PIN = 23

# --- Hall sensors (two unipolar AH3390Q replacing the original bipolar SS41) ---
# Each AH3390Q responds to only one magnetic pole polarity. The two sensors are
# mounted with opposite orientations so one activates on each N pole passing and
# the other activates on each S pole passing. Between them we see 72 evenly-
# spaced activation events per wheel revolution — matching the original latching
# sensor's 72 toggles/rev.
HALL_A_PIN = 21            # first AH3390Q (was the SS41's pin)
HALL_B_PIN = 20            # second AH3390Q (opposite polarity orientation)
# AH3390Q has an open-drain output — with a pull-up to 3.3 V the GPIO reads
# HIGH when no magnet of the activating polarity is present, and is pulled
# LOW when the correct pole is detected. So the "magnet detected" (activation)
# edge on the raw GPIO is a FALLING edge. Flip to False if your wiring inverts.
HALL_ACTIVE_LOW = True

PWM_NEUTRAL = 50.0         # percent duty
CONTROL_DT = 0.02          # 50 Hz control loop
HALL_POLL_DT = 0.001       # 1 ms hall polling
STATUS_HISTORY_SECONDS = 60.0
HISTORY_SAMPLE_DT = 0.05   # 20 Hz history logging
DETAIL_HISTORY_SECONDS = 15.0
MAG_POLL_DT = 0.00125       # 800 Hz magnetometer polling for direction sensing
MAG_HISTORY_DT = 0.02       # 50 Hz magnetometer UI plot history
MAG_FILTER_TAU_S = 0.012
MAG_ENV_TAU_S = 45.0
MAG_PHASE_VEL_TAU_S = 0.050
MAG_PHASE_VEL_MAX_RADS = 80.0
MAG_PHASE_VEL_SIGN_THRESHOLD = 2.0
MAG_PHASE_STEP_MIN = 0.35
MAG_PHASE_STEP_MAX = 6.50
MAG_SPAN_FLOOR_UT = 25.0
MAG_READY_MIN_SPAN_UT = MAG_SPAN_FLOOR_UT * 1.10
EXPECTED_EDGE_PHASE_STEP = math.pi
EDGE_PHASE_STEP_ADAPT_GAIN = 0.02
EDGE_PHASE_STEP_MIN_ACCEPT = math.pi * 0.60
EDGE_PHASE_STEP_MAX_ACCEPT = math.pi * 1.40
MAG_INTERP_TAU_S = 0.025
MAG_INTERP_MAX_FRACTION = 0.92
MAG_INTERP_HOLD_FRACTION = 0.05
PHASE_SIGN_SPEED_MPS = 0.02
PHASE_BLEND_SPEED_MPS = 0.015
PHASE_ZERO_SPEED_MPS = 0.006
EDGE_SIGN_MIN_FRACTION = 0.12
MAG_PHASE_SIGN_DEFAULT = float(os.environ.get("WAVE_SIM_MAG_PHASE_SIGN", "-1"))

WHEEL_RADIUS_M = 0.20
WHEEL_CIRCUMFERENCE_M = 2.0 * math.pi * WHEEL_RADIUS_M
MAGNET_COUNT = 72
TRANSITIONS_PER_REV = MAGNET_COUNT  # alternating N-S rim, one Hall transition per magnet boundary
ARC_PER_MAGNET_DEG = 360.0 / MAGNET_COUNT
TRAVEL_PER_TICK_M = WHEEL_CIRCUMFERENCE_M / TRANSITIONS_PER_REV
REFERENCE_MAGNET_COUNT = 24
REFERENCE_MIN_VALID_TICK_DT = 0.008
REFERENCE_TRAVEL_PER_TICK_M = WHEEL_CIRCUMFERENCE_M / REFERENCE_MAGNET_COUNT
MAX_REASONABLE_ROPE_SPEED_MPS = REFERENCE_TRAVEL_PER_TICK_M / REFERENCE_MIN_VALID_TICK_DT
MIN_VALID_TICK_DT = TRAVEL_PER_TICK_M / MAX_REASONABLE_ROPE_SPEED_MPS  # reject bounce while preserving the previous max rope-speed envelope
I2C_BUS_ID = 1
FXOS8700_I2C_ADDR = 0x1F
FXOS8700_WHO_AM_I = 0x0D
FXOS8700_WHO_AM_I_VALUE = 0xC7
SPEED_DECAY_TIMEOUT = 0.35
SPEED_ESTIMATE_WINDOW_S = 0.35
SPEED_ESTIMATE_MAX_SAMPLES = 24
SPEED_ESTIMATE_MIN_SAMPLES = 3
MAX_SPEED_SLEW_MPS2 = 10.0  # max plausible acceleration — clamp speed changes beyond this

UI_HEARTBEAT_TIMEOUT = 2.0
MANUAL_HOLD_TIMEOUT = 0.50

DEFAULT_UPPER_LIMIT_M = 1.5
DEFAULT_LOWER_LIMIT_M = -1.5
DEFAULT_RAMP_TO_NEUTRAL_PCT_PER_S = 35.0
DEFAULT_MANUAL_APPLY_RAMP_PCT_PER_S = 30.0
DEFAULT_WAVE_AMPLITUDE_M = 0.5
DEFAULT_WAVE_PERIOD_S = 4.0
DEFAULT_WAVE_KP = 30.0
DEFAULT_WAVE_KI = 8.0
DEFAULT_WAVE_KD = 5.0
DEFAULT_WAVE_GRAVITY_FF = 0.0
DEFAULT_WAVE_VELOCITY_FF = 0.0
DEFAULT_WAVE_MAX_EFFORT_PCT = 40.0
DEFAULT_MANUAL_UP_DUTY = 38.0
DEFAULT_MANUAL_DOWN_DUTY = 62.0
IDLE_HOLD_MAX_EFFORT_PCT = 25.0

SIMULATION = os.environ.get("WAVE_SIM_DASHBOARD_SIM", "0") == "1"
HOST = os.environ.get("WAVE_SIM_DASHBOARD_HOST", "0.0.0.0")
PORT = int(os.environ.get("WAVE_SIM_DASHBOARD_PORT", "8000"))
WAVE_PID_SETTINGS_PATH = os.environ.get("WAVE_SIM_PID_SETTINGS_PATH", os.path.join(os.path.dirname(__file__), "pid_settings.json"))

# Generator monitor (ESP32 Feather) base URL for experiment sync
DEFAULT_GENERATOR_BASE_URL = "http://10.29.180.116"
GENERATOR_SETTINGS_PATH = os.environ.get(
    "WAVE_SIM_GENERATOR_SETTINGS_PATH",
    os.path.join(os.path.dirname(__file__), "generator_settings.json"),
)
_GENERATOR_URL_LOCK = threading.RLock()
GENERATOR_BASE_URL = (os.environ.get("WAVE_SIM_GENERATOR_URL", "") or "").strip() or DEFAULT_GENERATOR_BASE_URL


def _normalize_generator_url(value: str) -> str:
    candidate = (value or "").strip()
    if not candidate:
        raise ValueError("Generator URL cannot be empty")
    if "://" not in candidate:
        candidate = f"http://{candidate}"
    parsed = urlparse(candidate)
    if parsed.scheme not in ("http", "https"):
        raise ValueError("Generator URL must start with http:// or https://")
    if not parsed.netloc:
        raise ValueError("Generator URL must include a host or IP address")
    normalized = parsed._replace(path=parsed.path.rstrip("/"), params="", fragment="")
    return normalized.geturl().rstrip("/")


def _persist_generator_url(value: str) -> None:
    payload = {
        "type": "wave-simulator-generator-config",
        "version": 1,
        "saved_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "generator_url": value,
    }
    directory = os.path.dirname(GENERATOR_SETTINGS_PATH) or "."
    os.makedirs(directory, exist_ok=True)
    temp_path = f"{GENERATOR_SETTINGS_PATH}.tmp"
    with open(temp_path, "w", encoding="utf-8") as f:
        json.dump(payload, f, indent=2)
        f.write("\n")
    os.replace(temp_path, GENERATOR_SETTINGS_PATH)


def _load_persisted_generator_url() -> Optional[str]:
    try:
        with open(GENERATOR_SETTINGS_PATH, "r", encoding="utf-8") as f:
            raw = json.load(f)
    except FileNotFoundError:
        return None
    except Exception as exc:
        logging.warning("Failed to load persisted generator URL from %s: %s", GENERATOR_SETTINGS_PATH, exc)
        return None

    value = raw.get("generator_url") if isinstance(raw, dict) else None
    if not isinstance(value, str):
        return None
    try:
        return _normalize_generator_url(value)
    except Exception as exc:
        logging.warning("Ignoring invalid persisted generator URL in %s: %s", GENERATOR_SETTINGS_PATH, exc)
        return None


def get_generator_base_url() -> str:
    with _GENERATOR_URL_LOCK:
        return GENERATOR_BASE_URL


def set_generator_base_url(value: str, persist: bool = True) -> str:
    global GENERATOR_BASE_URL
    normalized = _normalize_generator_url(value)
    with _GENERATOR_URL_LOCK:
        GENERATOR_BASE_URL = normalized
    if persist:
        _persist_generator_url(normalized)
    return normalized


if not os.environ.get("WAVE_SIM_GENERATOR_URL"):
    persisted_generator_url = _load_persisted_generator_url()
    if persisted_generator_url:
        GENERATOR_BASE_URL = persisted_generator_url
else:
    try:
        GENERATOR_BASE_URL = _normalize_generator_url(GENERATOR_BASE_URL)
    except Exception as exc:
        logging.warning("Invalid WAVE_SIM_GENERATOR_URL value %r: %s", GENERATOR_BASE_URL, exc)
        GENERATOR_BASE_URL = DEFAULT_GENERATOR_BASE_URL

# Experiment log directory
EXPERIMENT_LOG_DIR = os.environ.get("WAVE_SIM_LOG_DIR", os.path.join(os.path.dirname(__file__), "experiment_logs"))
EXPERIMENT_LOG_SAMPLE_DT = float(os.environ.get("WAVE_SIM_EXPERIMENT_LOG_DT", "0.05"))  # 20 Hz server-side CSV logging
GENERATOR_EXPERIMENT_LOG_SAMPLE_DT = float(os.environ.get("WAVE_SIM_GENERATOR_LOG_DT", "0.01"))  # 100 Hz generator snapshot capture


def sanitize_run_id(value: str) -> str:
    allowed = set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.-")
    cleaned = "".join(ch for ch in (value or "") if ch in allowed)
    return cleaned[:64]


# ============================================================
# Hardware Abstraction
# ============================================================
class HardwareInterface:
    hall_edge_queue: Optional[Deque] = None  # if set, interrupt-driven edges are available

    def start(self) -> None:
        raise NotImplementedError

    def set_enable(self, enabled: bool) -> None:
        raise NotImplementedError

    def set_duty(self, duty_percent: float) -> None:
        raise NotImplementedError

    def read_hall(self) -> Tuple[int, int]:
        """Return the current raw GPIO levels of both Hall sensors as (A, B).

        These are raw levels; they are interpreted against HALL_ACTIVE_LOW by
        the controller to decide what counts as an "activation" transition.
        """
        raise NotImplementedError

    def read_magnetometer(self) -> Optional[Dict[str, float]]:
        return None

    def magnetometer_meta(self) -> Dict[str, object]:
        return {"available": False, "status": "No magnetometer"}

    def stop(self) -> None:
        raise NotImplementedError


class SimHardware(HardwareInterface):
    # Simulated sensor pulse half-width as a fraction of one tick-interval.
    # Real AH3390Q with typical magnet spacing will only be active for a
    # small portion of each 5° wheel rotation. 0.30 ≈ 1.5° of the 5° arc.
    _SIM_PULSE_HALF_FRAC = 0.30

    def __init__(self) -> None:
        self.enabled = False
        self.duty = PWM_NEUTRAL
        self.motion_mps = 0.0
        self.position_raw_m = 0.0
        # Raw GPIO levels at rest (no magnet detected) match HALL_ACTIVE_LOW:
        # active-low sensors idle HIGH, active-high sensors idle LOW.
        self._idle_level = 1 if HALL_ACTIVE_LOW else 0
        self._active_level = 0 if HALL_ACTIVE_LOW else 1
        self.hall_a_state = self._idle_level
        self.hall_b_state = self._idle_level
        self.last_update = time.monotonic()
        self.command_direction = 0  # -1 down, +1 up, 0 none

    def start(self) -> None:
        self.enabled = False
        self.duty = PWM_NEUTRAL

    def set_enable(self, enabled: bool) -> None:
        self._advance()
        self.enabled = enabled

    def set_duty(self, duty_percent: float) -> None:
        self._advance()
        self.duty = max(0.0, min(100.0, duty_percent))

    def set_command_direction(self, direction: int) -> None:
        self._advance()
        self.command_direction = direction

    def _advance(self) -> None:
        now = time.monotonic()
        dt = now - self.last_update
        self.last_update = now
        if dt <= 0:
            return

        if not self.enabled:
            target_speed = 0.0
        else:
            # Use duty offset from neutral directly: < 50 = up, > 50 = down
            offset = self.duty - PWM_NEUTRAL  # negative = up command
            torque = abs(offset) / 50.0
            if abs(offset) > 0.2:
                direction = -1.0 if offset < 0 else 1.0  # negative offset = pull up = +1 position
                # Flip: duty < 50 means pull UP (positive position)
                direction = 1.0 if offset < 0 else -1.0
                target_speed = direction * (0.05 + 0.8 * torque)
            elif self.command_direction != 0:
                # Fallback to explicit direction for manual mode
                target_speed = self.command_direction * (0.05 + 0.8 * torque)
            else:
                target_speed = 0.0

        # Simulate gravity pulling the load down (constant drag)
        gravity_pull = -0.08  # m/s downward bias

        alpha = min(1.0, dt * 4.0)
        self.motion_mps += (target_speed - self.motion_mps) * alpha
        self.position_raw_m += (self.motion_mps + gravity_pull) * dt

        # --- Simulate the two unipolar sensors as narrow pulses centred on
        # alternating magnets. Magnet i is centred at position
        # i * TRAVEL_PER_TICK_M. Even-indexed magnets trigger sensor A,
        # odd-indexed magnets trigger sensor B. Each sensor pulses active
        # while the wheel is within ±pulse_half of the relevant magnet,
        # otherwise it rests at the idle level.
        pulse_half_m = TRAVEL_PER_TICK_M * self._SIM_PULSE_HALF_FRAC
        # Nearest magnet index to current position:
        idx = round(self.position_raw_m / TRAVEL_PER_TICK_M)
        dist_m = abs(self.position_raw_m - idx * TRAVEL_PER_TICK_M)
        sensor_a_active = (idx % 2 == 0) and (dist_m <= pulse_half_m)
        sensor_b_active = (idx % 2 != 0) and (dist_m <= pulse_half_m)
        self.hall_a_state = self._active_level if sensor_a_active else self._idle_level
        self.hall_b_state = self._active_level if sensor_b_active else self._idle_level

    def read_hall(self) -> Tuple[int, int]:
        self._advance()
        return (self.hall_a_state, self.hall_b_state)

    def read_magnetometer(self) -> Optional[Dict[str, float]]:
        self._advance()
        phase = (self.position_raw_m / max(TRAVEL_PER_TICK_M, 1e-6)) * math.pi
        return {
            "x_ut": 240.0 * math.sin(phase),
            "y_ut": 55.0 * math.cos(phase),
            "z_ut": 18.0 * math.sin(phase * 0.5),
        }

    def magnetometer_meta(self) -> Dict[str, object]:
        return {"available": True, "status": "Simulation"}

    def stop(self) -> None:
        self.enabled = False
        self.duty = PWM_NEUTRAL
        self.motion_mps = 0.0


class FXOS8700:
    CTRL_REG1 = 0x2A
    M_CTRL_REG1 = 0x5B
    M_OUT_X_MSB = 0x33

    def __init__(self, bus_id: int = I2C_BUS_ID, address: int = FXOS8700_I2C_ADDR) -> None:
        from smbus2 import SMBus

        self.bus_id = bus_id
        self.address = address
        self._SMBus = SMBus
        self.bus = None
        self.ready = False
        self.status = "Not initialized"
        self._bus_lock = threading.Lock()

    def start(self) -> None:
        self.bus = self._SMBus(self.bus_id)
        who_am_i = self.bus.read_byte_data(self.address, FXOS8700_WHO_AM_I)
        if who_am_i != FXOS8700_WHO_AM_I_VALUE:
            raise RuntimeError(f"FXOS8700 WHO_AM_I mismatch: 0x{who_am_i:02X}")

        with self._bus_lock:
            # Match the user's known-working 800 Hz magnetometer-only script.
            self.bus.write_byte_data(self.address, self.CTRL_REG1, 0x00)
            self.bus.write_byte_data(self.address, self.M_CTRL_REG1, 0x01)
            self.bus.write_byte_data(self.address, self.CTRL_REG1, 0x01)

        self.ready = True
        self.status = "FXOS8700 magnetometer-only 800 Hz"

    @staticmethod
    def _to_signed(msb: int, lsb: int) -> int:
        value = (msb << 8) | lsb
        if value & 0x8000:
            value -= 0x10000
        return value

    def read_magnetometer(self) -> Dict[str, float]:
        if self.bus is None or not self.ready:
            raise RuntimeError("FXOS8700 not ready")

        with self._bus_lock:
            raw = self.bus.read_i2c_block_data(self.address, self.M_OUT_X_MSB, 6)

        if len(raw) != 6:
            raise RuntimeError(f"Expected 6 magnetometer bytes, got {len(raw)}")

        x_raw = self._to_signed(raw[0], raw[1])
        y_raw = self._to_signed(raw[2], raw[3])
        z_raw = self._to_signed(raw[4], raw[5])
        return {
            "x_ut": x_raw * 0.1,
            "y_ut": y_raw * 0.1,
            "z_ut": z_raw * 0.1,
        }

    def stop(self) -> None:
        try:
            if self.bus is not None:
                self.bus.close()
        finally:
            self.bus = None
            self.ready = False


class RpiHardware(HardwareInterface):
    # Sensor identifiers used in the edge queue and controller state.
    SENSOR_A = 0
    SENSOR_B = 1

    def __init__(self) -> None:
        import lgpio
        from rpi_hardware_pwm import HardwarePWM

        self.lgpio = lgpio
        self.pwm = HardwarePWM(pwm_channel=PWM_CHANNEL, hz=PWM_FREQ_HZ)
        self.gpiochip = None
        self.imu: Optional[FXOS8700] = None
        self._mag_status = "Not initialized"
        self._hall_a_cb = None
        self._hall_b_cb = None
        # Queue entries are (monotonic_time, sensor_id, raw_level).
        # sensor_id is SENSOR_A or SENSOR_B. raw_level is 0/1 as read on the GPIO.
        self.hall_edge_queue: Deque[tuple[float, int, int]] = deque(maxlen=1024)

    def _hall_a_edge_callback(self, chip, gpio, level, tick_us) -> None:
        """Called by lgpio on every edge of sensor A — runs in a C thread."""
        self.hall_edge_queue.append((time.monotonic(), self.SENSOR_A, int(level)))

    def _hall_b_edge_callback(self, chip, gpio, level, tick_us) -> None:
        """Called by lgpio on every edge of sensor B — runs in a C thread."""
        self.hall_edge_queue.append((time.monotonic(), self.SENSOR_B, int(level)))

    def start(self) -> None:
        self.pwm.start(PWM_NEUTRAL)
        self.gpiochip = self.lgpio.gpiochip_open(0)
        self.lgpio.gpio_claim_output(self.gpiochip, EN_PIN)
        self.set_enable(False)

        # Resolve the internal pull-up flag. Newer lgpio exposes SET_PULL_UP;
        # older releases (0.1.6.0 / Ubuntu Jammy) call the same constant
        # SET_BIAS_PULL_UP. We accept either so this works across Pi OS
        # versions without pinning a specific lgpio build.
        pull_up_flag = getattr(
            self.lgpio, "SET_PULL_UP",
            getattr(self.lgpio, "SET_BIAS_PULL_UP", 0),
        )

        # Interrupt-driven Hall edge detection on both sensors — captures
        # edges at the C/kernel level so they're never missed due to the
        # Python GIL or CPU throttling. The internal pull-up is essential
        # for the AH3390Q: its output is open-drain and will float (giving
        # random reads) without a pull-up on the input pin.
        self.lgpio.gpio_claim_alert(
            self.gpiochip, HALL_A_PIN, self.lgpio.BOTH_EDGES, pull_up_flag
        )
        self._hall_a_cb = self.lgpio.callback(
            self.gpiochip, HALL_A_PIN, self.lgpio.BOTH_EDGES, self._hall_a_edge_callback
        )
        self.lgpio.gpio_claim_alert(
            self.gpiochip, HALL_B_PIN, self.lgpio.BOTH_EDGES, pull_up_flag
        )
        self._hall_b_cb = self.lgpio.callback(
            self.gpiochip, HALL_B_PIN, self.lgpio.BOTH_EDGES, self._hall_b_edge_callback
        )

        try:
            self.imu = FXOS8700()
            self.imu.start()
            self._mag_status = self.imu.status
        except Exception as exc:
            self.imu = None
            self._mag_status = f"Unavailable: {exc}"

    def set_enable(self, enabled: bool) -> None:
        if self.gpiochip is None:
            return
        self.lgpio.gpio_write(self.gpiochip, EN_PIN, 1 if enabled else 0)

    def set_duty(self, duty_percent: float) -> None:
        self.pwm.change_duty_cycle(max(0.0, min(100.0, duty_percent)))

    def read_hall(self) -> Tuple[int, int]:
        if self.gpiochip is None:
            return (0, 0)
        return (
            int(self.lgpio.gpio_read(self.gpiochip, HALL_A_PIN)),
            int(self.lgpio.gpio_read(self.gpiochip, HALL_B_PIN)),
        )

    def read_magnetometer(self) -> Optional[Dict[str, float]]:
        if self.imu is None:
            return None
        try:
            sample = self.imu.read_magnetometer()
            self._mag_status = self.imu.status
            return sample
        except Exception as exc:
            self._mag_status = f"Read error: {exc}"
            return None

    def magnetometer_meta(self) -> Dict[str, object]:
        return {"available": self.imu is not None, "status": self._mag_status}

    def stop(self) -> None:
        try:
            if self._hall_a_cb is not None:
                self._hall_a_cb.cancel()
                self._hall_a_cb = None
        except Exception:
            pass
        try:
            if self._hall_b_cb is not None:
                self._hall_b_cb.cancel()
                self._hall_b_cb = None
        except Exception:
            pass
        try:
            self.set_enable(False)
            self.set_duty(PWM_NEUTRAL)
            time.sleep(0.05)
            self.pwm.stop()
        except Exception:
            pass
        try:
            if self.gpiochip is not None:
                self.lgpio.gpiochip_close(self.gpiochip)
        except Exception:
            pass
        try:
            if self.imu is not None:
                self.imu.stop()
        except Exception:
            pass


# ============================================================
# Core state
# ============================================================
class ControlMode(str, Enum):
    IDLE = "IDLE"
    MANUAL = "MANUAL"
    WAVE = "WAVE"
    FAULT = "FAULT"


class MotionIntent(str, Enum):
    NONE = "NONE"
    UP = "UP"
    DOWN = "DOWN"


@dataclass
class DashboardConfig:
    manual_up_duty: float = DEFAULT_MANUAL_UP_DUTY
    manual_down_duty: float = DEFAULT_MANUAL_DOWN_DUTY
    idle_hold_effort_pct: float = 0.0
    ramp_to_neutral_pct_per_s: float = DEFAULT_RAMP_TO_NEUTRAL_PCT_PER_S
    manual_apply_ramp_pct_per_s: float = DEFAULT_MANUAL_APPLY_RAMP_PCT_PER_S
    upper_soft_limit_m: float = DEFAULT_UPPER_LIMIT_M
    lower_soft_limit_m: float = DEFAULT_LOWER_LIMIT_M
    wave_amplitude_m: float = DEFAULT_WAVE_AMPLITUDE_M
    wave_period_s: float = DEFAULT_WAVE_PERIOD_S
    wave_kp: float = DEFAULT_WAVE_KP
    wave_ki: float = DEFAULT_WAVE_KI
    wave_kd: float = DEFAULT_WAVE_KD
    wave_gravity_ff: float = DEFAULT_WAVE_GRAVITY_FF
    wave_velocity_ff: float = DEFAULT_WAVE_VELOCITY_FF
    wave_max_effort_pct: float = DEFAULT_WAVE_MAX_EFFORT_PCT


@dataclass
class TelemetryPoint:
    t: float
    position_m: float
    speed_mps: float
    duty_pct: float
    wave_ref_m: Optional[float] = None


@dataclass
class HallTracePoint:
    t: float
    state_a: int
    state_b: int


@dataclass
class MagTelemetryPoint:
    t: float
    x_ut: float
    y_ut: float
    z_ut: float


@dataclass
class RuntimeState:
    mode: ControlMode = ControlMode.IDLE
    motion_intent: MotionIntent = MotionIntent.NONE
    applied_motion_intent: MotionIntent = MotionIntent.NONE
    current_duty_pct: float = PWM_NEUTRAL
    enable_output: bool = False
    raw_position_m: float = 0.0
    zero_offset_m: float = 0.0
    displayed_position_m: float = 0.0
    speed_mps: float = 0.0
    last_tick_time: float = 0.0
    tick_count: int = 0
    fault_latched: bool = False
    fault_message: str = ""
    status_message: str = "Ready"
    active_wave_target_m: Optional[float] = None
    wave_start_reference_m: float = 0.0
    wave_leg: str = "TOP"
    wave_phase_time: float = 0.0
    wave_reference_m: Optional[float] = None
    wave_pid_integral: float = 0.0
    wave_pid_prev_error: float = 0.0
    wave_pid_output: float = 0.0
    active_client_id: Optional[str] = None
    last_ui_heartbeat: float = 0.0
    last_manual_hold: float = 0.0
    estimator_status: str = "Waiting for magnetometer phase"


class MotorController:
    def __init__(self, hardware: HardwareInterface) -> None:
        self.hw = hardware
        self.lock = threading.RLock()
        self.cfg = DashboardConfig()
        self.state = RuntimeState()
        self._shutdown = threading.Event()
        self._start_time = time.monotonic()
        self._history: Deque[TelemetryPoint] = deque(maxlen=int(STATUS_HISTORY_SECONDS / HISTORY_SAMPLE_DT) + 20)
        self._hall_trace: Deque[HallTracePoint] = deque(maxlen=4000)
        self._mag_history: Deque[MagTelemetryPoint] = deque(maxlen=int(DETAIL_HISTORY_SECONDS / MAG_HISTORY_DT) + 40)
        self._manual_requested_direction = MotionIntent.NONE
        self._last_history_sample = 0.0
        # Per-sensor last raw GPIO levels (None until the first edge arrives
        # for each sensor). A "tick" fires only on an activation transition
        # of one of these — see _process_hall_edge_locked.
        self._last_hall_a_state: Optional[int] = None
        self._last_hall_b_state: Optional[int] = None
        # Which sensor fired the most recent accepted activation. Used to
        # enforce strict A↔B alternation: two activations in a row from the
        # same sensor mean the wheel oscillated around one magnet without
        # actually advancing to the next one, so the repeat is rejected.
        # This recreates the latching behaviour of the old SS41 and prevents
        # vibration at reversal points from generating spurious ticks.
        self._last_activation_sensor_id: Optional[int] = None
        # Per-sensor accepted-activation counters. These only increment when
        # the alternation rule accepts the edge, so they're the "real tick"
        # counts per sensor. Their sum equals state.tick_count.
        self._ticks_a: int = 0
        self._ticks_b: int = 0
        # Count of rejected same-sensor repeat activations — useful for
        # diagnosing excessive jitter in the sensor-detail plot / logs.
        self._rejected_same_sensor_activations: int = 0
        self._hall_last_edge_time: Optional[float] = None
        self._last_tick_dt: float = 0.0
        self._tick_samples: Deque[tuple[float, float]] = deque(maxlen=SPEED_ESTIMATE_MAX_SAMPLES)
        self._last_tick_sign: float = 0.0
        self._estimated_tick_interval: float = 0.0

        # Magnetometer phase estimator state.
        self._latest_mag_x: Optional[float] = None
        self._latest_mag_y: Optional[float] = None
        self._latest_mag_z: Optional[float] = None
        self._mag_last_sample_time: float = 0.0
        self._mag_last_error: str = "Waiting for first sample"
        self._last_mag_history_time: float = 0.0

        self._mag_filt_x: Optional[float] = None
        self._mag_filt_y: Optional[float] = None
        self._mag_x_min: Optional[float] = None
        self._mag_x_max: Optional[float] = None
        self._mag_y_min: Optional[float] = None
        self._mag_y_max: Optional[float] = None

        self._mag_phase_raw: Optional[float] = None
        self._mag_phase_unwrapped: Optional[float] = None
        self._mag_prev_phase_raw: Optional[float] = None
        self._mag_prev_phase_time: Optional[float] = None
        self._mag_phase_velocity_rads: float = 0.0
        self._mag_phase_up_sign: float = 0.0  # 0 = uncalibrated, set by EMA direction
        self._mag_phase_sign_votes: float = 0.0
        self._mag_phase_ready: bool = False

        self._hall_anchor_position_m: float = 0.0
        self._last_hall_phase_unwrapped: Optional[float] = None
        self._estimated_edge_phase_step: float = EXPECTED_EDGE_PHASE_STEP
        self._mag_x_span: float = 0.0
        self._mag_y_span: float = 0.0
        self._interp_frac: float = 0.0
        self._phase_speed_mps: float = 0.0
        self._hall_speed_mps: float = 0.0
        self._last_measured_motion_sign: float = 0.0
        self._confirmed_motion_sign: float = 0.0  # sign actually used for position accumulation
        self._pending_sign: float = 0.0  # candidate new sign awaiting confirmation
        self._pending_sign_count: int = 0  # consecutive ticks agreeing on pending sign
        self._SIGN_CONFIRM_TICKS: int = 4  # require N consecutive ticks before accepting a sign change

        # EMA cross-product direction detection (robust, filtered)
        self._ema_cross: float = 0.0
        self._ema_rotation_sign: float = 0.0  # +1, -1, or 0 (unknown)
        self._ema_direction_calibrated: bool = False  # True once we know cross sign → UP
        self._ema_direction_map: float = 1.0  # +1 if positive cross = UP
        self._ema_cal_votes: float = 0.0
        self._ema_cal_samples: int = 0

        self._last_saved_wave_config_json: Optional[str] = None
        self._load_persisted_wave_config()
        self._sanitize_config_locked()
        self._wave_runtime_period_s: float = float(self.cfg.wave_period_s)
        self._pending_wave_period_s: Optional[float] = None

        self.hw.start()

        # Seed the per-sensor state trackers with the current raw GPIO levels
        # so the first edge callback that arrives is interpreted as a proper
        # transition rather than a "first observation" no-op.
        try:
            initial_a, initial_b = self.hw.read_hall()
            self._last_hall_a_state = int(initial_a)
            self._last_hall_b_state = int(initial_b)
            with self.lock:
                now_rel_init = time.monotonic() - self._start_time
                self._hall_trace.append(
                    HallTracePoint(
                        t=now_rel_init,
                        state_a=self._last_hall_a_state,
                        state_b=self._last_hall_b_state,
                    )
                )
        except Exception:
            # Non-fatal — edge processing will fall back to first-observation
            # initialisation if this read fails.
            pass

        self._hall_thread = threading.Thread(target=self._hall_loop, daemon=True)
        self._mag_thread = threading.Thread(target=self._mag_loop, daemon=True)
        self._control_thread = threading.Thread(target=self._control_loop, daemon=True)
        self._hall_thread.start()
        self._mag_thread.start()
        self._control_thread.start()

    def _wave_config_payload_locked(self) -> Dict[str, float]:
        return {
            "wave_amplitude_m": float(self.cfg.wave_amplitude_m),
            "wave_period_s": float(self.cfg.wave_period_s),
            "wave_kp": float(self.cfg.wave_kp),
            "wave_ki": float(self.cfg.wave_ki),
            "wave_kd": float(self.cfg.wave_kd),
            "wave_gravity_ff": float(self.cfg.wave_gravity_ff),
            "wave_velocity_ff": float(self.cfg.wave_velocity_ff),
            "wave_max_effort_pct": float(self.cfg.wave_max_effort_pct),
        }

    def _load_persisted_wave_config(self) -> None:
        try:
            with open(WAVE_PID_SETTINGS_PATH, "r", encoding="utf-8") as f:
                raw = json.load(f)
        except FileNotFoundError:
            return
        except Exception as exc:
            logging.warning("Failed to load persisted wave PID settings from %s: %s", WAVE_PID_SETTINGS_PATH, exc)
            return

        payload = raw.get("wave_settings") if isinstance(raw, dict) else None
        if not isinstance(payload, dict):
            payload = raw if isinstance(raw, dict) else None
        if not isinstance(payload, dict):
            logging.warning("Persisted wave PID settings file %s did not contain a valid object", WAVE_PID_SETTINGS_PATH)
            return

        for field_name, value in payload.items():
            if field_name in self.cfg.__dataclass_fields__:
                try:
                    setattr(self.cfg, field_name, float(value))
                except Exception:
                    logging.warning("Ignoring invalid persisted value for %s in %s", field_name, WAVE_PID_SETTINGS_PATH)

    def _persist_wave_config_locked(self) -> None:
        payload = {
            "type": "wave-simulator-wave-motion-pid",
            "version": 1,
            "saved_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
            "wave_settings": self._wave_config_payload_locked(),
        }
        serialized = json.dumps(payload, sort_keys=True)
        if serialized == self._last_saved_wave_config_json:
            return

        directory = os.path.dirname(WAVE_PID_SETTINGS_PATH) or "."
        os.makedirs(directory, exist_ok=True)
        temp_path = f"{WAVE_PID_SETTINGS_PATH}.tmp"
        with open(temp_path, "w", encoding="utf-8") as f:
            json.dump(payload, f, indent=2)
            f.write("\n")
        os.replace(temp_path, WAVE_PID_SETTINGS_PATH)
        self._last_saved_wave_config_json = serialized

    # -----------------------------
    # Public API
    # -----------------------------
    def shutdown(self) -> None:
        self._shutdown.set()
        self._safe_hardware_stop()
        self.hw.stop()

    def heartbeat(self, client_id: str) -> Dict:
        now = time.monotonic()
        with self.lock:
            self.state.active_client_id = client_id
            self.state.last_ui_heartbeat = now
            if self.state.mode == ControlMode.FAULT and self.state.fault_message == "UI heartbeat lost while motor was active":
                self.state.status_message = "Browser reconnected. Clear fault to resume."
            return {"ok": True}

    def _active_wave_period_locked(self) -> float:
        if self.state.mode == ControlMode.WAVE:
            return float(self._wave_runtime_period_s)
        return float(self.cfg.wave_period_s)

    def active_wave_period(self) -> float:
        with self.lock:
            return self._active_wave_period_locked()

    def set_config(self, payload: Dict) -> Dict:
        with self.lock:
            for field_name in self.cfg.__dataclass_fields__.keys():
                if field_name in payload:
                    value = float(payload[field_name])
                    setattr(self.cfg, field_name, value)
            self._sanitize_config_locked()

            requested_period = float(self.cfg.wave_period_s)
            if self.state.mode == ControlMode.WAVE:
                if abs(requested_period - self._wave_runtime_period_s) > 1e-9:
                    self._pending_wave_period_s = requested_period
                    self.state.status_message = (
                        f"Settings updated — wave period will change at the next peak to T={requested_period:.2f}s"
                    )
                else:
                    self._pending_wave_period_s = None
                    self.state.status_message = "Settings updated"
            else:
                self._wave_runtime_period_s = requested_period
                self._pending_wave_period_s = None
                self.state.status_message = "Settings updated"

            self._persist_wave_config_locked()
            snapshot = self._capture_status_snapshot_locked(include_detail=False)
        return self._build_status_payload(snapshot)

    def update_wave_params_for_sweep(self, period_s: Optional[float] = None,
                                     amplitude_m: Optional[float] = None,
                                     phase_anchor: Optional[str] = None) -> None:
        """Update wave parameters live without persisting.  Used by the sweep runner.

        If *phase_anchor* is ``"peak"`` or ``"trough"``, ``wave_phase_time`` is
        reset so the new period begins exactly at that phase point.  This
        eliminates the position/velocity discontinuity that would otherwise
        occur when the period changes at an arbitrary phase.

        At a peak  sin(ωt)= 1 → ωt = π/2  → t = T/4
        At a trough sin(ωt)=-1 → ωt = 3π/2 → t = 3T/4
        """
        with self.lock:
            if period_s is not None:
                self.cfg.wave_period_s = period_s
            if amplitude_m is not None:
                self.cfg.wave_amplitude_m = amplitude_m
            self._sanitize_config_locked()

            if period_s is not None:
                self._wave_runtime_period_s = float(self.cfg.wave_period_s)
                self._pending_wave_period_s = None

            if phase_anchor is not None and self.state.mode == ControlMode.WAVE:
                T = self._wave_runtime_period_s
                if phase_anchor == "peak":
                    self.state.wave_phase_time = T / 4.0
                elif phase_anchor == "trough":
                    self.state.wave_phase_time = 3.0 * T / 4.0
                # Also reset PID state to avoid a jerk from stale controller terms
                self.state.wave_pid_integral = 0.0
                self.state.wave_pid_prev_error = 0.0
                self.state.wave_pid_output = 0.0

    def set_zero_here(self) -> Dict:
        with self.lock:
            self.state.zero_offset_m = -self.state.raw_position_m
            self._update_displayed_position_locked()
            self.state.status_message = "Current position set to 0.0 m"
            snapshot = self._capture_status_snapshot_locked(include_detail=False)
        return self._build_status_payload(snapshot)

    def clear_fault(self) -> Dict:
        with self.lock:
            self.state.fault_latched = False
            self.state.fault_message = ""
            self.state.mode = ControlMode.IDLE
            self.state.motion_intent = MotionIntent.NONE
            self.state.applied_motion_intent = MotionIntent.NONE
            self.state.active_wave_target_m = None
            self._wave_runtime_period_s = float(self.cfg.wave_period_s)
            self._pending_wave_period_s = None
            self.state.status_message = "Fault cleared"
            snapshot = self._capture_status_snapshot_locked(include_detail=False)
        return self._build_status_payload(snapshot)

    def kill(self) -> Dict:
        with self.lock:
            self._enter_fault_locked("Kill button pressed")
            snapshot = self._capture_status_snapshot_locked(include_detail=False)
        return self._build_status_payload(snapshot)

    def manual_start(self, client_id: str, direction: str) -> Dict:
        direction_enum = MotionIntent.UP if direction.upper() == "UP" else MotionIntent.DOWN
        now = time.monotonic()
        with self.lock:
            self._require_client_locked(client_id)
            if not self.state.fault_latched:
                self.state.mode = ControlMode.MANUAL
                self.state.motion_intent = direction_enum
                self._manual_requested_direction = direction_enum
                self.state.last_manual_hold = now
                self.state.last_ui_heartbeat = now
                self.state.status_message = f"Manual {direction_enum.value.lower()} command active"
            snapshot = self._capture_status_snapshot_locked(include_detail=False)
        return self._build_status_payload(snapshot)

    def manual_hold(self, client_id: str) -> Dict:
        now = time.monotonic()
        with self.lock:
            self._require_client_locked(client_id)
            self.state.last_manual_hold = now
            self.state.last_ui_heartbeat = now
            return {"ok": True}

    def manual_stop(self, client_id: str) -> Dict:
        with self.lock:
            self._require_client_locked(client_id)
            self._manual_requested_direction = MotionIntent.NONE
            if self.state.mode == ControlMode.MANUAL:
                self.state.mode = ControlMode.IDLE
                self.state.motion_intent = MotionIntent.NONE
                self.state.status_message = "Manual command released"
            snapshot = self._capture_status_snapshot_locked(include_detail=False)
        return self._build_status_payload(snapshot)

    def start_wave(self, client_id: str) -> Dict:
        with self.lock:
            self._require_client_locked(client_id)
            if not self.state.fault_latched:
                self._sanitize_config_locked()
                self._wave_runtime_period_s = float(self.cfg.wave_period_s)
                self._pending_wave_period_s = None
                self.state.wave_start_reference_m = self.state.displayed_position_m
                self.state.wave_phase_time = 0.0
                self.state.wave_pid_integral = 0.0
                self.state.wave_pid_prev_error = 0.0
                self.state.wave_pid_output = 0.0
                self.state.wave_reference_m = self.state.wave_start_reference_m
                self.state.active_wave_target_m = self.state.wave_start_reference_m
                # Start with sine phase at current position (phase=0 → center, moving up)
                self.state.mode = ControlMode.WAVE
                self.state.motion_intent = MotionIntent.UP
                self.state.last_ui_heartbeat = time.monotonic()
                self.state.status_message = (
                    f"Wave PID started: A={self.cfg.wave_amplitude_m:.2f}m T={self.cfg.wave_period_s:.1f}s"
                )
            snapshot = self._capture_status_snapshot_locked(include_detail=False)
        return self._build_status_payload(snapshot)

    def stop_wave(self, client_id: str) -> Dict:
        with self.lock:
            self._require_client_locked(client_id)
            if self.state.mode == ControlMode.WAVE:
                self.state.mode = ControlMode.IDLE
                self.state.motion_intent = MotionIntent.NONE
                self.state.active_wave_target_m = None
                self.state.wave_reference_m = None
                self.state.wave_pid_integral = 0.0
                self.state.wave_pid_prev_error = 0.0
                self.state.wave_pid_output = 0.0
                self._wave_runtime_period_s = float(self.cfg.wave_period_s)
                self._pending_wave_period_s = None
                self.state.status_message = "Wave stopped"
            snapshot = self._capture_status_snapshot_locked(include_detail=False)
        return self._build_status_payload(snapshot)

    def status(self, include_detail: bool = False) -> Dict:
        with self.lock:
            snapshot = self._capture_status_snapshot_locked(include_detail=include_detail)
        return self._build_status_payload(snapshot)

    # -----------------------------
    # Internals
    # -----------------------------
    def _safe_hardware_stop(self) -> None:
        try:
            self.hw.set_duty(PWM_NEUTRAL)
            self.hw.set_enable(False)
            if isinstance(self.hw, SimHardware):
                self.hw.set_command_direction(0)
        except Exception:
            pass

    def _require_client_locked(self, client_id: str) -> None:
        self.state.active_client_id = client_id

    def _sanitize_config_locked(self) -> None:
        # Duty cycles
        for name in ("manual_up_duty", "manual_down_duty"):
            setattr(self.cfg, name, max(0.0, min(100.0, getattr(self.cfg, name))))

        # Idle hold trim is a signed effort around neutral.
        self.cfg.idle_hold_effort_pct = max(
            -IDLE_HOLD_MAX_EFFORT_PCT,
            min(IDLE_HOLD_MAX_EFFORT_PCT, self.cfg.idle_hold_effort_pct),
        )

        # Ramp rates must never be zero.
        for name in ("ramp_to_neutral_pct_per_s", "manual_apply_ramp_pct_per_s"):
            setattr(self.cfg, name, max(1.0, min(200.0, getattr(self.cfg, name))))

        # Soft limits.
        self.cfg.upper_soft_limit_m = max(self.cfg.upper_soft_limit_m, self.cfg.lower_soft_limit_m + 0.01)
        self.cfg.lower_soft_limit_m = min(self.cfg.lower_soft_limit_m, self.cfg.upper_soft_limit_m - 0.01)

        # Wave PID parameters.
        self.cfg.wave_amplitude_m = max(0.01, min(5.0, self.cfg.wave_amplitude_m))
        self.cfg.wave_period_s = max(0.5, min(60.0, self.cfg.wave_period_s))
        self.cfg.wave_kp = max(0.0, min(200.0, self.cfg.wave_kp))
        self.cfg.wave_ki = max(0.0, min(100.0, self.cfg.wave_ki))
        self.cfg.wave_kd = max(0.0, min(100.0, self.cfg.wave_kd))
        self.cfg.wave_gravity_ff = max(-50.0, min(50.0, self.cfg.wave_gravity_ff))
        self.cfg.wave_velocity_ff = max(0.0, min(100.0, self.cfg.wave_velocity_ff))
        self.cfg.wave_max_effort_pct = max(1.0, min(50.0, self.cfg.wave_max_effort_pct))

    def _enter_fault_locked(self, message: str) -> None:
        self.state.fault_latched = True
        self.state.fault_message = message
        self.state.mode = ControlMode.FAULT
        self.state.motion_intent = MotionIntent.NONE
        self.state.applied_motion_intent = MotionIntent.NONE
        self.state.active_wave_target_m = None
        self.state.wave_reference_m = None
        self.state.wave_pid_integral = 0.0
        self.state.wave_pid_prev_error = 0.0
        self.state.wave_pid_output = 0.0
        self._wave_runtime_period_s = float(self.cfg.wave_period_s)
        self._pending_wave_period_s = None
        self.state.status_message = message

    def _update_displayed_position_locked(self) -> None:
        self.state.displayed_position_m = self.state.raw_position_m + self.state.zero_offset_m

    def _prune_detail_history_locked(self, now_rel: float) -> None:
        cutoff = now_rel - DETAIL_HISTORY_SECONDS
        while self._hall_trace and self._hall_trace[0].t < cutoff:
            self._hall_trace.popleft()
        while self._mag_history and self._mag_history[0].t < cutoff:
            self._mag_history.popleft()

    def _mag_loop(self) -> None:
        next_poll = time.monotonic()
        while not self._shutdown.is_set():
            try:
                sample = self.hw.read_magnetometer()
                now = time.monotonic()
                if sample is not None:
                    now_rel = now - self._start_time
                    mx = float(sample.get("x_ut", 0.0))
                    my = float(sample.get("y_ut", 0.0))
                    mz = float(sample.get("z_ut", 0.0))
                    with self.lock:
                        self._mag_last_sample_time = now
                        self._mag_last_error = "OK"
                        self._latest_mag_x = mx
                        self._latest_mag_y = my
                        self._latest_mag_z = mz

                        self._update_mag_phase_locked(mx, my, now)

                        if (now - self._last_mag_history_time) >= MAG_HISTORY_DT:
                            self._last_mag_history_time = now
                            self._prune_detail_history_locked(now_rel)
                            self._mag_history.append(
                                MagTelemetryPoint(
                                    t=now_rel,
                                    x_ut=mx,
                                    y_ut=my,
                                    z_ut=mz,
                                )
                            )
                now_sleep = time.monotonic()
                if next_poll < now_sleep:
                    next_poll = now_sleep
                next_poll += MAG_POLL_DT
                sleep_s = max(0.0, next_poll - time.monotonic())
                time.sleep(sleep_s)
            except Exception as exc:
                with self.lock:
                    self._mag_last_error = str(exc)
                    self.state.estimator_status = f"Mag read error: {exc}"
                next_poll = time.monotonic() + 0.05
                time.sleep(0.05)

    def _wrap_pi(self, angle: float) -> float:
        while angle > math.pi:
            angle -= 2.0 * math.pi
        while angle < -math.pi:
            angle += 2.0 * math.pi
        return angle

    @staticmethod
    def _clamp(value: float, lo: float, hi: float) -> float:
        return max(lo, min(hi, value))

    @staticmethod
    def _alpha_from_tau(dt: float, tau_s: float) -> float:
        if tau_s <= 1e-6:
            return 1.0
        return max(0.0, min(1.0, dt / (tau_s + dt)))

    def _update_mag_phase_locked(self, mx: float, my: float, now: float) -> None:
        self._latest_mag_x = mx
        self._latest_mag_y = my

        if self._mag_prev_phase_time is None:
            dt = MAG_POLL_DT
        else:
            dt = max(1e-4, now - self._mag_prev_phase_time)

        filt_alpha = self._alpha_from_tau(dt, MAG_FILTER_TAU_S)
        if self._mag_filt_x is None:
            self._mag_filt_x = mx
            self._mag_filt_y = my
        else:
            prev_fx = self._mag_filt_x
            prev_fy = self._mag_filt_y
            self._mag_filt_x += filt_alpha * (mx - self._mag_filt_x)
            self._mag_filt_y += filt_alpha * (my - self._mag_filt_y)

            # --- EMA cross-product direction detection ---
            fx = self._mag_filt_x
            fy = self._mag_filt_y
            dx = fx - prev_fx
            dy = fy - prev_fy
            if abs(dx) > 0.01 or abs(dy) > 0.01:
                cross = prev_fx * fy - fx * prev_fy
                EMA_ALPHA = 0.04
                HYST = 2.0
                self._ema_cross += EMA_ALPHA * (cross - self._ema_cross)
            else:
                # Stale — decay toward zero
                self._ema_cross *= 0.997

            ema = self._ema_cross
            if self._ema_rotation_sign == 0.0:
                if ema > HYST:
                    self._ema_rotation_sign = 1.0
                elif ema < -HYST:
                    self._ema_rotation_sign = -1.0
            elif self._ema_rotation_sign > 0 and ema < -HYST:
                self._ema_rotation_sign = -1.0
            elif self._ema_rotation_sign < 0 and ema > HYST:
                self._ema_rotation_sign = 1.0
            if abs(ema) < HYST * 0.2:
                self._ema_rotation_sign = 0.0

        fx = self._mag_filt_x
        fy = self._mag_filt_y

        if self._mag_x_min is None:
            self._mag_x_min = self._mag_x_max = fx
            self._mag_y_min = self._mag_y_max = fy
        else:
            env_alpha = self._alpha_from_tau(dt, MAG_ENV_TAU_S)
            if fx < self._mag_x_min:
                self._mag_x_min = fx
            else:
                self._mag_x_min += env_alpha * (fx - self._mag_x_min)
            if fx > self._mag_x_max:
                self._mag_x_max = fx
            else:
                self._mag_x_max += env_alpha * (fx - self._mag_x_max)

            if fy < self._mag_y_min:
                self._mag_y_min = fy
            else:
                self._mag_y_min += env_alpha * (fy - self._mag_y_min)
            if fy > self._mag_y_max:
                self._mag_y_max = fy
            else:
                self._mag_y_max += env_alpha * (fy - self._mag_y_max)

        x_center = 0.5 * (self._mag_x_min + self._mag_x_max)
        y_center = 0.5 * (self._mag_y_min + self._mag_y_max)
        x_span = max(MAG_SPAN_FLOOR_UT, 0.5 * (self._mag_x_max - self._mag_x_min))
        y_span = max(MAG_SPAN_FLOOR_UT, 0.5 * (self._mag_y_max - self._mag_y_min))
        self._mag_x_span = x_span
        self._mag_y_span = y_span

        x_norm = (fx - x_center) / x_span
        y_norm = (fy - y_center) / y_span
        phase_raw = math.atan2(y_norm, x_norm)
        self._mag_phase_raw = phase_raw
        self._mag_phase_ready = (x_span > MAG_READY_MIN_SPAN_UT) or (y_span > MAG_READY_MIN_SPAN_UT)

        if self._mag_prev_phase_raw is None or self._mag_prev_phase_time is None:
            self._mag_prev_phase_raw = phase_raw
            self._mag_prev_phase_time = now
            self._mag_phase_unwrapped = phase_raw
            self._phase_speed_mps = 0.0
            self._interp_frac = 0.0
            self.state.estimator_status = "Learning magnetometer phase"
            return

        dphase = self._wrap_pi(phase_raw - self._mag_prev_phase_raw)
        self._mag_phase_unwrapped = (self._mag_phase_unwrapped if self._mag_phase_unwrapped is not None else phase_raw) + dphase

        vel_raw = self._clamp(dphase / dt, -MAG_PHASE_VEL_MAX_RADS, MAG_PHASE_VEL_MAX_RADS)
        vel_alpha = self._alpha_from_tau(dt, MAG_PHASE_VEL_TAU_S)
        self._mag_phase_velocity_rads += vel_alpha * (vel_raw - self._mag_phase_velocity_rads)

        self._mag_prev_phase_raw = phase_raw
        self._mag_prev_phase_time = now

        if self._estimated_edge_phase_step > MAG_PHASE_STEP_MIN:
            phase_speed_raw = (
                (self._mag_phase_velocity_rads * self._mag_phase_up_sign)
                / self._estimated_edge_phase_step
            ) * TRAVEL_PER_TICK_M
        else:
            phase_speed_raw = 0.0

        phase_speed_target = 0.0 if abs(phase_speed_raw) < PHASE_ZERO_SPEED_MPS else phase_speed_raw
        self._phase_speed_mps += vel_alpha * (phase_speed_target - self._phase_speed_mps)

        # Only do interpolation if EMA direction is calibrated and phase up sign is set
        if (self._ema_direction_calibrated and self._mag_phase_up_sign != 0.0
                and self._last_hall_phase_unwrapped is not None
                and self._mag_phase_unwrapped is not None
                and self._estimated_edge_phase_step > MAG_PHASE_STEP_MIN):
            physical_phase_delta = (self._mag_phase_unwrapped - self._last_hall_phase_unwrapped) * self._mag_phase_up_sign
            frac_target = self._clamp(physical_phase_delta / self._estimated_edge_phase_step, -MAG_INTERP_MAX_FRACTION, MAG_INTERP_MAX_FRACTION)
            if abs(self._phase_speed_mps) < PHASE_ZERO_SPEED_MPS and abs(frac_target) < MAG_INTERP_HOLD_FRACTION:
                frac_target = 0.0
            interp_alpha = self._alpha_from_tau(dt, MAG_INTERP_TAU_S)
            self._interp_frac += interp_alpha * (frac_target - self._interp_frac)
            self.state.raw_position_m = self._hall_anchor_position_m + (self._interp_frac * TRAVEL_PER_TICK_M)
            self._update_displayed_position_locked()

        cal_status = "OK" if self._ema_direction_calibrated else f"cal {self._ema_cal_samples}/8"
        motion_label = "HOLD"
        if self._ema_rotation_sign != 0.0 and self._ema_direction_calibrated:
            motion_sign = self._ema_rotation_sign * self._ema_direction_map
            motion_label = "UP" if motion_sign > 0 else "DOWN"

        if self._mag_phase_ready:
            self.state.estimator_status = (
                f"Phase ready | dir={cal_status} "
                f"| ema={self._ema_cross:.1f} rot={self._ema_rotation_sign:+.0f} "
                f"| interp={self._interp_frac:+.2f} tick | motion={motion_label} "
                f"| span=({self._mag_x_span:.1f},{self._mag_y_span:.1f})uT | step={self._estimated_edge_phase_step:.2f}rad"
            )
        else:
            self.state.estimator_status = f"Learning mag envelope | dir={cal_status} | span=({self._mag_x_span:.1f},{self._mag_y_span:.1f})uT"


    def _hall_loop(self) -> None:
        q = self.hw.hall_edge_queue
        use_interrupts = q is not None
        # What raw GPIO level means "magnet detected" — derived from the
        # HALL_ACTIVE_LOW flag once so it isn't re-computed on every edge.
        active_level = 0 if HALL_ACTIVE_LOW else 1
        while not self._shutdown.is_set():
            try:
                if use_interrupts:
                    # Drain all queued edge events from the interrupt callbacks.
                    # Each entry is (time, sensor_id, raw_level).
                    edges = []
                    while q:
                        try:
                            edges.append(q.popleft())
                        except IndexError:
                            break
                    if edges:
                        with self.lock:
                            for edge_time, sensor_id, raw_level in edges:
                                self._process_hall_edge_locked(
                                    edge_time, int(sensor_id), int(raw_level), active_level
                                )
                    time.sleep(0.002)
                else:
                    # Polling fallback (simulation only). Synthesise edge
                    # events from the current state of both sensors.
                    a_state, b_state = self.hw.read_hall()
                    now = time.monotonic()
                    with self.lock:
                        if self._last_hall_a_state is None or int(a_state) != self._last_hall_a_state:
                            self._process_hall_edge_locked(
                                now, RpiHardware.SENSOR_A, int(a_state), active_level
                            )
                        if self._last_hall_b_state is None or int(b_state) != self._last_hall_b_state:
                            self._process_hall_edge_locked(
                                now, RpiHardware.SENSOR_B, int(b_state), active_level
                            )
                    time.sleep(HALL_POLL_DT)
            except Exception as exc:
                with self.lock:
                    self._enter_fault_locked(f"Hall sensor read error: {exc}")
                time.sleep(0.1)

    def _process_hall_edge_locked(
        self, now: float, sensor_id: int, raw_level: int, active_level: int
    ) -> None:
        """Process one raw GPIO edge from a Hall sensor.

        A *tick* (wheel position advancement) fires ONLY on an activation edge
        — a transition from the resting level to the active level — on either
        sensor. Release (deactivation) edges are still recorded on the trace
        for diagnostics but do not advance position.
        """
        now_rel = now - self._start_time

        # Capture the previous state for this sensor, then update it.
        if sensor_id == RpiHardware.SENSOR_A:
            prev = self._last_hall_a_state
            self._last_hall_a_state = raw_level
        else:
            prev = self._last_hall_b_state
            self._last_hall_b_state = raw_level

        # First-ever event for this sensor — no edge direction yet, just
        # record the state on the trace.
        if prev is None:
            self._prune_detail_history_locked(now_rel)
            self._append_hall_trace_point_locked(now_rel)
            return

        # Not an actual transition (shouldn't happen from an edge interrupt,
        # but possible if polling mode pushes duplicate reads).
        if raw_level == prev:
            return

        # We have a real edge. Decide whether it's an activation edge.
        is_activation = (raw_level == active_level)

        # Always log the edge on the trace, pre- and post-transition snapshots
        # so the plot shows crisp vertical lines (same technique as the old code).
        self._prune_detail_history_locked(now_rel)
        self._append_hall_trace_point_locked(now_rel, force_prev=True, sensor_id=sensor_id, prev_level=prev)
        self._append_hall_trace_point_locked(now_rel)

        if not is_activation:
            # Release edge — not a tick. The trace update above is enough.
            return

        # --- A↔B alternation (software latch) ---
        # In a physically-consistent rotation (either direction), the two
        # sensors' activation edges strictly alternate, because the 72 rim
        # magnets alternate N-S-N-S. If the same sensor activates twice in
        # a row, the wheel has oscillated back and forth over a single
        # magnet's detection zone without actually crossing to the adjacent
        # magnet — a situation that happens readily at motion reversals
        # when motor torque reverses but the rope + counterbalance + motor
        # inertia cause brief back-and-forth judder. The old latching SS41
        # was naturally immune to this; with unipolar sensors we have to
        # enforce the equivalent behaviour in software.
        if self._last_activation_sensor_id is not None and sensor_id == self._last_activation_sensor_id:
            self._rejected_same_sensor_activations += 1
            return

        # Activation edge from the expected alternating sensor — accept it.
        self._last_activation_sensor_id = sensor_id

        # Activation edge — candidate for a tick.
        if self._hall_last_edge_time is None:
            # First-ever activation edge — no previous edge timestamp yet,
            # so we can't compute a valid dt. Record the time so the next
            # activation produces a valid tick interval.
            self._hall_last_edge_time = now
            return

        dt = now - self._hall_last_edge_time
        if dt < MIN_VALID_TICK_DT:
            # Too fast to be a real mechanical tick — bounce filter.
            return

        # A real tick is firing — account for it per-sensor so the two
        # counters always sum to self.state.tick_count.
        if sensor_id == RpiHardware.SENSOR_A:
            self._ticks_a += 1
        else:
            self._ticks_b += 1
        self._hall_last_edge_time = now
        self._apply_hall_tick_locked(dt, now)

    def _append_hall_trace_point_locked(
        self,
        now_rel: float,
        force_prev: bool = False,
        sensor_id: Optional[int] = None,
        prev_level: Optional[int] = None,
    ) -> None:
        """Append a trace point capturing the joint state of both sensors.

        When force_prev=True, temporarily substitute the given sensor's
        previous level so the resulting point reflects the state an instant
        before a transition (used to render crisp step edges on the plot).
        """
        a = self._last_hall_a_state if self._last_hall_a_state is not None else 0
        b = self._last_hall_b_state if self._last_hall_b_state is not None else 0
        if force_prev and prev_level is not None:
            if sensor_id == RpiHardware.SENSOR_A:
                a = prev_level
            elif sensor_id == RpiHardware.SENSOR_B:
                b = prev_level
        self._hall_trace.append(HallTracePoint(t=now_rel, state_a=int(a), state_b=int(b)))

    def _prune_speed_samples_locked(self, now: float) -> None:
        cutoff = now - SPEED_ESTIMATE_WINDOW_S
        while self._tick_samples and self._tick_samples[0][0] < cutoff:
            self._tick_samples.popleft()

    def _estimate_speed_from_window_locked(self, fallback_speed_mps: float) -> float:
        samples = list(self._tick_samples)
        if len(samples) < SPEED_ESTIMATE_MIN_SAMPLES:
            return fallback_speed_mps

        t0 = samples[0][0]
        xs = [pos for _, pos in samples]
        ts = [t - t0 for t, _ in samples]

        mean_t = sum(ts) / len(ts)
        mean_x = sum(xs) / len(xs)

        var_t = sum((t - mean_t) ** 2 for t in ts)
        if var_t <= 1e-12:
            return fallback_speed_mps

        cov_tx = sum((t - mean_t) * (x - mean_x) for t, x in zip(ts, xs))
        return cov_tx / var_t

    def _infer_motion_sign_locked(self, now: float) -> Optional[float]:
        """Return +1 (UP), -1 (DOWN), or None (unknown).

        Preference order:
          1. Magnetometer phase-speed sign when its magnitude is clearly above
             PHASE_SIGN_SPEED_MPS. This is a ~50 ms-filtered rope velocity
             estimate derived from the magnetometer phase. It reverses sign
             promptly when the wheel reverses — far faster than the EMA
             cross-product, which has to integrate through zero.
          2. EMA cross-product (robust steady-state fallback).
        Both require that the phase-up-sign calibration has completed.
        """
        # Preference 1: fresh, signed phase-speed.
        if self._mag_phase_up_sign != 0.0 and abs(self._phase_speed_mps) >= PHASE_SIGN_SPEED_MPS:
            return 1.0 if self._phase_speed_mps > 0 else -1.0

        # Preference 2: EMA cross-product — the long-standing fallback.
        if not self._ema_direction_calibrated or self._ema_rotation_sign == 0.0:
            return None

        ema_motion = self._ema_rotation_sign * self._ema_direction_map

        # During reversals the EMA lags — if commanded intent disagrees and
        # the EMA cross product is weakening (heading toward zero), trust
        # the command since the motor is actively driving the new direction.
        commanded = self.state.applied_motion_intent
        if commanded != MotionIntent.NONE:
            cmd_sign = 1.0 if commanded == MotionIntent.UP else -1.0
            if cmd_sign != ema_motion and abs(self._ema_cross) < 4.0:
                return None  # fall back to commanded intent in caller

        return ema_motion


    def _apply_hall_tick_locked(self, dt: float, now: float) -> None:
        sign = self._infer_motion_sign_locked(now)
        commanded_intent = self.state.applied_motion_intent

        if sign is None:
            if commanded_intent == MotionIntent.UP:
                sign = 1.0
            elif commanded_intent == MotionIntent.DOWN:
                sign = -1.0
            elif self._last_measured_motion_sign:
                sign = self._last_measured_motion_sign
            else:
                sign = -1.0  # gravity sag assumption

        # NOTE: A previous version of this code gated sign changes behind an
        # N-tick confirmation and retroactively "corrected" the last (N-1)
        # ticks when a direction flip was confirmed, on the assumption that
        # the direction inference had been lagging. With the new two-
        # unipolar-sensor setup we see more ticks during a reversal because
        # the wheel legitimately *overshoots* — inertia keeps it rotating in
        # the old direction for a few ticks after the motor has already
        # reversed torque. Those overshoot ticks carry genuine motion in the
        # old direction, so "correcting" them is wrong and introduced a
        # large (6 * TRAVEL_PER_TICK_M) synthetic position jump at every
        # reversal. That jump upset the wave-mode PID badly, which then
        # over-commanded the motor for a fraction of a second. Gravity
        # assisted the over-command on the DOWN side but opposed it on the
        # UP side, causing a net downward physical drift even though the
        # displayed position looked fine. The sign is now applied directly
        # with no retroactive correction; any misdirected individual ticks
        # produce small symmetric errors that average out over a cycle.
        # --- (legacy sign-confirmation state kept for snapshot continuity) ---
        self._confirmed_motion_sign = sign
        self._pending_sign = sign
        self._pending_sign_count = 0

        if self.state.last_tick_time and (now - self.state.last_tick_time) > (SPEED_ESTIMATE_WINDOW_S * 1.5):
            self._tick_samples.clear()

        edge_phase = self._mag_phase_unwrapped
        if edge_phase is not None and self._last_hall_phase_unwrapped is not None and self._mag_phase_ready:
            phase_step = abs((edge_phase - self._last_hall_phase_unwrapped) * self._mag_phase_up_sign)
            if EDGE_PHASE_STEP_MIN_ACCEPT <= phase_step <= EDGE_PHASE_STEP_MAX_ACCEPT:
                self._estimated_edge_phase_step = (
                    (1.0 - EDGE_PHASE_STEP_ADAPT_GAIN) * self._estimated_edge_phase_step
                    + EDGE_PHASE_STEP_ADAPT_GAIN * phase_step
                )

        signed_travel_m = sign * TRAVEL_PER_TICK_M
        self._hall_anchor_position_m += signed_travel_m
        if edge_phase is not None:
            self._last_hall_phase_unwrapped = edge_phase
        self._interp_frac = 0.0
        self.state.raw_position_m = self._hall_anchor_position_m
        self._update_displayed_position_locked()

        self._tick_samples.append((now, self.state.raw_position_m))
        self._prune_speed_samples_locked(now)

        fallback_speed_mps = signed_travel_m / dt
        new_speed = self._estimate_speed_from_window_locked(fallback_speed_mps)

        # Clamp rate of change — the system can't physically accelerate faster
        # than MAX_SPEED_SLEW_MPS2, so any jump beyond that is a glitch.
        max_delta = MAX_SPEED_SLEW_MPS2 * dt
        prev_speed = self._hall_speed_mps
        delta = new_speed - prev_speed
        if abs(delta) > max_delta:
            new_speed = prev_speed + max_delta * (1.0 if delta > 0 else -1.0)

        self._hall_speed_mps = new_speed
        self.state.speed_mps = self._hall_speed_mps

        if len(self._tick_samples) >= 2:
            span_dt = self._tick_samples[-1][0] - self._tick_samples[0][0]
            span_edges = len(self._tick_samples) - 1
            if span_dt > 1e-6 and span_edges > 0:
                self._estimated_tick_interval = span_dt / span_edges
            else:
                self._estimated_tick_interval = dt
        else:
            self._estimated_tick_interval = dt

        self._last_tick_sign = sign
        self._last_measured_motion_sign = sign
        self._last_tick_dt = dt
        self.state.last_tick_time = now
        self.state.tick_count += 1

        # --- Calibrate EMA direction at Hall tick time ---
        # At this point the wheel IS turning (we just got a Hall edge).
        # Only calibrate when we have multiple consistent ticks (established motion,
        # not a transient where gravity might oppose the command).
        if (not self._ema_direction_calibrated
                and self._ema_rotation_sign != 0.0
                and len(self._tick_samples) >= 4):  # 4+ ticks without direction change
            commanded = self.state.applied_motion_intent
            if commanded in (MotionIntent.UP, MotionIntent.DOWN):
                expected = 1.0 if commanded == MotionIntent.UP else -1.0
                self._ema_cal_votes += expected * self._ema_rotation_sign
                self._ema_cal_samples += 1
                if self._ema_cal_samples >= 6 and abs(self._ema_cal_votes) >= 4:
                    self._ema_direction_map = 1.0 if self._ema_cal_votes > 0 else -1.0
                    self._ema_direction_calibrated = True
                    # Set phase up sign for interpolation
                    if abs(self._mag_phase_velocity_rads) > 1.0:
                        vel_sign = 1.0 if self._mag_phase_velocity_rads > 0 else -1.0
                        motion_sign = self._ema_rotation_sign * self._ema_direction_map
                        self._mag_phase_up_sign = motion_sign * vel_sign


    def _control_loop(self) -> None:
        last = time.monotonic()
        while not self._shutdown.is_set():
            now = time.monotonic()
            dt = max(0.001, now - last)
            last = now
            try:
                with self.lock:
                    self._control_step_locked(now, dt)
            except Exception as exc:
                with self.lock:
                    self._enter_fault_locked(f"Control loop error: {exc}")
                self._safe_hardware_stop()
            time.sleep(CONTROL_DT)

    def _control_step_locked(self, now: float, dt: float) -> None:
        hall_recent = False
        if self.state.last_tick_time:
            gap = now - self.state.last_tick_time
            hall_timeout = max(
                0.18,
                min(
                    SPEED_DECAY_TIMEOUT,
                    (self._estimated_tick_interval * 2.5) if self._estimated_tick_interval > 0 else SPEED_DECAY_TIMEOUT,
                ),
            )
            hall_recent = gap <= hall_timeout

        if hall_recent:
            target_speed = self._hall_speed_mps
        else:
            target_speed = 0.0
            self._tick_samples.clear()
            self._last_tick_sign = 0.0

        speed_alpha = self._alpha_from_tau(dt, 0.08)
        self.state.speed_mps += speed_alpha * (target_speed - self.state.speed_mps)
        if abs(self.state.speed_mps) < PHASE_ZERO_SPEED_MPS and target_speed == 0.0:
            self.state.speed_mps = 0.0

        self._update_displayed_position_locked()
        self._sanitize_config_locked()

        ui_alive = (now - self.state.last_ui_heartbeat) <= UI_HEARTBEAT_TIMEOUT
        manual_alive = (now - self.state.last_manual_hold) <= MANUAL_HOLD_TIMEOUT

        if self.state.mode in (ControlMode.MANUAL, ControlMode.WAVE) and not ui_alive:
            self._enter_fault_locked("UI heartbeat lost while motor was active")

        desired_intent = MotionIntent.NONE
        desired_duty = PWM_NEUTRAL

        if self.state.fault_latched:
            desired_intent = MotionIntent.NONE
            desired_duty = PWM_NEUTRAL
        elif self.state.mode == ControlMode.MANUAL:
            if self._manual_requested_direction == MotionIntent.NONE or not manual_alive:
                self.state.mode = ControlMode.IDLE
                self.state.motion_intent = MotionIntent.NONE
                self.state.status_message = "Manual command released"
                desired_intent = MotionIntent.NONE
                desired_duty = PWM_NEUTRAL
            else:
                desired_intent = self._manual_requested_direction
                self.state.motion_intent = desired_intent
                desired_duty = self.cfg.manual_up_duty if desired_intent == MotionIntent.UP else self.cfg.manual_down_duty
        elif self.state.mode == ControlMode.WAVE:
            desired_intent, desired_duty = self._wave_command_locked(dt)
        else:
            desired_intent, desired_duty = self._idle_hold_command_locked()

        limit_message = self._soft_limit_violation_locked(desired_intent)
        if limit_message is not None:
            self._enter_fault_locked(limit_message)
            desired_intent = MotionIntent.NONE
            desired_duty = PWM_NEUTRAL

        if self.state.mode == ControlMode.WAVE:
            # PID output is already smooth — apply directly, no ramping
            self.state.current_duty_pct = max(0.0, min(100.0, desired_duty))
            new_applied_intent = desired_intent
        else:
            applied_target_duty, new_applied_intent, ramp_rate = self._compute_transition_locked(desired_intent, desired_duty)
            max_step = ramp_rate * dt
            self.state.current_duty_pct = self._ramp(self.state.current_duty_pct, applied_target_duty, max_step)

        at_neutral = abs(self.state.current_duty_pct - PWM_NEUTRAL) < 0.2
        enable_output = not (self.state.fault_latched or (new_applied_intent == MotionIntent.NONE and at_neutral))

        self.state.enable_output = enable_output
        self.state.applied_motion_intent = new_applied_intent if enable_output else MotionIntent.NONE

        if isinstance(self.hw, SimHardware):
            sim_dir = 1 if self.state.applied_motion_intent == MotionIntent.UP else -1 if self.state.applied_motion_intent == MotionIntent.DOWN else 0
            self.hw.set_command_direction(sim_dir)

        self.hw.set_duty(self.state.current_duty_pct)
        self.hw.set_enable(enable_output)

        if not enable_output and self.state.mode == ControlMode.FAULT:
            self.state.status_message = self.state.fault_message

        if (now - self._last_history_sample) >= HISTORY_SAMPLE_DT:
            self._last_history_sample = now
            now_rel = now - self._start_time
            self._prune_detail_history_locked(now_rel)
            self._history.append(
                TelemetryPoint(
                    t=now_rel,
                    position_m=self.state.displayed_position_m,
                    speed_mps=self.state.speed_mps,
                    duty_pct=self.state.current_duty_pct,
                    wave_ref_m=self.state.wave_reference_m if self.state.mode == ControlMode.WAVE else None,
                )
            )

    def _wave_command_locked(self, dt: float) -> (MotionIntent, float):
        cfg = self.cfg
        current = self.state.displayed_position_m
        center = self.state.wave_start_reference_m
        amp = cfg.wave_amplitude_m

        # Keep running on the active period until a queued change is applied at
        # the next positive peak, matching the sweep behaviour and avoiding a
        # mid-wave jerk when the period is edited live from the dashboard.
        period = float(self._wave_runtime_period_s)
        phase_before = self.state.wave_phase_time
        phase_after = phase_before + dt
        if self._pending_wave_period_s is not None and period > 0.0:
            omega_old = 2.0 * math.pi / period
            cos_before = math.cos(omega_old * phase_before)
            cos_after = math.cos(omega_old * phase_after)
            if cos_before >= 0.0 and cos_after < 0.0:
                self._wave_runtime_period_s = float(self._pending_wave_period_s)
                self._pending_wave_period_s = None
                period = float(self._wave_runtime_period_s)
                self.state.wave_phase_time = period / 4.0
                self.state.wave_pid_integral = 0.0
                self.state.wave_pid_prev_error = 0.0
                self.state.wave_pid_output = 0.0
                self.state.status_message = f"Wave period applied at peak: T={period:.2f}s"
            else:
                self.state.wave_phase_time = phase_after
        else:
            self.state.wave_phase_time = phase_after

        # Sinusoidal reference: starts at center, moves up first
        t = self.state.wave_phase_time
        omega = 2.0 * math.pi / period
        ref = center + amp * math.sin(omega * t)
        ref_vel = amp * omega * math.cos(omega * t)

        self.state.wave_reference_m = ref
        self.state.active_wave_target_m = ref

        # Determine which half of the wave we're in for display
        phase_mod = (omega * t) % (2.0 * math.pi)
        self.state.wave_leg = "UP" if phase_mod < math.pi else "DOWN"

        # PID error
        error = ref - current
        self.state.wave_pid_integral += error * dt

        # Anti-windup: clamp integral
        max_integral = cfg.wave_max_effort_pct / max(cfg.wave_ki, 0.01)
        self.state.wave_pid_integral = max(-max_integral, min(max_integral, self.state.wave_pid_integral))

        # Derivative (on error)
        if dt > 1e-6:
            d_error = (error - self.state.wave_pid_prev_error) / dt
        else:
            d_error = 0.0
        self.state.wave_pid_prev_error = error

        # PID output: signed effort in percent (positive = up)
        p_term = cfg.wave_kp * error
        i_term = cfg.wave_ki * self.state.wave_pid_integral
        d_term = cfg.wave_kd * d_error

        # Velocity feedforward
        vel_ff = cfg.wave_velocity_ff * ref_vel

        # Gravity feedforward (constant bias, positive = up effort)
        grav_ff = cfg.wave_gravity_ff

        effort = p_term + i_term + d_term + vel_ff + grav_ff

        # Clamp total effort
        max_eff = cfg.wave_max_effort_pct
        effort = max(-max_eff, min(max_eff, effort))
        self.state.wave_pid_output = effort

        # Convert effort to duty: positive effort (up) → duty < 50
        duty = PWM_NEUTRAL - effort

        # Determine intent from effort sign
        if effort > 0.1:
            intent = MotionIntent.UP
        elif effort < -0.1:
            intent = MotionIntent.DOWN
        else:
            intent = MotionIntent.NONE

        self.state.motion_intent = intent
        return intent, duty

    def _idle_hold_command_locked(self) -> (MotionIntent, float):
        effort = self.cfg.idle_hold_effort_pct
        if abs(effort) < 0.05:
            self.state.motion_intent = MotionIntent.NONE
            return MotionIntent.NONE, PWM_NEUTRAL

        if effort > 0:
            intent = MotionIntent.UP
            duty = PWM_NEUTRAL - effort
        else:
            intent = MotionIntent.DOWN
            duty = PWM_NEUTRAL + abs(effort)

        self.state.motion_intent = intent
        return intent, duty

    def _soft_limit_violation_locked(self, desired_intent: MotionIntent) -> Optional[str]:
        pos = self.state.displayed_position_m
        if desired_intent == MotionIntent.UP and pos >= self.cfg.upper_soft_limit_m:
            return f"Upper soft limit reached at {pos:+.3f} m"
        if desired_intent == MotionIntent.DOWN and pos <= self.cfg.lower_soft_limit_m:
            return f"Lower soft limit reached at {pos:+.3f} m"
        return None

    def _compute_transition_locked(self, desired_intent: MotionIntent, desired_duty: float):
        applied = self.state.applied_motion_intent
        current = self.state.current_duty_pct

        if desired_intent == MotionIntent.NONE:
            return PWM_NEUTRAL, MotionIntent.NONE, self.cfg.ramp_to_neutral_pct_per_s

        # Releasing into an idle hold that wants the opposite direction should
        # not pause at neutral first.
        if (
            self.state.mode == ControlMode.IDLE
            and applied != MotionIntent.NONE
            and desired_intent != applied
            and abs(self.cfg.idle_hold_effort_pct) >= 0.05
        ):
            return desired_duty, desired_intent, self.cfg.manual_apply_ramp_pct_per_s

        # For commanded reversals, force a pass through neutral first.
        if applied != MotionIntent.NONE and desired_intent != applied:
            if abs(current - PWM_NEUTRAL) > 0.25:
                return PWM_NEUTRAL, applied, self.cfg.ramp_to_neutral_pct_per_s
            return desired_duty, desired_intent, self.cfg.manual_apply_ramp_pct_per_s

        # Starting from idle or continuing same direction.
        return desired_duty, desired_intent, self.cfg.manual_apply_ramp_pct_per_s

    @staticmethod
    def _ramp(current: float, target: float, step: float) -> float:
        if current < target:
            return min(target, current + step)
        if current > target:
            return max(target, current - step)
        return current

    def _capture_status_snapshot_locked(self, include_detail: bool = False) -> Dict:
        return {
            "start_time": self._start_time,
            "last_hall_a_state": self._last_hall_a_state,
            "last_hall_b_state": self._last_hall_b_state,
            "state": {
                "mode": self.state.mode.value,
                "motion_intent": self.state.motion_intent.value,
                "applied_motion_intent": self.state.applied_motion_intent.value,
                "current_duty_pct": self.state.current_duty_pct,
                "enable_output": self.state.enable_output,
                "raw_position_m": self.state.raw_position_m,
                "zero_offset_m": self.state.zero_offset_m,
                "displayed_position_m": self.state.displayed_position_m,
                "speed_mps": self.state.speed_mps,
                "tick_count": self.state.tick_count,
                "fault_latched": self.state.fault_latched,
                "fault_message": self.state.fault_message,
                "status_message": self.state.status_message,
                "active_wave_target_m": self.state.active_wave_target_m,
                "wave_start_reference_m": self.state.wave_start_reference_m,
                "wave_leg": self.state.wave_leg,
                "wave_reference_m": self.state.wave_reference_m,
                "wave_pid_output": self.state.wave_pid_output,
                "wave_phase_time": self.state.wave_phase_time,
                "last_ui_heartbeat": self.state.last_ui_heartbeat,
                "estimator_status": self.state.estimator_status,
            },
            "config": asdict(self.cfg),
            "history": tuple(self._history),
            "detail": {
                "hall": tuple(self._hall_trace) if include_detail else (),
                "mag": tuple(self._mag_history) if include_detail else (),
            },
            "meta": {
                "simulation": isinstance(self.hw, SimHardware),
                "wheel_radius_m": WHEEL_RADIUS_M,
                "wheel_circumference_m": WHEEL_CIRCUMFERENCE_M,
                "magnet_count": MAGNET_COUNT,
                "transitions_per_revolution": TRANSITIONS_PER_REV,
                "arc_per_magnet_deg": ARC_PER_MAGNET_DEG,
                "travel_per_tick_m": TRAVEL_PER_TICK_M,
                "min_valid_tick_dt_s": MIN_VALID_TICK_DT,
                "neutral_duty_pct": PWM_NEUTRAL,
                "idle_hold_max_effort_pct": IDLE_HOLD_MAX_EFFORT_PCT,
                "detail_history_seconds": DETAIL_HISTORY_SECONDS,
                "mag_phase_ready": self._mag_phase_ready,
                "mag_phase_up_sign": self._mag_phase_up_sign,
                "ema_direction_calibrated": self._ema_direction_calibrated,
                "ema_cross": self._ema_cross,
                "ema_rotation_sign": self._ema_rotation_sign,
                "mag_phase_velocity_rads": self._mag_phase_velocity_rads,
                "phase_speed_mps": self._phase_speed_mps,
                "estimated_edge_phase_step": self._estimated_edge_phase_step,
                "mag_x_span_ut": self._mag_x_span,
                "mag_y_span_ut": self._mag_y_span,
                "mag_last_error": self._mag_last_error,
                "rejected_same_sensor_activations": self._rejected_same_sensor_activations,
                "detail_included": include_detail,
            },
        }

    @staticmethod
    def _downsample(points, max_points: int = 250):
        """Thin a sequence to at most max_points using uniform stride, always keeping last point."""
        if len(points) <= max_points:
            return points
        stride = len(points) / max_points
        indices = [int(i * stride) for i in range(max_points - 1)]
        indices.append(len(points) - 1)
        return [points[i] for i in indices]

    def _build_status_payload(self, snapshot: Dict) -> Dict:
        history = self._downsample(list(snapshot["history"]))
        hall_trace = snapshot["detail"]["hall"]
        mag_history = snapshot["detail"]["mag"]
        now_rel = time.monotonic() - snapshot["start_time"]
        state = snapshot["state"]
        meta = snapshot["meta"]

        hall_t: List[float] = []
        hall_state_a: List[int] = []
        hall_state_b: List[int] = []
        if meta["detail_included"]:
            hall_t = [round(p.t, 4) for p in hall_trace]
            hall_state_a = [int(p.state_a) for p in hall_trace]
            hall_state_b = [int(p.state_b) for p in hall_trace]
            # Extend the trace to "now" with the latest known joint state so
            # the plot doesn't show a dead tail between the last edge and now.
            last_a = snapshot["last_hall_a_state"]
            last_b = snapshot["last_hall_b_state"]
            if last_a is not None and last_b is not None and (not hall_trace or hall_trace[-1].t < now_rel):
                hall_t.append(round(now_rel, 4))
                hall_state_a.append(int(last_a))
                hall_state_b.append(int(last_b))

        mag_meta = self.hw.magnetometer_meta()

        return {
            "state": {
                "mode": state["mode"],
                "motion_intent": state["motion_intent"],
                "applied_motion_intent": state["applied_motion_intent"],
                "current_duty_pct": round(state["current_duty_pct"], 3),
                "enable_output": state["enable_output"],
                "raw_position_m": round(state["raw_position_m"], 5),
                "zero_offset_m": round(state["zero_offset_m"], 5),
                "displayed_position_m": round(state["displayed_position_m"], 5),
                "speed_mps": round(state["speed_mps"], 5),
                "tick_count": state["tick_count"],
                "fault_latched": state["fault_latched"],
                "fault_message": state["fault_message"],
                "status_message": state["status_message"],
                "active_wave_target_m": None if state["active_wave_target_m"] is None else round(state["active_wave_target_m"], 5),
                "wave_start_reference_m": round(state["wave_start_reference_m"], 5),
                "wave_leg": state["wave_leg"],
                "wave_reference_m": None if state["wave_reference_m"] is None else round(state["wave_reference_m"], 5),
                "wave_pid_output": round(state["wave_pid_output"], 3),
                "wave_phase_time": round(state["wave_phase_time"], 3),
                "ui_heartbeat_age_s": round(max(0.0, time.monotonic() - state["last_ui_heartbeat"]), 3),
                "estimator_status": state["estimator_status"],
            },
            "config": snapshot["config"],
            "history": {
                "t": [round(p.t, 3) for p in history],
                "position_m": [round(p.position_m, 5) for p in history],
                "speed_mps": [round(p.speed_mps, 5) for p in history],
                "duty_pct": [round(p.duty_pct, 3) for p in history],
                "wave_ref_m": [None if p.wave_ref_m is None else round(p.wave_ref_m, 5) for p in history],
            },
            "detail": {
                "hall": {
                    "t": hall_t,
                    "state_a": hall_state_a,
                    "state_b": hall_state_b,
                },
                "mag": {
                    "t": [round(p.t, 4) for p in mag_history] if meta["detail_included"] else [],
                    "x_ut": [round(p.x_ut, 3) for p in mag_history] if meta["detail_included"] else [],
                    "y_ut": [round(p.y_ut, 3) for p in mag_history] if meta["detail_included"] else [],
                    "z_ut": [round(p.z_ut, 3) for p in mag_history] if meta["detail_included"] else [],
                },
            },
            "meta": {
                **meta,
                "ema_cross": round(meta["ema_cross"], 2),
                "mag_phase_velocity_rads": round(meta["mag_phase_velocity_rads"], 4),
                "phase_speed_mps": round(meta["phase_speed_mps"], 5),
                "estimated_edge_phase_step": round(meta["estimated_edge_phase_step"], 4),
                "mag_x_span_ut": round(meta["mag_x_span_ut"], 3),
                "mag_y_span_ut": round(meta["mag_y_span_ut"], 3),
                "magnetometer_available": bool(mag_meta.get("available", False)),
                "magnetometer_status": str(mag_meta.get("status", "Unknown")),
            },
        }


# ============================================================
# Experiment Logger — server-side CSV for wave simulator data
# ============================================================
EXPERIMENT_CSV_COLUMNS = [
    "recv_iso",
    "recv_unix_ms",
    "sim_t_s",
    "run_id",
    "mode",
    "displayed_position_m",
    "speed_mps",
    "wave_reference_m",
    "wave_pid_output",
    "current_duty_pct",
    "enable_output",
    "wave_phase_time",
    "wave_leg",
    "tick_count",
    "hall_a_activations",
    "hall_b_activations",
    "hall_a_state",
    "hall_b_state",
    "rejected_same_sensor",
    "phase_speed_mps",
    "wave_amplitude_m",
    "wave_period_s",
    "wave_kp",
    "wave_ki",
    "wave_kd",
    "wave_gravity_ff",
    "wave_velocity_ff",
    "wave_max_effort_pct",
    "experiment_cycle",
    "sweep_step",
    "sweep_total_steps",
    "sweep_period_s",
]


GENERATOR_EXPERIMENT_CSV_COLUMNS = [
    "recv_iso",
    "pc_recv_unix_ms",
    "device_t_ms",
    "experiment_active",
    "run_id",
    "amplitude_cmd_m",
    "period_cmd_s",
    "repeat_idx",
    "mode",
    "rload_ohm",
    "rshunt_ohm",
    "vgen_inst",
    "vgen_rms",
    "vgen_pk",
    "vrect",
    "vshunt",
    "ishunt",
    "iest",
    "p_rect",
    "p_bypass",
    "hall_freq_hz",
    "hall_speed_mps",
    "hall_speed_kmh",
    "hall_speed_inst_mps",
    "hall_speed_inst_kmh",
    "hall_edges_total",
    "hall_last_period_us",
    "translation_cm",             
    "translation_avg_speed_mps",
    "bat_v",
    "bat_pct",
    "fetch_ok",
    "fetch_error",
]


class ExperimentLogger:
    """Server-side CSV logger that captures wave simulator state and generator data."""

    def __init__(self, controller: MotorController) -> None:
        self.controller = controller
        self.lock = threading.RLock()
        self._active = False
        self._run_id: str = ""
        self._file = None
        self._writer = None
        self._filepath: Optional[str] = None
        self._generator_file = None
        self._generator_writer = None
        self._generator_filepath: Optional[str] = None
        self._row_count: int = 0
        self._generator_row_count: int = 0
        self._start_time: Optional[float] = None
        self._thread: Optional[threading.Thread] = None
        self._stop_event = threading.Event()
        self._generator_sync_ok: Optional[bool] = None
        self._generator_sync_error: str = ""
        self._generator_stop_ok: Optional[bool] = None
        self._last_generator_fetch_error: str = ""
        self._last_generator_fetch_error_t: float = 0.0

        # Cycle-synchronised experiment state
        self._experiment_cycles: int = 6
        self._experiment_trigger: str = "peak"  # "peak" or "trough"
        self._trigger_fired: bool = False
        self._trigger_time: Optional[float] = None
        self._experiment_period_s: Optional[float] = None
        self._prev_cos_val: Optional[float] = None
        self._auto_stopped: bool = False

        # Sweep context (set externally by FrequencySweepRunner)
        self._sweep_step: Optional[int] = None
        self._sweep_total_steps: Optional[int] = None
        self._sweep_period_s: Optional[float] = None

    @property
    def active(self) -> bool:
        with self.lock:
            return self._active

    def _status_unlocked(self) -> Dict:
        elapsed = 0.0
        if self._active and self._start_time is not None:
            elapsed = time.monotonic() - self._start_time
        filename = os.path.basename(self._filepath) if self._filepath else None
        generator_filename = os.path.basename(self._generator_filepath) if self._generator_filepath else None

        # Compute recording elapsed (from trigger, not from start)
        recording_elapsed = 0.0
        if self._trigger_fired and self._trigger_time is not None:
            recording_elapsed = time.monotonic() - self._trigger_time
        target_duration = 0.0
        if self._experiment_period_s is not None and self._experiment_period_s > 0:
            target_duration = self._experiment_cycles * self._experiment_period_s
        elif self._active:
            with self.controller.lock:
                p = self.controller.active_wave_period()
            if p > 0:
                target_duration = self._experiment_cycles * p

        # Current cycle number
        current_cycle = 0.0
        if self._trigger_fired and self._experiment_period_s and self._experiment_period_s > 0:
            current_cycle = recording_elapsed / self._experiment_period_s

        # Determine phase state
        if self._active:
            if self._trigger_fired:
                phase_state = "recording"
            else:
                phase_state = "waiting_for_trigger"
        elif self._auto_stopped:
            phase_state = "auto_stopped"
        else:
            phase_state = "idle"

        return {
            "active": self._active,
            "run_id": self._run_id,
            "row_count": self._row_count,
            "generator_row_count": self._generator_row_count,
            "elapsed_s": round(elapsed, 1),
            "recording_elapsed_s": round(recording_elapsed, 1),
            "target_duration_s": round(target_duration, 1),
            "current_cycle": round(current_cycle, 2),
            "experiment_cycles": self._experiment_cycles,
            "experiment_trigger": self._experiment_trigger,
            "phase_state": phase_state,
            "filepath": filename,
            "download_url": f"/api/experiment/download/{filename}" if filename else None,
            "generator_filepath": generator_filename,
            "generator_download_url": f"/api/experiment/download/{generator_filename}" if generator_filename else None,
            "generator_url": get_generator_base_url(),
            "generator_sync_ok": self._generator_sync_ok,
            "generator_sync_error": self._generator_sync_error,
            "generator_stop_ok": self._generator_stop_ok,
            "generator_fetch_error": self._last_generator_fetch_error,
            "sweep_step": self._sweep_step,
            "sweep_total_steps": self._sweep_total_steps,
        }

    def status(self) -> Dict:
        with self.lock:
            return self._status_unlocked()

    def update_sweep_context(self, sweep_step: Optional[int] = None,
                              sweep_total_steps: Optional[int] = None,
                              sweep_period_s: Optional[float] = None,
                              reset_cycle_reference: bool = False) -> None:
        """Update sweep-context fields while logging is active.

        Used by FrequencySweepRunner when the sweep transitions to a new
        period step during a single continuous experiment log.  Each row
        written after this call will carry the updated sweep_step /
        sweep_period_s / sweep_total_steps values, and wave_period_s in
        the CSV naturally reflects the live controller config.

        If ``reset_cycle_reference`` is True, the ``experiment_cycle``
        column is also re-referenced to "cycles since this call", so
        each row's ``experiment_cycle`` means "cycles into the current
        sweep step" rather than "cycles since the very first trigger".
        """
        with self.lock:
            if sweep_step is not None:
                self._sweep_step = sweep_step
            if sweep_total_steps is not None:
                self._sweep_total_steps = sweep_total_steps
            if sweep_period_s is not None:
                self._sweep_period_s = sweep_period_s
            if reset_cycle_reference and sweep_period_s is not None:
                self._experiment_period_s = sweep_period_s
                self._trigger_time = time.monotonic()

    def start(self, run_id: str = "", cycles: int = 6, trigger: str = "peak",
              sweep_step: Optional[int] = None, sweep_total_steps: Optional[int] = None,
              sweep_period_s: Optional[float] = None) -> Dict:
        with self.lock:
            if self._active:
                return {"ok": False, "error": "Experiment already active", **self._status_unlocked()}

            sanitized_run_id = sanitize_run_id(run_id) or f"run_{int(time.time())}"
            self._run_id = sanitized_run_id
            self._row_count = 0
            self._generator_row_count = 0
            self._start_time = time.monotonic()
            self._generator_sync_ok = None
            self._generator_sync_error = ""
            self._generator_stop_ok = None
            self._last_generator_fetch_error = ""
            self._last_generator_fetch_error_t = 0.0

            # Cycle-sync parameters
            self._experiment_cycles = max(1, int(cycles))
            self._experiment_trigger = trigger if trigger in ("peak", "trough") else "peak"
            self._trigger_fired = False
            self._trigger_time = None
            self._experiment_period_s = None
            self._prev_cos_val = None
            self._auto_stopped = False

            # Sweep context
            self._sweep_step = sweep_step
            self._sweep_total_steps = sweep_total_steps
            self._sweep_period_s = sweep_period_s

            os.makedirs(EXPERIMENT_LOG_DIR, exist_ok=True)

            stamp = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H-%M-%S")
            sim_fname = f"wave_sim_{self._run_id}_{stamp}.csv"
            gen_fname = f"wave_genmon_{self._run_id}_{stamp}.csv"
            self._filepath = os.path.join(EXPERIMENT_LOG_DIR, sim_fname)
            self._generator_filepath = os.path.join(EXPERIMENT_LOG_DIR, gen_fname)

            try:
                self._file = open(self._filepath, "w", newline="", encoding="utf-8")
                self._writer = csv.DictWriter(self._file, fieldnames=EXPERIMENT_CSV_COLUMNS)
                self._writer.writeheader()
                self._file.flush()

                self._generator_file = open(self._generator_filepath, "w", newline="", encoding="utf-8")
                self._generator_writer = csv.DictWriter(self._generator_file, fieldnames=GENERATOR_EXPERIMENT_CSV_COLUMNS)
                self._generator_writer.writeheader()
                self._generator_file.flush()
            except Exception as exc:
                self._close_files()
                return {"ok": False, "error": f"Failed to open log file: {exc}"}

            self._active = True
            self._stop_event.clear()
            self._thread = threading.Thread(target=self._log_loop, daemon=True)
            self._thread.start()

        # Generator notification is deferred to trigger time for cycle-sync
        # (see _log_loop trigger handling)

        with self.lock:
            return {"ok": True, **self._status_unlocked()}

    def stop(self) -> Dict:
        with self.lock:
            if not self._active:
                return {"ok": True, **self._status_unlocked()}

            self._active = False
            self._stop_event.set()

        gen_stop_ok = self._notify_generator_stop()

        if self._thread is not None:
            self._thread.join(timeout=2.0)
            self._thread = None

        with self.lock:
            self._close_files()
            self._generator_stop_ok = gen_stop_ok
            return {"ok": True, **self._status_unlocked()}

    def list_logs(self) -> List[Dict]:
        """List available experiment CSV files."""
        if not os.path.isdir(EXPERIMENT_LOG_DIR):
            return []
        files = []
        for name in sorted(os.listdir(EXPERIMENT_LOG_DIR), reverse=True):
            if name.endswith(".csv"):
                path = os.path.join(EXPERIMENT_LOG_DIR, name)
                try:
                    size = os.path.getsize(path)
                except OSError:
                    size = 0
                files.append({"name": name, "size_bytes": size})
        return files

    def _close_files(self) -> None:
        for attr_name in ("_file", "_generator_file"):
            f = getattr(self, attr_name)
            try:
                if f is not None:
                    f.flush()
                    os.fsync(f.fileno())
                    f.close()
            except Exception:
                pass
            setattr(self, attr_name, None)
        self._writer = None
        self._generator_writer = None

    def _log_loop(self) -> None:
        sim_dt = max(0.005, float(EXPERIMENT_LOG_SAMPLE_DT))
        gen_dt = max(0.005, float(GENERATOR_EXPERIMENT_LOG_SAMPLE_DT))
        next_sim_sample = time.monotonic()
        next_gen_sample = next_sim_sample

        # Phase 1: wait for trigger (peak/trough crossing)
        while not self._stop_event.is_set():
            if self._check_trigger():
                now = time.monotonic()
                with self.lock:
                    self._trigger_fired = True
                    self._trigger_time = now
                with self.controller.lock:
                    self._experiment_period_s = self.controller.active_wave_period()
                # Notify generator NOW so both logs start at same wave phase
                self._notify_generator_start()
                next_sim_sample = now
                next_gen_sample = now
                logging.info("Experiment trigger fired (%s) — recording %d cycles at T=%.2fs",
                             self._experiment_trigger, self._experiment_cycles,
                             self._experiment_period_s or 0)
                break
            self._stop_event.wait(timeout=0.005)  # poll at ~200 Hz during trigger wait

        # Phase 2: record for exactly N cycles then auto-stop
        while not self._stop_event.is_set():
            now = time.monotonic()

            # Check auto-stop condition
            if self._trigger_time is not None and self._experiment_period_s is not None:
                elapsed_since_trigger = now - self._trigger_time
                target_duration = self._experiment_cycles * self._experiment_period_s
                if elapsed_since_trigger >= target_duration:
                    logging.info("Experiment auto-stop after %.1fs (%d cycles)",
                                 elapsed_since_trigger, self._experiment_cycles)
                    with self.lock:
                        self._auto_stopped = True
                    # Perform stop in a separate thread to avoid blocking
                    threading.Thread(target=self._auto_stop_cleanup, daemon=True).start()
                    return

            did_work = False

            if now >= next_sim_sample:
                try:
                    self._write_sim_row()
                except Exception as exc:
                    logging.warning("Experiment log write error: %s", exc)
                next_sim_sample += sim_dt
                if next_sim_sample < now - sim_dt:
                    next_sim_sample = now + sim_dt
                did_work = True

            if now >= next_gen_sample:
                try:
                    self._write_generator_row()
                except Exception as exc:
                    logging.warning("Generator experiment log write error: %s", exc)
                next_gen_sample += gen_dt
                if next_gen_sample < now - gen_dt:
                    next_gen_sample = now + gen_dt
                did_work = True

            if did_work:
                continue

            next_event = min(next_sim_sample, next_gen_sample)
            wait_s = max(0.001, next_event - time.monotonic())
            self._stop_event.wait(timeout=wait_s)

    def _check_trigger(self) -> bool:
        """Detect peak or trough crossing in the wave reference.

        Uses the zero-crossing of cos(omega*t) which corresponds to:
        - Peak: cos crosses from positive to negative (sin at maximum)
        - Trough: cos crosses from negative to positive (sin at minimum)
        """
        with self.controller.lock:
            if self.controller.state.mode != ControlMode.WAVE:
                return False
            phase_time = self.controller.state.wave_phase_time
            period = self.controller.active_wave_period()

        if period <= 0 or phase_time < period * 0.3:
            # Need at least ~1/3 period of wave running before first trigger
            return False

        omega = 2.0 * math.pi / period
        cos_val = math.cos(omega * phase_time)

        if self._prev_cos_val is not None:
            if self._experiment_trigger == "peak":
                # Peak of sin: cos crosses zero from positive to negative
                if self._prev_cos_val >= 0 and cos_val < 0:
                    self._prev_cos_val = cos_val
                    return True
            else:  # trough
                # Trough of sin: cos crosses zero from negative to positive
                if self._prev_cos_val <= 0 and cos_val > 0:
                    self._prev_cos_val = cos_val
                    return True

        self._prev_cos_val = cos_val
        return False

    def _auto_stop_cleanup(self) -> None:
        """Called from the log loop thread when auto-stop triggers."""
        gen_stop_ok = self._notify_generator_stop()
        with self.lock:
            self._active = False
            self._stop_event.set()
            self._close_files()
            self._generator_stop_ok = gen_stop_ok

    def _write_sim_row(self) -> None:
        now_wall = datetime.now(timezone.utc)
        with self.controller.lock:
            st = self.controller.state
            cfg = self.controller.cfg
            sim_t = time.monotonic() - self.controller._start_time
            row = {
                "recv_iso": now_wall.isoformat(),
                "recv_unix_ms": int(now_wall.timestamp() * 1000),
                "sim_t_s": round(sim_t, 4),
                "run_id": self._run_id,
                "mode": st.mode.value,
                "displayed_position_m": round(st.displayed_position_m, 5),
                "speed_mps": round(st.speed_mps, 5),
                "wave_reference_m": "" if st.wave_reference_m is None else round(st.wave_reference_m, 5),
                "wave_pid_output": round(st.wave_pid_output, 3),
                "current_duty_pct": round(st.current_duty_pct, 3),
                "enable_output": int(st.enable_output),
                "wave_phase_time": round(st.wave_phase_time, 4),
                "wave_leg": st.wave_leg,
                "tick_count": st.tick_count,
                "hall_a_activations": self.controller._ticks_a,
                "hall_b_activations": self.controller._ticks_b,
                "hall_a_state": (
                    -1 if self.controller._last_hall_a_state is None
                    else int(self.controller._last_hall_a_state)
                ),
                "hall_b_state": (
                    -1 if self.controller._last_hall_b_state is None
                    else int(self.controller._last_hall_b_state)
                ),
                "rejected_same_sensor": self.controller._rejected_same_sensor_activations,
                "phase_speed_mps": round(self.controller._phase_speed_mps, 5),
                "wave_amplitude_m": cfg.wave_amplitude_m,
                "wave_period_s": self.controller.active_wave_period(),
                "wave_kp": cfg.wave_kp,
                "wave_ki": cfg.wave_ki,
                "wave_kd": cfg.wave_kd,
                "wave_gravity_ff": cfg.wave_gravity_ff,
                "wave_velocity_ff": cfg.wave_velocity_ff,
                "wave_max_effort_pct": cfg.wave_max_effort_pct,
                "experiment_cycle": "",
                "sweep_step": "",
                "sweep_total_steps": "",
                "sweep_period_s": "",
            }

        # Compute current cycle number from trigger
        with self.lock:
            if self._trigger_fired and self._trigger_time is not None and self._experiment_period_s:
                cycle_num = (time.monotonic() - self._trigger_time) / self._experiment_period_s
                row["experiment_cycle"] = round(cycle_num, 3)
            if self._sweep_step is not None:
                row["sweep_step"] = self._sweep_step
            if self._sweep_total_steps is not None:
                row["sweep_total_steps"] = self._sweep_total_steps
            if self._sweep_period_s is not None:
                row["sweep_period_s"] = round(self._sweep_period_s, 4)

        with self.lock:
            if self._writer is not None:
                self._writer.writerow(row)
                self._row_count += 1
                if self._row_count % 20 == 0:
                    try:
                        self._file.flush()
                    except Exception:
                        pass

    def _fetch_generator_snapshot(self) -> Dict:
        url = f"{get_generator_base_url()}/data"
        req = Request(url, method="GET")
        resp = urlopen(req, timeout=2.0)
        try:
            return json.loads(resp.read())
        finally:
            try:
                resp.close()
            except Exception:
                pass

    def _write_generator_row(self) -> None:
        now_wall = datetime.now(timezone.utc)
        row = {
            "recv_iso": now_wall.isoformat(),
            "pc_recv_unix_ms": int(now_wall.timestamp() * 1000),
            "device_t_ms": None,
            "experiment_active": None,
            "run_id": self._run_id,
            "amplitude_cmd_m": None,
            "period_cmd_s": None,
            "repeat_idx": None,
            "mode": None,
            "rload_ohm": None,
            "rshunt_ohm": None,
            "vgen_inst": None,
            "vgen_rms": None,
            "vgen_pk": None,
            "vrect": None,
            "vshunt": None,
            "ishunt": None,
            "iest": None,
            "p_rect": None,
            "p_bypass": None,
            "hall_freq_hz": None,
            "hall_speed_mps": None,
            "hall_speed_kmh": None,
            "hall_speed_inst_mps": None,
            "hall_speed_inst_kmh": None,
            "hall_edges_total": None,
            "hall_last_period_us": None,
            "translation_cm": None,            
            "translation_avg_speed_mps": None,  
            "bat_v": None,
            "bat_pct": None,
            "fetch_ok": 0,
            "fetch_error": "",
        }

        try:
            snap = self._fetch_generator_snapshot()
            row.update({
                "device_t_ms": snap.get("t_ms"),
                "experiment_active": int(bool(snap.get("experiment_active"))),
                "run_id": snap.get("run_id") or self._run_id,
                "amplitude_cmd_m": snap.get("amplitude_cmd_m"),
                "period_cmd_s": snap.get("period_cmd_s"),
                "repeat_idx": snap.get("repeat_idx"),
                "mode": snap.get("mode"),
                "rload_ohm": snap.get("rload"),
                "rshunt_ohm": snap.get("rshunt"),
                "vgen_inst": snap.get("vgen_inst"),
                "vgen_rms": snap.get("vgen_rms"),
                "vgen_pk": snap.get("vgen_pk"),
                "vrect": snap.get("vrect"),
                "vshunt": snap.get("vshunt"),
                "ishunt": snap.get("ishunt"),
                "iest": snap.get("iest"),
                "p_rect": snap.get("p_rect"),
                "p_bypass": snap.get("p_bypass"),
                "hall_freq_hz": snap.get("hall_freq_hz"),
                "hall_speed_mps": snap.get("hall_speed_mps"),
                "hall_speed_kmh": snap.get("hall_speed_kmh"),
                "hall_speed_inst_mps": snap.get("hall_speed_inst_mps"),
                "hall_speed_inst_kmh": snap.get("hall_speed_inst_kmh"),
                "hall_edges_total": snap.get("hall_edges_total"),
                "hall_last_period_us": snap.get("hall_last_period_us"),
                "translation_cm": snap.get("translation_cm"),                            
                "translation_avg_speed_mps": snap.get("translation_avg_speed_mps"),
                "bat_v": snap.get("bat_v") if snap.get("bat_v_valid") else None,
                "bat_pct": snap.get("bat_pct") if snap.get("bat_pct_valid") else None,
                "fetch_ok": 1,
                "fetch_error": "",
            })
            with self.lock:
                self._last_generator_fetch_error = ""
        except Exception as exc:
            row["fetch_error"] = str(exc)
            now = time.monotonic()
            with self.lock:
                self._last_generator_fetch_error = str(exc)
                self._last_generator_fetch_error_t = now

        with self.lock:
            if self._generator_writer is not None:
                self._generator_writer.writerow(row)
                self._generator_row_count += 1
                if self._generator_row_count % 20 == 0:
                    try:
                        self._generator_file.flush()
                    except Exception:
                        pass

    def _notify_generator_start(self) -> None:
        """Send /experiment/start to the generator ESP32."""
        try:
            with self.controller.lock:
                amp = self.controller.cfg.wave_amplitude_m
                period = self.controller.active_wave_period()

            params = urlencode({
                "run_id": self._run_id,
                "amp": f"{amp:.6f}",
                "period": f"{period:.6f}",
            })
            url = f"{get_generator_base_url()}/experiment/start?{params}"
            req = Request(url, method="GET")
            resp = urlopen(req, timeout=3)
            try:
                data = json.loads(resp.read())
            finally:
                try:
                    resp.close()
                except Exception:
                    pass
            with self.lock:
                self._generator_sync_ok = True
                self._generator_sync_error = ""
            logging.info("Generator experiment start OK: %s", data)
        except Exception as exc:
            with self.lock:
                self._generator_sync_ok = False
                self._generator_sync_error = str(exc)
            logging.warning("Failed to notify generator start: %s", exc)

    def _notify_generator_stop(self) -> bool:
        """Send /experiment/stop to the generator ESP32. Returns True on success."""
        try:
            url = f"{get_generator_base_url()}/experiment/stop"
            req = Request(url, method="GET")
            resp = urlopen(req, timeout=4)
            try:
                body = resp.read()
            finally:
                try:
                    resp.close()
                except Exception:
                    pass
            logging.info("Generator experiment stop OK: %s", body.decode(errors='replace'))
            with self.lock:
                self._generator_sync_error = ""
            return True
        except Exception as exc:
            logging.warning("Failed to notify generator stop: %s", exc)
            with self.lock:
                self._generator_sync_ok = False
                self._generator_sync_error = f"Stop failed: {exc}"
            return False


# ============================================================
# Frequency Sweep Runner
# ============================================================
class FrequencySweepRunner:
    """Orchestrates a stepped frequency sweep as ONE continuous experiment log.

    Preconditions:
      * Wave mode must already be active when the sweep starts.  The motor is
        therefore already running at the user's chosen period and amplitude,
        presumably at equilibrium.  That period becomes the sweep's starting
        period, and that amplitude is preserved unchanged for the whole sweep.

    Behaviour:
      1. Starts a single cycle-synchronised experiment log (waits for the next
         peak/trough after the start button is pressed — identical to manual
         experiment logging).
      2. Once the log trigger fires, counts ``cycles_per_step`` full wave
         cycles at the current period.
      3. At the peak that follows those cycles, snaps the period to the next
         step via ``update_wave_params_for_sweep(phase_anchor='peak')`` — which
         resets ``wave_phase_time`` to T/4 so position (= center + A) and
         velocity (= 0) are continuous across the period change.  No jerk.
      4. Repeats for each step in the list, decrementing/incrementing toward
         ``target_period`` in ``step_size`` increments (clamped so the last
         step is exactly ``target_period``).
      5. After ``cycles_per_step`` cycles at the target period, stops logging
         at the next peak and (optionally) stops wave mode automatically.

    The amplitude configured on the controller at sweep start is used for
    every step and is never modified by the runner.  The CSV's
    ``wave_period_s`` column naturally updates as the controller's live
    config changes; ``sweep_step`` and ``sweep_period_s`` are pushed via
    ``ExperimentLogger.update_sweep_context`` at each transition so every
    row is tagged with the step it belongs to.
    """

    # When the sweep ends, automatically stop wave mode (motor halts).
    # Uses a synthetic client_id so we don't hijack whichever real client
    # was controlling; _require_client_locked just records this id.
    _SWEEP_CLIENT_ID = "sweep_runner"

    def __init__(self, controller: MotorController, experiment_logger: ExperimentLogger) -> None:
        self.controller = controller
        self.experiment_logger = experiment_logger
        self.lock = threading.RLock()
        self._active: bool = False
        self._thread: Optional[threading.Thread] = None
        self._stop_event = threading.Event()

        # Configuration (captured at start)
        self._target_period: float = 0.0
        self._cycles_per_step: int = 4
        self._step_size: float = 0.5
        self._trigger: str = "peak"
        self._start_period: float = 0.0
        self._amplitude: float = 0.0

        # Progress
        self._steps: List[float] = []
        self._current_step: int = 0
        self._completed_steps: int = 0
        self._cycles_in_step: int = 0
        self._step_status: str = "idle"  # idle | waiting_for_trigger | recording | done | aborted
        self._run_id: str = ""

    # ---------------- Step list construction ----------------

    @staticmethod
    def _build_steps(current_period: float, target_period: float,
                     step_size: float) -> List[float]:
        """Produce the list of period steps from current to target.

        The last element is always exactly ``target_period``; intermediate
        steps are spaced by ``step_size`` toward the target.  If a normal
        step would overshoot, we clamp the final step to the target instead
        of overshooting.
        """
        # Equal → single-step sweep at that period.
        if abs(current_period - target_period) < 1e-6:
            return [round(current_period, 6)]

        # Degenerate step_size → just jump current → target (two-step sweep).
        if step_size <= 1e-6:
            return [round(current_period, 6), round(target_period, 6)]

        direction = -1.0 if target_period < current_period else 1.0
        signed_step = direction * step_size

        steps: List[float] = [round(current_period, 6)]
        p = current_period
        # Hard cap on step count as a safety net (very small step_size).
        for _ in range(1000):
            p_next = p + signed_step
            # Does p_next reach or overshoot the target?
            reached = (direction < 0 and p_next <= target_period + 1e-9) or \
                      (direction > 0 and p_next >= target_period - 1e-9)
            if reached:
                # Snap the final entry to the exact target period.
                if abs(steps[-1] - target_period) > 1e-9:
                    steps.append(round(target_period, 6))
                break
            steps.append(round(p_next, 6))
            p = p_next
        else:
            # Fell out of the for loop without breaking → force-append target.
            if abs(steps[-1] - target_period) > 1e-9:
                steps.append(round(target_period, 6))

        return steps

    # ---------------- Status / control ----------------

    def status(self) -> Dict:
        with self.lock:
            exp_status = self.experiment_logger.status()
            step_period = None
            if self._active and 0 <= self._current_step < len(self._steps):
                step_period = round(self._steps[self._current_step], 3)
            return {
                "active": self._active,
                "current_step": self._current_step,
                "total_steps": len(self._steps),
                "step_status": self._step_status,
                "completed_steps": self._completed_steps,
                "cycles_in_step": self._cycles_in_step,
                "cycles_per_step": self._cycles_per_step,
                "step_size": round(self._step_size, 4),
                "steps": [round(p, 3) for p in self._steps],
                "start_period": round(self._start_period, 3),
                "target_period": round(self._target_period, 3),
                "current_step_period": step_period,
                "amplitude": round(self._amplitude, 4),
                "trigger": self._trigger,
                "run_id": self._run_id,
                "experiment": exp_status,
            }

    def start(self, target_period: float, cycles_per_step: int,
              step_size: float, trigger: str = "peak") -> Dict:
        with self.lock:
            if self._active:
                return {"ok": False, "error": "Sweep already running", **self.status()}
            if self.experiment_logger.active:
                return {"ok": False,
                        "error": "An experiment is already recording. Stop it first.",
                        **self.status()}

            # Wave mode MUST be active — we inherit its period and amplitude.
            with self.controller.lock:
                if self.controller.state.mode != ControlMode.WAVE:
                    return {"ok": False,
                            "error": "Wave mode must be active (motor running) before starting a sweep."}
                current_period = float(self.controller.active_wave_period())
                current_amplitude = float(self.controller.cfg.wave_amplitude_m)

            # Validate & sanitise sweep params.
            target_period = max(0.5, min(60.0, float(target_period)))
            cycles_per_step = max(1, int(cycles_per_step))
            step_size = max(0.0, float(step_size))
            trigger = trigger if trigger in ("peak", "trough") else "peak"

            steps = self._build_steps(current_period, target_period, step_size)

            # Capture config + reset progress.
            self._start_period = current_period
            self._amplitude = current_amplitude
            self._target_period = target_period
            self._cycles_per_step = cycles_per_step
            self._step_size = step_size
            self._trigger = trigger
            self._steps = steps
            self._current_step = 0
            self._completed_steps = 0
            self._cycles_in_step = 0
            self._step_status = "waiting_for_trigger"
            self._active = True
            self._stop_event.clear()

            stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S")
            self._run_id = (f"sweep_{len(steps)}steps_"
                            f"T{current_period:.2f}to{target_period:.2f}s_"
                            f"cyc{cycles_per_step}_{stamp}")

            # Start ONE continuous cycle-synchronised experiment log.  Passing
            # a very large ``cycles`` prevents the logger's built-in auto-stop
            # from firing — the sweep runner decides when to stop.
            exp_result = self.experiment_logger.start(
                run_id=self._run_id,
                cycles=10**9,  # effectively infinite; we'll stop it explicitly
                trigger=self._trigger,
                sweep_step=1,
                sweep_total_steps=len(steps),
                sweep_period_s=steps[0],
            )
            if not exp_result.get("ok"):
                self._active = False
                self._step_status = "aborted"
                return {"ok": False,
                        "error": f"Experiment logger failed to start: {exp_result.get('error', 'unknown')}",
                        **self.status()}

            self._thread = threading.Thread(target=self._sweep_loop, daemon=True)
            self._thread.start()

            return {"ok": True, **self.status()}

    def stop(self) -> Dict:
        """User-initiated abort.  Stops the experiment immediately."""
        with self.lock:
            if not self._active:
                return {"ok": True, **self.status()}
            self._stop_event.set()

        if self.experiment_logger.active:
            self.experiment_logger.stop()

        if self._thread is not None:
            self._thread.join(timeout=5.0)
            self._thread = None

        with self.lock:
            self._active = False
            self._step_status = "aborted"
            return {"ok": True, **self.status()}

    # ---------------- Peak detection ----------------

    def _sample_cos(self) -> Optional[Tuple[float, float]]:
        """Return (cos_value, period_s) for the live wave, or None if wave
        mode has been exited."""
        with self.controller.lock:
            if self.controller.state.mode != ControlMode.WAVE:
                return None
            phase_time = self.controller.state.wave_phase_time
            period = self.controller.active_wave_period()
        if period <= 0:
            return None
        omega = 2.0 * math.pi / period
        return (math.cos(omega * phase_time), period)

    def _wait_for_n_extrema(self, n: int) -> bool:
        """Block until ``n`` trigger-phase extrema (peaks or troughs per
        ``self._trigger``) have been observed AFTER entry, then return True.

        The first extremum at entry time is NOT counted — we start right at
        (or just past) an extremum in every case the runner uses this, and
        counting that one would double-count cycles.  We require a full
        cos-sign swing (one zero-crossing the "other way", i.e. the opposite
        extremum) between successive counted extrema, which debounces the
        initial sample cleanly.

        Returns False if the wave is stopped or the user aborts.
        """
        count = 0
        prev_cos: Optional[float] = None
        # Don't count the entry extremum — wait for the opposite extremum first.
        ready_for_next = False

        # Poll at ~200 Hz.  For T >= 0.5s a peak lasts on the order of tens of
        # ms, so 5 ms polling resolves the zero-crossing well within a degree
        # of phase.
        poll_dt = 0.005

        while count < n and not self._stop_event.is_set():
            sample = self._sample_cos()
            if sample is None:
                return False  # wave mode exited underneath us
            cos_val, _period = sample

            if prev_cos is not None:
                if self._trigger == "peak":
                    # Peak = cos crosses from ≥0 to <0.
                    is_peak = (prev_cos >= 0.0 and cos_val < 0.0)
                    is_trough = (prev_cos <= 0.0 and cos_val > 0.0)
                else:
                    # Trough trigger: count troughs instead.
                    is_peak = (prev_cos <= 0.0 and cos_val > 0.0)
                    is_trough = (prev_cos >= 0.0 and cos_val < 0.0)

                if is_peak and ready_for_next:
                    count += 1
                    # Update per-step counter for UI feedback.
                    with self.lock:
                        self._cycles_in_step = count
                    ready_for_next = False
                elif is_trough:
                    # Opposite extremum seen → safe to count the next peak.
                    ready_for_next = True

            prev_cos = cos_val
            self._stop_event.wait(timeout=poll_dt)

        return count >= n

    def _wait_for_first_trigger(self) -> bool:
        """Wait until the experiment logger's internal trigger fires (i.e.
        the first peak/trough after the sweep starts).  Returns False if
        the user aborts or the experiment ends unexpectedly."""
        while not self._stop_event.is_set():
            st = self.experiment_logger.status()
            if st.get("phase_state") == "recording":
                return True
            if not self.experiment_logger.active:
                return False
            self._stop_event.wait(timeout=0.05)
        return False

    # ---------------- Main loop ----------------

    def _sweep_loop(self) -> None:
        """Runs in its own thread.  Owns all period transitions."""
        auto_stopped_wave = False
        try:
            # -- 1. Wait for the first peak so that logging is underway. --
            logging.info("Frequency sweep armed: waiting for first %s at T=%.3fs "
                         "(A=%.3fm, %d steps to T=%.3fs, %d cycles/step).",
                         self._trigger, self._start_period, self._amplitude,
                         len(self._steps), self._target_period, self._cycles_per_step)
            if not self._wait_for_first_trigger():
                return

            # Trigger fired → we are AT a peak of the start period, logging
            # is recording.  Step 0 is the start period; no period change
            # needed for the first step.
            with self.lock:
                self._step_status = "recording"
                self._current_step = 0
                self._cycles_in_step = 0

            for step_idx, period in enumerate(self._steps):
                if self._stop_event.is_set():
                    break

                with self.lock:
                    self._current_step = step_idx
                    self._cycles_in_step = 0

                logging.info("Sweep step %d/%d: T=%.3fs — counting %d cycles.",
                             step_idx + 1, len(self._steps), period,
                             self._cycles_per_step)

                # Count the cycles for this step.  On entry we are at a peak
                # (either the first logged peak for step 0, or the snapped
                # peak from the previous period change).
                ok = self._wait_for_n_extrema(self._cycles_per_step)
                if not ok:
                    # Either aborted or wave mode exited.
                    with self.lock:
                        if not self._stop_event.is_set():
                            self._step_status = "aborted"
                    return

                with self.lock:
                    self._completed_steps = step_idx + 1

                # We're now exactly at the post-step peak.
                is_last_step = (step_idx == len(self._steps) - 1)
                if is_last_step:
                    logging.info("Sweep reached target period — stopping log at peak.")
                    break  # stop() below

                # Transition to the next period AT THIS PEAK.  phase_anchor
                # resets wave_phase_time to T_new/4 (peak) so position and
                # velocity stay continuous across the period change.
                next_period = self._steps[step_idx + 1]
                self.controller.update_wave_params_for_sweep(
                    period_s=next_period,
                    phase_anchor=self._trigger,  # "peak" or "trough"
                )
                # Tag subsequent CSV rows with the new step & period.
                # reset_cycle_reference=True makes the logger's
                # experiment_cycle column mean "cycles into current step"
                # rather than "cycles since the very first trigger", which
                # would otherwise be computed with the old period.
                self.experiment_logger.update_sweep_context(
                    sweep_step=step_idx + 2,
                    sweep_total_steps=len(self._steps),
                    sweep_period_s=next_period,
                    reset_cycle_reference=True,
                )

            # -- Sweep complete: stop the experiment (at the current peak). --
            if not self._stop_event.is_set():
                if self.experiment_logger.active:
                    self.experiment_logger.stop()
                # Stop wave mode so the motor comes to a halt at peak.
                try:
                    self.controller.stop_wave(self._SWEEP_CLIENT_ID)
                    auto_stopped_wave = True
                except Exception as exc:
                    logging.warning("Failed to auto-stop wave mode: %s", exc)

        except Exception as exc:
            logging.exception("Sweep loop error: %s", exc)
            # Clean up experiment if still running on error.
            if self.experiment_logger.active:
                try:
                    self.experiment_logger.stop()
                except Exception:
                    pass
        finally:
            with self.lock:
                self._active = False
                if self._step_status not in ("aborted",):
                    self._step_status = "done"
            logging.info("Frequency sweep finished: %d/%d steps completed. "
                         "Wave auto-stopped: %s",
                         self._completed_steps, len(self._steps),
                         auto_stopped_wave)


# ============================================================
# Flask App
# ============================================================
app = Flask(__name__)

# Suppress per-request log spam
logging.getLogger('werkzeug').setLevel(logging.WARNING)


def build_hardware() -> HardwareInterface:
    if SIMULATION:
        return SimHardware()
    try:
        return RpiHardware()
    except Exception as exc:
        print(f"[WARN] Falling back to simulation mode because hardware init failed: {exc}")
        return SimHardware()


controller = MotorController(build_hardware())
experiment_logger = ExperimentLogger(controller)
sweep_runner = FrequencySweepRunner(controller, experiment_logger)

GZIP_MIN_SIZE = 256  # only bother compressing responses larger than this


@app.after_request
def gzip_response(response):
    """Compress JSON responses with gzip when the client supports it."""
    if (
        response.status_code < 200
        or response.status_code >= 300
        or response.content_length is not None and response.content_length < GZIP_MIN_SIZE
        or 'gzip' not in request.headers.get('Accept-Encoding', '')
        or 'Content-Encoding' in response.headers
    ):
        return response
    if response.content_type and 'application/json' in response.content_type:
        data = response.get_data()
        if len(data) >= GZIP_MIN_SIZE:
            buf = io.BytesIO()
            with gzip.GzipFile(fileobj=buf, mode='wb', compresslevel=1) as f:
                f.write(data)
            response.set_data(buf.getvalue())
            response.headers['Content-Encoding'] = 'gzip'
            response.headers['Content-Length'] = len(response.get_data())
    return response


@app.get("/")
def index():
    return render_template("index.html")


@app.get("/api/status")
def api_status():
    include_detail = request.args.get("detail", "0").lower() in {"1", "true", "yes", "on"}
    return jsonify(controller.status(include_detail=include_detail))


@app.post("/api/heartbeat")
def api_heartbeat():
    data = request.get_json(silent=True) or {}
    client_id = str(data.get("client_id", "default"))
    return jsonify(controller.heartbeat(client_id))


@app.post("/api/config")
def api_config():
    data = request.get_json(silent=True) or {}
    return jsonify(controller.set_config(data))


@app.post("/api/zero_here")
def api_zero_here():
    return jsonify(controller.set_zero_here())


@app.post("/api/clear_fault")
def api_clear_fault():
    return jsonify(controller.clear_fault())


@app.post("/api/kill")
def api_kill():
    return jsonify(controller.kill())


@app.post("/api/manual_start")
def api_manual_start():
    data = request.get_json(silent=True) or {}
    client_id = str(data.get("client_id", "default"))
    direction = str(data.get("direction", "UP"))
    return jsonify(controller.manual_start(client_id, direction))


@app.post("/api/manual_hold")
def api_manual_hold():
    data = request.get_json(silent=True) or {}
    client_id = str(data.get("client_id", "default"))
    return jsonify(controller.manual_hold(client_id))


@app.post("/api/manual_stop")
def api_manual_stop():
    data = request.get_json(silent=True) or {}
    client_id = str(data.get("client_id", "default"))
    return jsonify(controller.manual_stop(client_id))


@app.post("/api/start_wave")
def api_start_wave():
    data = request.get_json(silent=True) or {}
    client_id = str(data.get("client_id", "default"))
    return jsonify(controller.start_wave(client_id))


@app.post("/api/stop_wave")
def api_stop_wave():
    data = request.get_json(silent=True) or {}
    client_id = str(data.get("client_id", "default"))
    return jsonify(controller.stop_wave(client_id))


@app.get("/api/experiment/status")
def api_experiment_status():
    return jsonify(experiment_logger.status())


@app.post("/api/experiment/start")
def api_experiment_start():
    data = request.get_json(silent=True) or {}
    run_id = str(data.get("run_id", "")).strip()
    cycles = int(data.get("cycles", 6))
    trigger = str(data.get("trigger", "peak")).strip()
    return jsonify(experiment_logger.start(run_id, cycles=cycles, trigger=trigger))


@app.post("/api/experiment/stop")
def api_experiment_stop():
    return jsonify(experiment_logger.stop())


@app.get("/api/experiment/logs")
def api_experiment_logs():
    return jsonify(experiment_logger.list_logs())


@app.get("/api/experiment/download/<filename>")
def api_experiment_download(filename):
    # Sanitize filename — only allow safe characters
    safe = "".join(c for c in filename if c.isalnum() or c in "._-")
    if not safe.endswith(".csv"):
        return jsonify({"ok": False, "error": "Invalid filename"}), 400
    filepath = os.path.join(EXPERIMENT_LOG_DIR, safe)
    if not os.path.isfile(filepath):
        return jsonify({"ok": False, "error": "File not found"}), 404
    return send_file(filepath, as_attachment=True, download_name=safe)


@app.get("/api/sweep/status")
def api_sweep_status():
    return jsonify(sweep_runner.status())


@app.post("/api/sweep/start")
def api_sweep_start():
    data = request.get_json(silent=True) or {}
    return jsonify(sweep_runner.start(
        target_period=float(data.get("target_period", 2.0)),
        cycles_per_step=int(data.get("cycles_per_step", 4)),
        step_size=float(data.get("step_size", 0.5)),
        trigger=str(data.get("trigger", "peak")),
    ))


@app.post("/api/sweep/stop")
def api_sweep_stop():
    return jsonify(sweep_runner.stop())


@app.get("/api/generator/ping")
def api_generator_ping():
    """Quick connectivity check to the generator ESP32."""
    try:
        url = f"{get_generator_base_url()}/experiment/status"
        req = Request(url, method="GET")
        resp = urlopen(req, timeout=3)
        data = json.loads(resp.read())
        return jsonify({"ok": True, "generator_url": get_generator_base_url(), "generator_response": data})
    except Exception as exc:
        return jsonify({"ok": False, "generator_url": get_generator_base_url(), "error": str(exc)})


@app.post("/api/generator/config")
def api_generator_config():
    data = request.get_json(silent=True) or {}
    try:
        generator_url = set_generator_base_url(str(data.get("generator_url", "")), persist=True)
        return jsonify({"ok": True, "generator_url": generator_url})
    except Exception as exc:
        return jsonify({"ok": False, "error": str(exc), "generator_url": get_generator_base_url()}), 400


# ============================================================
# Shutdown handling
# ============================================================
def _shutdown_handler(*_args):
    # Don't call experiment_logger.stop() here — it does a network
    # call to the generator which can hang and block Ctrl+C.
    # Just close the log file directly and kill the hardware.
    try:
        experiment_logger._stop_event.set()
        experiment_logger._active = False
        experiment_logger._close_files()
    except Exception:
        pass
    controller.shutdown()
    print("\n[INFO] Shutting down.")
    os._exit(0)


atexit.register(_shutdown_handler)
for sig in (signal.SIGINT, signal.SIGTERM):
    try:
        signal.signal(sig, _shutdown_handler)
    except Exception:
        pass


if __name__ == "__main__":
    import socket
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.connect(("8.8.8.8", 80))
        local_ip = s.getsockname()[0]
        s.close()
    except Exception:
        local_ip = "unknown"
    sim_tag = " [SIMULATION]" if SIMULATION else ""
    print(f"\n  Wave Simulator Dashboard{sim_tag}")
    print(f"  http://{local_ip}:{PORT}")
    print(f"  Press Ctrl+C to stop.\n", flush=True)
    app.run(host=HOST, port=PORT, debug=False, use_reloader=False)
