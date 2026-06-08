#!/usr/bin/env python3
"""Streamlit dashboard for wave controller + calibration workflows."""

from __future__ import annotations

import json
import os
import subprocess
import sys
import threading
import time
from dataclasses import dataclass, field
from datetime import datetime, timezone
from pathlib import Path

import pandas as pd
import plotly.graph_objects as go
import streamlit as st

ROOT = Path(__file__).resolve().parent
CONTROLLER_PATH = ROOT / "controller.py"
CALIBRATOR_PATH = ROOT / "calibrate.py"
KILL_MOTOR_PATH = ROOT / "kill_motor.py"
CALIBRATION_MAP_PATH = ROOT / "calibration_map.json"
PYTHON_BIN = sys.executable or "python3"


@dataclass
class ProcessState:
    process: subprocess.Popen | None = None
    lines: list[str] = field(default_factory=list)
    telemetry: list[dict] = field(default_factory=list)
    is_running: bool = False
    returncode: int | None = None
    status: str = "idle"
    last_error: str = ""
    last_started_at: float | None = None
    last_stopped_at: float | None = None
    last_command: str = ""


def _init_state() -> None:
    if "controller" not in st.session_state:
        st.session_state.controller = ProcessState()
    if "calibration" not in st.session_state:
        st.session_state.calibration = ProcessState()
    if "logger_enabled" not in st.session_state:
        st.session_state.logger_enabled = False
    if "log_buffer" not in st.session_state:
        st.session_state.log_buffer = []
    if "log_cursor" not in st.session_state:
        st.session_state.log_cursor = 0
    if "kill_output" not in st.session_state:
        st.session_state.kill_output = []


def _append_line(state: ProcessState, line: str, limit: int = 400) -> None:
    clean = line.rstrip("\n").rstrip("\r")
    if not clean:
        return
    state.lines.append(clean)
    if len(state.lines) > limit:
        state.lines[:] = state.lines[-limit:]


def _append_telemetry(state: ProcessState, payload: dict, limit: int = 4000) -> None:
    state.telemetry.append(payload)
    if len(state.telemetry) > limit:
        overflow = len(state.telemetry) - limit
        del state.telemetry[:overflow]
        if st.session_state.log_cursor >= overflow:
            st.session_state.log_cursor -= overflow
        else:
            st.session_state.log_cursor = 0


def _process_env() -> dict[str, str]:
    env = os.environ.copy()
    env["PYTHONUNBUFFERED"] = "1"
    return env


def _reset_process_state(state: ProcessState, preserve_telemetry: bool = True) -> None:
    state.lines.clear()
    if not preserve_telemetry:
        state.telemetry.clear()
    state.returncode = None
    state.status = "starting"
    state.last_error = ""
    state.last_started_at = time.time()
    state.last_stopped_at = None


def _mark_process_exited(state: ProcessState, proc: subprocess.Popen, label: str) -> None:
    if not state.is_running and state.returncode == proc.poll():
        return
    state.is_running = False
    state.returncode = proc.poll()
    state.last_stopped_at = time.time()
    if state.returncode == 0:
        state.status = "stopped"
    else:
        state.status = "exited"
        if not state.last_error:
            state.last_error = f"{label} exited with code {state.returncode}."
    _append_line(state, f"[{label}] process exited with code {state.returncode}")


def _reader_thread(proc: subprocess.Popen, state: ProcessState, label: str, parse_telemetry: bool) -> None:
    assert proc.stdout is not None
    try:
        for raw_line in iter(proc.stdout.readline, ""):
            if raw_line == "":
                break
            line = raw_line.rstrip("\n")
            if parse_telemetry and line.startswith("TELEMETRY "):
                try:
                    payload = json.loads(line[len("TELEMETRY "):])
                    _append_telemetry(state, payload)
                except json.JSONDecodeError:
                    _append_line(state, line)
            else:
                _append_line(state, line)
    except Exception as exc:
        state.last_error = f"Reader thread error for {label}: {exc}"
        _append_line(state, f"[{label}] reader thread error: {exc}")
    finally:
        _mark_process_exited(state, proc, label)


def _launch_process(
    *,
    cmd: list[str],
    state: ProcessState,
    label: str,
    parse_telemetry: bool,
    needs_stdin: bool,
    preserve_telemetry: bool = True,
) -> None:
    if state.is_running:
        _append_line(state, f"[{label}] already running")
        return

    _reset_process_state(state, preserve_telemetry=preserve_telemetry)
    _append_line(state, f"[{label}] launching: {' '.join(cmd)}")

    proc = subprocess.Popen(
        cmd,
        cwd=ROOT,
        stdin=subprocess.PIPE if needs_stdin else subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        bufsize=1,
        env=_process_env(),
    )
    state.process = proc
    state.is_running = True
    state.status = "running"

    thread = threading.Thread(
        target=_reader_thread,
        args=(proc, state, label, parse_telemetry),
        daemon=True,
    )
    thread.start()


def _refresh_process_state(state: ProcessState, label: str) -> None:
    proc = state.process
    if not proc:
        return
    if state.is_running and proc.poll() is not None:
        _mark_process_exited(state, proc, label)


def _terminate_process(state: ProcessState, label: str, graceful_command: str | None = None) -> None:
    proc = state.process
    if not proc:
        return

    if proc.poll() is None and graceful_command and proc.stdin:
        try:
            proc.stdin.write(graceful_command + "\n")
            proc.stdin.flush()
            time.sleep(0.2)
        except Exception as exc:
            _append_line(state, f"[{label}] graceful stop failed: {exc}")

    if proc.poll() is None:
        proc.terminate()
        try:
            proc.wait(timeout=2.0)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait(timeout=2.0)

    _mark_process_exited(state, proc, label)


def start_controller(calibration_file: str) -> None:
    state: ProcessState = st.session_state.controller
    calibration_path = Path(calibration_file)
    if not calibration_path.is_absolute():
        calibration_path = ROOT / calibration_path

    if not calibration_path.exists():
        state.last_error = f"Calibration file not found: {calibration_path}"
        _append_line(state, state.last_error)
        return

    cmd = [PYTHON_BIN, str(CONTROLLER_PATH), "--telemetry-json", "--cal", str(calibration_path)]
    _launch_process(
        cmd=cmd,
        state=state,
        label="controller",
        parse_telemetry=True,
        needs_stdin=True,
        preserve_telemetry=False,
    )
    st.session_state.log_cursor = 0


def stop_controller() -> None:
    _terminate_process(st.session_state.controller, "controller", graceful_command="quit")


def send_controller_command(cmd: str) -> None:
    state: ProcessState = st.session_state.controller
    _refresh_process_state(state, "controller")
    proc = state.process

    if not proc or proc.poll() is not None or not proc.stdin:
        state.last_error = "Controller is not running, so the command was not sent."
        _append_line(state, f"[controller] command not sent: {cmd}")
        return

    try:
        proc.stdin.write(cmd.strip() + "\n")
        proc.stdin.flush()
        state.last_command = cmd.strip()
        _append_line(state, f"> {cmd.strip()}")
    except Exception as exc:
        state.last_error = f"Failed to send command '{cmd}': {exc}"
        _append_line(state, f"[controller] failed to send command '{cmd}': {exc}")
        _refresh_process_state(state, "controller")


def run_calibration(output_file: str) -> None:
    state: ProcessState = st.session_state.calibration
    output_path = Path(output_file)
    if not output_path.is_absolute():
        output_path = ROOT / output_path

    cmd = [PYTHON_BIN, str(CALIBRATOR_PATH), "--auto-start", "--output", str(output_path)]
    _launch_process(
        cmd=cmd,
        state=state,
        label="calibration",
        parse_telemetry=False,
        needs_stdin=False,
        preserve_telemetry=True,
    )


def stop_calibration() -> None:
    _terminate_process(st.session_state.calibration, "calibration")


def run_emergency_kill() -> None:
    proc = subprocess.run(
        [PYTHON_BIN, str(KILL_MOTOR_PATH)],
        cwd=ROOT,
        capture_output=True,
        text=True,
        env=_process_env(),
    )
    output = (proc.stdout or "") + (proc.stderr or "")
    lines = [line for line in output.splitlines() if line.strip()]
    st.session_state.kill_output = lines[-120:]


def _sync_log_buffer() -> None:
    telemetry = st.session_state.controller.telemetry
    if not st.session_state.logger_enabled:
        st.session_state.log_cursor = len(telemetry)
        return

    cursor = min(st.session_state.log_cursor, len(telemetry))
    if cursor < len(telemetry):
        st.session_state.log_buffer.extend(telemetry[cursor:])
        st.session_state.log_cursor = len(telemetry)


def telemetry_df() -> pd.DataFrame:
    data = st.session_state.controller.telemetry
    if not data:
        return pd.DataFrame()
    df = pd.DataFrame(data)
    if "time" in df.columns:
        df["dt"] = pd.to_datetime(df["time"], unit="s")
    return df


def render_calibration_map(calibration_file: str) -> None:
    st.subheader("Calibration map visualisation")
    calibration_path = Path(calibration_file)
    if not calibration_path.is_absolute():
        calibration_path = ROOT / calibration_path

    if not calibration_path.exists():
        st.info(f"No calibration map found at {calibration_path}.")
        return

    try:
        with calibration_path.open("r", encoding="utf-8") as f:
            cal = json.load(f)
    except Exception as exc:
        st.error(f"Could not load calibration map: {exc}")
        return

    direction = st.selectbox("Direction", ["forward", "reverse"], key="cal_map_dir")
    segments = sorted(int(s) for s in cal.get(direction, {}).keys())
    if not segments:
        st.info("Selected direction has no segment data.")
        return

    seg = st.selectbox("Segment", segments, key="cal_map_seg")
    curve = cal[direction][str(seg)]["curve"]

    fig = go.Figure()
    fig.add_trace(go.Scatter(y=curve, mode="lines", name=f"{direction} seg {seg}"))
    fig.update_layout(height=300, margin=dict(l=20, r=20, t=20, b=20), yaxis_title="Mag X (µT)")
    st.plotly_chart(fig, use_container_width=True)

    st.json({
        "metadata": cal.get("metadata", {}),
        "index_segment": cal.get("index_segment"),
    })


def _render_process_box(title: str, state: ProcessState) -> None:
    status_text = state.status
    if state.is_running:
        status_text = "running"
    st.markdown(f"**{title} status:** {status_text}")
    if state.returncode is not None:
        st.caption(f"Last return code: {state.returncode}")
    if state.last_error:
        st.warning(state.last_error)
    if state.last_started_at:
        started = datetime.fromtimestamp(state.last_started_at, tz=timezone.utc).strftime("%Y-%m-%d %H:%M:%S UTC")
        st.caption(f"Started: {started}")
    if state.last_command:
        st.caption(f"Last command: `{state.last_command}`")


def main() -> None:
    st.set_page_config(page_title="Wave Simulator Dashboard", layout="wide")
    _init_state()
    _refresh_process_state(st.session_state.controller, "controller")
    _refresh_process_state(st.session_state.calibration, "calibration")
    _sync_log_buffer()

    st.title("Wave Simulator Dashboard")
    st.caption("Run calibration and controller, tune control parameters, plot telemetry, and export logs.")

    if os.geteuid() != 0:
        st.info(
            "This dashboard now starts the same scripts non-interactively, but hardware access still depends on the "
            "permissions of the account running Streamlit. If startup fails, check the process output panels below."
        )

    left, right = st.columns(2)

    with left:
        st.subheader("Controller")
        _render_process_box("Controller", st.session_state.controller)
        cal_path = st.text_input("Calibration file", value=str(CALIBRATION_MAP_PATH))
        c1, c2, c3 = st.columns(3)
        if c1.button("Start controller", disabled=st.session_state.controller.is_running):
            start_controller(cal_path)
        if c2.button("Stop controller", disabled=not st.session_state.controller.is_running):
            stop_controller()
        if c3.button("Run emergency kill"):
            run_emergency_kill()
            stop_controller()
            stop_calibration()

        st.markdown("**Modes / actions**")
        action_cols = st.columns(4)
        if action_cols[0].button("Disable"):
            send_controller_command("disable")
        if action_cols[1].button("Hold"):
            send_controller_command("hold")
        if action_cols[2].button("Zero"):
            send_controller_command("zero")
        if action_cols[3].button("Kill"):
            send_controller_command("kill")

        manual_pct = st.slider("Manual command (%)", min_value=-50.0, max_value=50.0, value=0.0, step=0.5)
        if st.button("Apply manual"):
            send_controller_command(f"manual {manual_pct}")

        pos_target = st.number_input("Position target (m)", value=0.0, step=0.01)
        vel_target = st.number_input("Velocity target (m/s)", value=0.0, step=0.01)
        wave_amp = st.number_input("Wave amplitude (m)", value=0.15, step=0.01)
        wave_period = st.number_input("Wave period (s)", value=3.0, step=0.1)

        apply_cols = st.columns(3)
        if apply_cols[0].button("Run position"):
            send_controller_command(f"pos {pos_target}")
        if apply_cols[1].button("Run velocity"):
            send_controller_command(f"vel {vel_target}")
        if apply_cols[2].button("Run wave"):
            send_controller_command(f"wave {wave_amp} {wave_period}")

        st.markdown("**Tune controller parameters**")
        tunables = {
            "pos_kp": st.number_input("POS Kp", value=5.0, step=0.1),
            "pos_ki": st.number_input("POS Ki", value=0.5, step=0.1),
            "pos_kd": st.number_input("POS Kd", value=1.0, step=0.1),
            "pos_integral_limit": st.number_input("POS integral limit", value=20.0, step=1.0),
            "vel_kp": st.number_input("VEL Kp", value=3.0, step=0.1),
            "vel_ki": st.number_input("VEL Ki", value=1.0, step=0.1),
            "vel_integral_limit": st.number_input("VEL integral limit", value=15.0, step=1.0),
            "max_motor_cmd_percent": st.number_input("Max motor cmd %", value=50.0, step=1.0),
            "min_motor_cmd_percent": st.number_input("Min motor cmd %", value=1.0, step=0.1),
            "pwm_ramp_step": st.number_input("PWM ramp step", value=5000.0, step=100.0),
            "velocity_alpha": st.number_input("Velocity alpha", value=0.3, step=0.01),
            "status_interval_s": st.number_input("Status interval (s)", value=0.25, step=0.05),
        }
        if st.button("Apply all tunables"):
            for k, v in tunables.items():
                send_controller_command(f"set {k} {v}")

    with right:
        st.subheader("Calibration")
        _render_process_box("Calibration", st.session_state.calibration)
        output_path = st.text_input("Calibration output file", value=str(CALIBRATION_MAP_PATH))
        k1, k2 = st.columns(2)
        if k1.button("Run calibration", disabled=st.session_state.calibration.is_running):
            run_calibration(output_path)
        if k2.button("Stop calibration", disabled=not st.session_state.calibration.is_running):
            stop_calibration()

        render_calibration_map(output_path)

    st.subheader("Telemetry plots")
    df = telemetry_df()
    if df.empty:
        st.info("No telemetry yet. Start controller to stream data.")
    else:
        fig = go.Figure()
        if "position_m" in df.columns:
            fig.add_trace(go.Scatter(x=df["dt"], y=df["position_m"], name="Position (m)", mode="lines"))
        if "velocity_mps" in df.columns:
            fig.add_trace(go.Scatter(x=df["dt"], y=df["velocity_mps"], name="Velocity (m/s)", mode="lines"))
        if "target_position_m" in df.columns:
            fig.add_trace(go.Scatter(x=df["dt"], y=df["target_position_m"], name="Target position (m)", mode="lines"))
        fig.update_layout(height=340, margin=dict(l=20, r=20, t=20, b=20))
        st.plotly_chart(fig, use_container_width=True)

    st.subheader("Data logging")
    st.session_state.logger_enabled = st.toggle("Log telemetry frames", value=st.session_state.logger_enabled)
    if st.button("Clear logged buffer"):
        st.session_state.log_buffer = []
        st.session_state.log_cursor = len(st.session_state.controller.telemetry)

    if st.session_state.log_buffer:
        log_df = pd.DataFrame(st.session_state.log_buffer)
        st.write(f"Buffered rows: {len(log_df)}")
        st.download_button(
            "Download CSV",
            log_df.to_csv(index=False).encode("utf-8"),
            file_name=f"wave_log_{datetime.now(timezone.utc).strftime('%Y%m%d_%H%M%S')}.csv",
            mime="text/csv",
        )

    st.subheader("Emergency kill output")
    st.code("\n".join(st.session_state.kill_output[-80:]) or "(no output)")

    st.subheader("Controller output")
    st.code("\n".join(st.session_state.controller.lines[-120:]) or "(no output)")

    st.subheader("Calibration output")
    st.code("\n".join(st.session_state.calibration.lines[-120:]) or "(no output)")


if __name__ == "__main__":
    main()
