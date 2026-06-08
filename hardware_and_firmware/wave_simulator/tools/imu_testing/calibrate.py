#!/usr/bin/env python3
"""
Wave Simulator – Wheel Calibration Script
==========================================

Spins the wheel slowly in both directions while recording magnetometer (FXOS8700 X-axis)
and Hall sensor data. Builds a per-segment calibration map that maps magnetometer readings
to fractional position within each of the 24 Hall segments.

Hardware:
    - Raspberry Pi Zero 2 W
    - FXOS8700CQ IMU on I2C (address 0x1F)
    - Latching Hall sensor on GPIO 21 (10kΩ pull-up)
    - Motor driver: PWM on GPIO 18 (hardware PWM ch0), Enable on GPIO 23
    - 24 alternating magnets on wheel rim

Usage:
    sudo python3 calibrate_wheel.py

    (sudo required for hardware PWM access via pigpio)

Output:
    calibration_map.json — per-segment magnetometer curves + metadata
"""

import argparse
import json
import math
import signal
import sys
import time
from dataclasses import dataclass, field
from pathlib import Path
from typing import Optional

# ---------------------------------------------------------------------------
# We import hardware libs at the top so missing-library errors appear early.
# On a non-Pi machine you'll get an ImportError immediately.
# ---------------------------------------------------------------------------
try:
    import pigpio
    import smbus2
except ImportError as exc:
    print(f"Missing library: {exc}")
    print("Install with:  sudo apt install python3-pigpio python3-smbus2")
    print("   or:         pip3 install pigpio smbus2")
    sys.exit(1)


# ===========================================================================
# HARDWARE CONSTANTS
# ===========================================================================

# Motor driver
PWM_GPIO        = 18          # Hardware PWM channel 0
ENABLE_GPIO     = 23          # Motor driver enable pin
PWM_FREQUENCY   = 31000       # 31 kHz (matches ZeroLAG driver)
PWM_NEUTRAL     = 500_000     # pigpio uses 0–1_000_000 range; 500k = 50%

# Hall sensor
HALL_GPIO       = 21
MAGNETS         = 24          # Number of magnets / Hall segments per revolution
DEGREES_PER_SEG = 360.0 / MAGNETS  # 15°

# FXOS8700 IMU (I2C)
I2C_BUS         = 1
IMU_ADDR        = 0x1F

# FXOS8700 register addresses
FXOS_STATUS     = 0x00
FXOS_M_DR_STATUS = 0x32
FXOS_M_OUT_X_MSB = 0x33
FXOS_M_OUT_X_LSB = 0x34
FXOS_M_CTRL_REG1 = 0x5B
FXOS_M_CTRL_REG2 = 0x5C
FXOS_CTRL_REG1  = 0x2A
FXOS_CTRL_REG2  = 0x2B
FXOS_WHO_AM_I   = 0x0D
FXOS_XYZ_DATA_CFG = 0x0E

FXOS_WHO_AM_I_VAL = 0xC7   # Expected WHO_AM_I response

# Wheel geometry
DRUM_RADIUS_M   = 0.20
DRUM_CIRCUMFERENCE_M = 2.0 * math.pi * DRUM_RADIUS_M
TRAVEL_PER_TRANSITION_M = DRUM_CIRCUMFERENCE_M / MAGNETS  # ~0.0523 m

# ===========================================================================
# CALIBRATION SETTINGS
# ===========================================================================

# Motor command for calibration spin (% away from neutral).
# Keep this low — we want slow, steady rotation.
CALIBRATION_MOTOR_CMD_PERCENT = 12.0

# Number of full revolutions to record per direction
CALIBRATION_REVOLUTIONS = 3

# PWM ramp parameters
RAMP_STEP         = 2000      # pigpio duty units per ramp tick
RAMP_INTERVAL_S   = 0.005     # seconds between ramp ticks

# Magnetometer sampling target (as fast as we can, but we'll pace to avoid
# hammering I2C). The FXOS8700 mag ODR tops out at 800 Hz in hybrid mode;
# we'll aim for ~400–500 Hz effective.
MAG_SAMPLE_INTERVAL_S = 0.002  # 2 ms → ~500 Hz target

# After calibration, how many evenly-spaced points to store per segment
MAP_RESOLUTION = 64  # 64 points per 15° segment → ~0.23° resolution

# Direction change pause (ms the motor stays at neutral before reversing)
DIRECTION_CHANGE_PAUSE_S = 0.5


# ===========================================================================
# DATA STRUCTURES
# ===========================================================================

@dataclass
class HallState:
    """Tracks Hall sensor state and segment counting."""
    segment: int = 0                # Current segment 0–23
    revolution: int = 0             # Full revolution count
    total_transitions: int = 0      # Total edges seen
    last_gpio_level: Optional[int] = None
    direction: int = 1              # +1 forward, -1 reverse
    transition_times: list = field(default_factory=list)
    index_segment: Optional[int] = None  # Segment of magnet nr. 1

@dataclass
class MagSample:
    """Single magnetometer reading with context."""
    timestamp: float        # time.monotonic()
    mag_x: float            # µT
    segment: int            # Hall segment at time of reading
    direction: int          # +1 or -1
    revolution: int         # Revolution counter


# ===========================================================================
# FXOS8700 DRIVER
# ===========================================================================

class FXOS8700:
    """Minimal driver for FXOS8700CQ magnetometer over I2C."""

    # Magnetometer sensitivity: 0.1 µT/LSB
    MAG_UT_PER_LSB = 0.1

    def __init__(self, bus_number: int = I2C_BUS, address: int = IMU_ADDR):
        self.bus = smbus2.SMBus(bus_number)
        self.addr = address

    def init(self):
        """Initialize FXOS8700 in hybrid mode with high mag ODR."""
        # Verify WHO_AM_I
        who = self.bus.read_byte_data(self.addr, FXOS_WHO_AM_I)
        if who != FXOS_WHO_AM_I_VAL:
            raise RuntimeError(
                f"FXOS8700 WHO_AM_I mismatch: got 0x{who:02X}, "
                f"expected 0x{FXOS_WHO_AM_I_VAL:02X}"
            )
        print(f"  FXOS8700 found (WHO_AM_I = 0x{who:02X})")

        # Put into standby to configure
        self.bus.write_byte_data(self.addr, FXOS_CTRL_REG1, 0x00)
        time.sleep(0.01)

        # Magnetometer control reg 1:
        #   bit 7   = m_acal (auto-cal off = 0)
        #   bit 6   = m_rst  (one-shot reset off = 0)
        #   bit 5   = m_ost  (no one-shot = 0)
        #   bit 4-2 = m_os   (oversampling ratio, 0b111 = max OSR for noise)
        #   bit 1-0 = m_hms  (0b11 = hybrid mode, both accel + mag active)
        self.bus.write_byte_data(self.addr, FXOS_M_CTRL_REG1, 0b00011111)

        # Magnetometer control reg 2:
        #   bit 5 = hyb_autoinc_mode (1 = auto-increment reads in hybrid)
        self.bus.write_byte_data(self.addr, FXOS_M_CTRL_REG2, 0b00100000)

        # CTRL_REG1: active mode, 400 Hz ODR (0b01 in DR bits), low noise
        #   bit 7-6 = aslp_rate (don't care)
        #   bit 5-3 = dr (0b001 = 400 Hz in hybrid → 200 Hz each)
        #   bit 2   = lnoise (1 = low noise)
        #   bit 1   = f_read (0 = normal 16-bit reads)
        #   bit 0   = active (1 = active mode)
        #
        #   For highest mag rate in hybrid mode, dr = 0b000 gives 800 Hz
        #   system ODR → 400 Hz for each sensor. Let's use that.
        self.bus.write_byte_data(self.addr, FXOS_CTRL_REG1, 0b00000101)
        time.sleep(0.05)
        print("  FXOS8700 initialized (hybrid mode, 400 Hz mag ODR)")

    def read_mag_x(self) -> float:
        """Read magnetometer X-axis value in µT."""
        # Read 2 bytes: MSB, LSB
        msb = self.bus.read_byte_data(self.addr, FXOS_M_OUT_X_MSB)
        lsb = self.bus.read_byte_data(self.addr, FXOS_M_OUT_X_LSB)
        raw = (msb << 8) | lsb
        # Convert to signed 16-bit
        if raw >= 32768:
            raw -= 65536
        return raw * self.MAG_UT_PER_LSB

    def read_mag_x_fast(self) -> float:
        """Read mag X with a single I2C transaction (block read)."""
        data = self.bus.read_i2c_block_data(self.addr, FXOS_M_OUT_X_MSB, 2)
        raw = (data[0] << 8) | data[1]
        if raw >= 32768:
            raw -= 65536
        return raw * self.MAG_UT_PER_LSB

    def close(self):
        """Put sensor into standby and close bus."""
        try:
            self.bus.write_byte_data(self.addr, FXOS_CTRL_REG1, 0x00)
        except Exception:
            pass
        self.bus.close()


# ===========================================================================
# MOTOR CONTROL
# ===========================================================================

class MotorController:
    """PWM motor control via pigpio with gentle ramping."""

    def __init__(self, pi: pigpio.pi):
        self.pi = pi
        self.current_duty = PWM_NEUTRAL
        self.enabled = False

        # Set up hardware PWM at neutral
        self.pi.hardware_PWM(PWM_GPIO, PWM_FREQUENCY, PWM_NEUTRAL)
        # Enable pin LOW (disabled)
        self.pi.set_mode(ENABLE_GPIO, pigpio.OUTPUT)
        self.pi.write(ENABLE_GPIO, 0)

    def enable(self):
        """Enable the motor driver."""
        self.pi.write(ENABLE_GPIO, 1)
        self.enabled = True

    def disable(self):
        """Disable the motor driver and return to neutral."""
        self.pi.write(ENABLE_GPIO, 0)
        self.enabled = False

    def set_neutral(self):
        """Immediately set PWM to neutral."""
        self.current_duty = PWM_NEUTRAL
        self.pi.hardware_PWM(PWM_GPIO, PWM_FREQUENCY, PWM_NEUTRAL)

    def ramp_to(self, target_duty: int):
        """
        Smoothly ramp PWM from current duty to target duty.
        Blocks until ramp is complete.
        """
        target_duty = max(0, min(1_000_000, target_duty))

        while self.current_duty != target_duty:
            if self.current_duty < target_duty:
                self.current_duty = min(self.current_duty + RAMP_STEP, target_duty)
            else:
                self.current_duty = max(self.current_duty - RAMP_STEP, target_duty)

            self.pi.hardware_PWM(PWM_GPIO, PWM_FREQUENCY, self.current_duty)
            time.sleep(RAMP_INTERVAL_S)

    def ramp_to_neutral(self):
        """Ramp back to 50% neutral."""
        self.ramp_to(PWM_NEUTRAL)

    def emergency_stop(self):
        """Immediate stop: neutral + disable."""
        self.set_neutral()
        self.disable()

    @staticmethod
    def percent_to_duty(direction: int, percent: float) -> int:
        """
        Convert a motor command percentage and direction to pigpio duty.

        direction: +1 = pull up (duty < 50%), -1 = push down (duty > 50%)
        percent: 0–100, how far from neutral

        In pigpio, duty range is 0–1,000,000 (representing 0–100% duty cycle).
        Neutral = 500,000.
        """
        offset = int((percent / 100.0) * 500_000)
        if direction == 1:
            # Pull up → duty below neutral
            return PWM_NEUTRAL - offset
        else:
            # Push down → duty above neutral
            return PWM_NEUTRAL + offset


# ===========================================================================
# CALIBRATION ENGINE
# ===========================================================================

class CalibrationEngine:
    """
    Orchestrates the calibration procedure:
    1. Initialize hardware
    2. Spin forward N revolutions while recording
    3. Pause, reverse
    4. Spin reverse N revolutions while recording
    5. Build per-segment calibration maps
    6. Identify index magnet (nr. 1)
    7. Save to file
    """

    def __init__(self):
        self.pi: Optional[pigpio.pi] = None
        self.imu: Optional[FXOS8700] = None
        self.motor: Optional[MotorController] = None
        self.hall = HallState()
        self.samples: list[MagSample] = []
        self._hall_callback = None
        self._shutdown = False

    # ---- lifecycle ----

    def setup(self):
        """Initialize all hardware."""
        print("\n=== Wave Simulator Calibration ===\n")

        # Connect to pigpio daemon
        print("[1/4] Connecting to pigpio daemon...")
        self.pi = pigpio.pi()
        if not self.pi.connected:
            raise RuntimeError(
                "Cannot connect to pigpio daemon. "
                "Start it with: sudo pigpiod"
            )
        print("  pigpio connected")

        # Initialize IMU
        print("[2/4] Initializing FXOS8700 IMU...")
        self.imu = FXOS8700()
        self.imu.init()

        # Initialize motor
        print("[3/4] Initializing motor controller...")
        self.motor = MotorController(self.pi)
        print("  Motor at neutral, driver disabled")

        # Set up Hall sensor
        print("[4/4] Setting up Hall sensor...")
        self.pi.set_mode(HALL_GPIO, pigpio.INPUT)
        self.pi.set_pull_up_down(HALL_GPIO, pigpio.PUD_UP)

        # Read initial state
        self.hall.last_gpio_level = self.pi.read(HALL_GPIO)

        # Register edge callback (both edges — latching sensor toggles)
        self._hall_callback = self.pi.callback(
            HALL_GPIO, pigpio.EITHER_EDGE, self._on_hall_edge
        )
        print(f"  Hall sensor ready (initial level: {self.hall.last_gpio_level})")

        # Register signal handler for clean shutdown
        signal.signal(signal.SIGINT, self._signal_handler)
        signal.signal(signal.SIGTERM, self._signal_handler)

        print("\nHardware initialized successfully.\n")

    def cleanup(self):
        """Stop motor, disable driver, close resources."""
        print("\nCleaning up...")
        if self.motor:
            self.motor.emergency_stop()
        if self._hall_callback:
            self._hall_callback.cancel()
        if self.imu:
            self.imu.close()
        if self.pi and self.pi.connected:
            self.pi.hardware_PWM(PWM_GPIO, PWM_FREQUENCY, PWM_NEUTRAL)
            self.pi.write(ENABLE_GPIO, 0)
            self.pi.stop()
        print("Cleanup complete. Motor disabled.")

    def _signal_handler(self, signum, frame):
        """Handle Ctrl+C gracefully."""
        print("\n\n*** Interrupt received — stopping motor ***")
        self._shutdown = True
        self.cleanup()
        sys.exit(0)

    # ---- Hall sensor callback ----

    def _on_hall_edge(self, gpio, level, tick):
        """
        Called on every Hall sensor edge.
        Updates segment counter based on current motor direction.
        """
        if level == 2:  # pigpio watchdog timeout, ignore
            return

        self.hall.last_gpio_level = level
        self.hall.total_transitions += 1
        self.hall.transition_times.append(time.monotonic())

        # Update segment counter
        self.hall.segment += self.hall.direction
        if self.hall.segment >= MAGNETS:
            self.hall.segment = 0
            self.hall.revolution += 1
        elif self.hall.segment < 0:
            self.hall.segment = MAGNETS - 1
            self.hall.revolution -= 1

    # ---- data collection ----

    def _collect_samples(self, duration_revs: int, direction: int):
        """
        Spin the motor and collect magnetometer samples for the given
        number of revolutions in the given direction.

        Returns when the target revolution count is reached or on shutdown.
        """
        self.hall.direction = direction
        dir_str = "FORWARD" if direction == 1 else "REVERSE"

        # Reset revolution tracking for this pass
        start_rev = self.hall.revolution
        target_transitions = duration_revs * MAGNETS
        start_transitions = self.hall.total_transitions

        target_duty = MotorController.percent_to_duty(
            direction, CALIBRATION_MOTOR_CMD_PERCENT
        )

        print(f"  Ramping motor {dir_str}...")
        self.motor.enable()
        self.motor.ramp_to(target_duty)
        print(f"  Motor running at {CALIBRATION_MOTOR_CMD_PERCENT}% {dir_str}")
        print(f"  Collecting data for ~{duration_revs} revolutions...")

        samples_this_pass = 0
        last_print_transitions = start_transitions

        while not self._shutdown:
            elapsed_transitions = self.hall.total_transitions - start_transitions
            if elapsed_transitions >= target_transitions:
                break

            # Sample magnetometer
            t = time.monotonic()
            try:
                mag_x = self.imu.read_mag_x_fast()
            except Exception as e:
                print(f"  [warn] IMU read error: {e}")
                time.sleep(0.001)
                continue

            sample = MagSample(
                timestamp=t,
                mag_x=mag_x,
                segment=self.hall.segment,
                direction=direction,
                revolution=self.hall.revolution,
            )
            self.samples.append(sample)
            samples_this_pass += 1

            # Progress update every 24 transitions (1 revolution)
            if self.hall.total_transitions - last_print_transitions >= MAGNETS:
                last_print_transitions = self.hall.total_transitions
                revs_done = elapsed_transitions / MAGNETS
                print(
                    f"    {revs_done:.1f}/{duration_revs} revs | "
                    f"{samples_this_pass} samples | "
                    f"seg={self.hall.segment}"
                )

            # Pace the sampling loop
            elapsed = time.monotonic() - t
            sleep_time = MAG_SAMPLE_INTERVAL_S - elapsed
            if sleep_time > 0:
                time.sleep(sleep_time)

        print(
            f"  Pass complete: {samples_this_pass} samples, "
            f"{elapsed_transitions} Hall transitions"
        )

    # ---- map building ----

    def _build_calibration_map(self) -> dict:
        """
        Build per-segment calibration curves from collected samples.

        For each segment and direction, we have many mag_x readings taken
        at varying positions within the segment. We sort them by timestamp
        (which corresponds to position progression within the segment) and
        resample to MAP_RESOLUTION evenly-spaced points.

        Returns a dict ready for JSON serialization.
        """
        print("\n--- Building Calibration Map ---\n")

        # Organize samples by (direction, segment, segment_entry_index)
        # We need to split samples into individual segment traversals.
        # A "traversal" is a contiguous run of samples within the same segment.

        forward_samples: dict[int, list[list[MagSample]]] = {
            s: [] for s in range(MAGNETS)
        }
        reverse_samples: dict[int, list[list[MagSample]]] = {
            s: [] for s in range(MAGNETS)
        }

        # Group samples into traversals
        current_seg = None
        current_dir = None
        current_traversal: list[MagSample] = []

        for sample in self.samples:
            if sample.segment != current_seg or sample.direction != current_dir:
                # Flush previous traversal
                if current_traversal and current_seg is not None:
                    target = (
                        forward_samples if current_dir == 1 else reverse_samples
                    )
                    target[current_seg].append(current_traversal)

                current_seg = sample.segment
                current_dir = sample.direction
                current_traversal = [sample]
            else:
                current_traversal.append(sample)

        # Flush last traversal
        if current_traversal and current_seg is not None:
            target = forward_samples if current_dir == 1 else reverse_samples
            target[current_seg].append(current_traversal)

        # Build resampled curves per segment
        calibration = {
            "metadata": {
                "magnets": MAGNETS,
                "degrees_per_segment": DEGREES_PER_SEG,
                "map_resolution": MAP_RESOLUTION,
                "drum_radius_m": DRUM_RADIUS_M,
                "drum_circumference_m": DRUM_CIRCUMFERENCE_M,
                "travel_per_transition_m": TRAVEL_PER_TRANSITION_M,
                "calibration_speed_percent": CALIBRATION_MOTOR_CMD_PERCENT,
                "calibration_revolutions": CALIBRATION_REVOLUTIONS,
                "total_samples": len(self.samples),
                "timestamp": time.strftime("%Y-%m-%d %H:%M:%S"),
            },
            "forward": {},
            "reverse": {},
            "index_segment": None,
            "segment_stats": {},
        }

        # Track peak amplitude per segment to find magnet nr. 1
        segment_peak_amplitudes: dict[int, float] = {}

        for direction_label, sample_dict in [
            ("forward", forward_samples),
            ("reverse", reverse_samples),
        ]:
            dir_map = {}

            for seg_id in range(MAGNETS):
                traversals = sample_dict[seg_id]
                if not traversals:
                    print(f"  [warn] No {direction_label} traversals for segment {seg_id}")
                    dir_map[str(seg_id)] = {
                        "curve": [0.0] * MAP_RESOLUTION,
                        "min": 0.0,
                        "max": 0.0,
                        "traversals": 0,
                    }
                    continue

                # Average across multiple traversals of the same segment.
                # For each traversal, normalize time to [0, 1] within that
                # traversal, then resample to MAP_RESOLUTION points.
                resampled_curves = []

                for trav in traversals:
                    if len(trav) < 3:
                        continue  # Too few samples to interpolate

                    t_start = trav[0].timestamp
                    t_end = trav[-1].timestamp
                    t_span = t_end - t_start

                    if t_span <= 0:
                        continue

                    # Normalize timestamps to [0, 1]
                    normalized = [
                        ((s.timestamp - t_start) / t_span, s.mag_x) for s in trav
                    ]

                    # Resample to MAP_RESOLUTION evenly spaced points
                    resampled = []
                    for i in range(MAP_RESOLUTION):
                        target_t = i / (MAP_RESOLUTION - 1)

                        # Find surrounding samples for linear interpolation
                        # Binary search would be faster but this is fine for calibration
                        lower_idx = 0
                        for j in range(len(normalized) - 1):
                            if normalized[j + 1][0] >= target_t:
                                lower_idx = j
                                break
                        else:
                            lower_idx = len(normalized) - 2

                        t0, v0 = normalized[lower_idx]
                        t1, v1 = normalized[lower_idx + 1]

                        if t1 - t0 > 0:
                            frac = (target_t - t0) / (t1 - t0)
                            value = v0 + frac * (v1 - v0)
                        else:
                            value = v0

                        resampled.append(value)

                    resampled_curves.append(resampled)

                if not resampled_curves:
                    print(f"  [warn] No usable {direction_label} traversals for segment {seg_id}")
                    dir_map[str(seg_id)] = {
                        "curve": [0.0] * MAP_RESOLUTION,
                        "min": 0.0,
                        "max": 0.0,
                        "traversals": 0,
                    }
                    continue

                # Average all resampled curves
                avg_curve = []
                for i in range(MAP_RESOLUTION):
                    vals = [c[i] for c in resampled_curves]
                    avg_curve.append(sum(vals) / len(vals))

                seg_min = min(avg_curve)
                seg_max = max(avg_curve)
                peak_amplitude = max(abs(seg_min), abs(seg_max))

                dir_map[str(seg_id)] = {
                    "curve": [round(v, 2) for v in avg_curve],
                    "min": round(seg_min, 2),
                    "max": round(seg_max, 2),
                    "traversals": len(resampled_curves),
                }

                # Track peak for index detection
                if seg_id not in segment_peak_amplitudes:
                    segment_peak_amplitudes[seg_id] = peak_amplitude
                else:
                    segment_peak_amplitudes[seg_id] = max(
                        segment_peak_amplitudes[seg_id], peak_amplitude
                    )

                print(
                    f"  Segment {seg_id:2d} {direction_label:7s}: "
                    f"{len(resampled_curves)} traversals, "
                    f"range [{seg_min:.1f}, {seg_max:.1f}] µT"
                )

            calibration[direction_label] = dir_map

        # Identify index magnet (nr. 1) — the segment with highest peak amplitude
        if segment_peak_amplitudes:
            index_seg = max(segment_peak_amplitudes, key=segment_peak_amplitudes.get)
            calibration["index_segment"] = index_seg
            print(
                f"\n  Index magnet (nr. 1) detected at segment {index_seg} "
                f"(peak amplitude: {segment_peak_amplitudes[index_seg]:.1f} µT)"
            )

        # Store per-segment statistics for diagnostics
        for seg_id, peak in sorted(segment_peak_amplitudes.items()):
            calibration["segment_stats"][str(seg_id)] = {
                "peak_amplitude_ut": round(peak, 2)
            }

        return calibration

    # ---- main calibration procedure ----

    def _wait_for_start_confirmation(self, auto_start: bool):
        """Gate calibration start in terminal mode, but allow dashboard automation."""
        prompt = (
            "Press ENTER to begin calibration.\n"
            "The motor will spin the wheel slowly.\n"
            "Make sure the area around the wheel is clear.\n"
            "> "
        )

        if auto_start:
            print("Auto-start enabled; beginning calibration without terminal confirmation.")
            return

        if sys.stdin is not None and sys.stdin.isatty():
            input(prompt)
            return

        raise RuntimeError(
            "Calibration requires terminal confirmation in interactive mode. "
            "Re-run with --auto-start when launching from the dashboard or another non-interactive process."
        )

    def run(self, auto_start: bool = False, output_path: str = "calibration_map.json"):
        """Execute the full calibration procedure."""
        self.setup()

        try:
            # Quick sensor sanity check
            print("Sensor check:")
            for _ in range(5):
                val = self.imu.read_mag_x_fast()
                print(f"  Mag X = {val:.1f} µT")
                time.sleep(0.1)

            hall_level = self.pi.read(HALL_GPIO)
            print(f"  Hall level = {hall_level}")
            print()

            self._wait_for_start_confirmation(auto_start=auto_start)

            # ---- Forward pass ----
            print(f"\n=== FORWARD PASS ({CALIBRATION_REVOLUTIONS} revolutions) ===\n")
            self._collect_samples(CALIBRATION_REVOLUTIONS, direction=1)

            # Ramp down and pause
            print("  Ramping to neutral...")
            self.motor.ramp_to_neutral()
            print(f"  Pausing {DIRECTION_CHANGE_PAUSE_S}s before direction change...")
            time.sleep(DIRECTION_CHANGE_PAUSE_S)

            if self._shutdown:
                return

            # ---- Reverse pass ----
            print(f"\n=== REVERSE PASS ({CALIBRATION_REVOLUTIONS} revolutions) ===\n")
            self._collect_samples(CALIBRATION_REVOLUTIONS, direction=-1)

            # Stop motor
            print("  Ramping to neutral...")
            self.motor.ramp_to_neutral()
            self.motor.disable()

            if self._shutdown:
                return

            # ---- Build map ----
            print(f"\nTotal samples collected: {len(self.samples)}")
            print(f"Total Hall transitions: {self.hall.total_transitions}")

            calibration = self._build_calibration_map()

            # ---- Save ----
            output_path_obj = Path(output_path)
            with open(output_path_obj, "w") as f:
                json.dump(calibration, f, indent=2)

            print(f"\nCalibration map saved to: {output_path_obj.resolve()}")
            print(f"  Segments: {MAGNETS}")
            print(f"  Points per segment: {MAP_RESOLUTION}")
            print(f"  Index segment (magnet nr. 1): {calibration['index_segment']}")
            print("\nCalibration complete!\n")

        except Exception as e:
            print(f"\n*** Error during calibration: {e} ***")
            raise
        finally:
            self.cleanup()


# ===========================================================================
# ENTRY POINT
# ===========================================================================

if __name__ == "__main__":
    engine = CalibrationEngine()
    engine.run()