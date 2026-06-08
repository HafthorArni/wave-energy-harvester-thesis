"""
Multi-amplitude open-circuit free-decay analysis
================================================

Analyses the manual open-circuit free-decay records collected at several
nominal release amplitudes.  The purpose is to test whether the prototype
natural frequency and open-circuit mechanical damping depend on release
amplitude, and to extract a Coulomb-plus-viscous decomposition of the
mechanical loss directly from the amplitude-dependence of the equivalent
viscous damping coefficient.

IMPORTANT EXPERIMENT NOTE
-------------------------
The CSV files from this experiment may contain rload_ohm = 9.8 and mode =
"bypass" because of the logger state at the time of recording.  For this
experiment those metadata fields are intentionally ignored: every run is
processed as OPEN CIRCUIT.  Therefore p_bypass is not treated as real
load power.  The voltage channel may still be used as an open-circuit
terminal-voltage / EMF diagnostic.

QUALITY HANDLING
----------------
Runs that produce only three or fewer extrema are flagged
``marginal_few_extrema``.  Their fitted f_n and zeta values are unreliable
because the decay died into the noise floor before completing two clean
cycles.  An amplitude group is treated as ``marginal`` when at least half
its runs carry that flag, and is excluded from the Coulomb-plus-viscous
fit and from the regression line shown in fig_02.  Marginal groups are
still plotted (with hollow markers) so the dataset coverage is visible.

Expected folder layout
----------------------
Place this script in:

    chapter_support/ch07_experimental_campaign/analysis/07_multi_amplitude_decay/analyze_multi_amplitude_decay.py

Default input folder:

    <repository-root>/experimental_data/multi_amplitude_free_decay/
        5cm/   feather_genmon_log_*.csv
        10cm/  feather_genmon_log_*.csv
        15cm/  feather_genmon_log_*.csv
        20cm/  feather_genmon_log_*.csv
        25cm/  feather_genmon_log_*.csv

Run:

    python analyze_multi_amplitude_decay.py

Optional overrides:

    python analyze_multi_amplitude_decay.py --base-dir PATH --output-dir PATH

Main outputs
------------
    output/run_metrics.csv
    output/summary_by_amplitude.csv
    output/table_multi_amplitude_decay_summary.tex
    output/console_output_log.txt
    output/fig_01_decay_traces_by_amplitude.png
    output/fig_02_summary_vs_amplitude.png
    output/fig_03_representative_envelope_fits.png
    output/fig_04_voltage_speed_kemf.png
    output/fig_05_zero_drift_diagnostic.png
    output/fig_06_coulomb_viscous_decomposition.png
    output/cycle_resolved_pairs.csv
    output/cycle_resolved_coulomb_viscous_fit.csv
    output/table_cycle_resolved_coulomb_viscous_fit.tex
    output/fig_07_cycle_resolved_coulomb_fit.png
"""

from __future__ import annotations

import argparse
import math
import re
import sys
from dataclasses import dataclass, field
from pathlib import Path
from typing import Dict, Iterable, List, Optional, Tuple

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np
import pandas as pd
from scipy.optimize import curve_fit
from scipy.signal import find_peaks, savgol_filter
from scipy.stats import linregress



# Shared repository-relative path discovery.
_ANALYSIS_DIR_FOR_IMPORT = Path(__file__).resolve().parents[1]
if str(_ANALYSIS_DIR_FOR_IMPORT) not in sys.path:
    sys.path.insert(0, str(_ANALYSIS_DIR_FOR_IMPORT))
from path_helpers import experimental_data_dir, find_repository_root

# =============================================================================
# Configuration
# =============================================================================

# Edit this list to include/exclude complete amplitude groups.  To exclude a
# group, comment out its line instead of maintaining a separate exclude list.
AMPLITUDE_FOLDERS_TO_INCLUDE = [
    "5cm",
    "10cm",
    "15cm",
    "20cm",
    "25cm",
]

# Optional per-file exclusions.  Keep empty unless you know a specific run is bad.
# Example:
# RUN_FILES_TO_EXCLUDE = {
#     "20cm": ["feather_genmon_log_2026-05-05T16-03-42-826Z.csv"],
# }
RUN_FILES_TO_EXCLUDE: Dict[str, List[str]] = {}

# Physical parameter used only to convert identified zeta and frequency to an
# equivalent viscous damping coefficient.  Set to the measured moving carriage mass.
M_CARRIAGE_KG = 6.5

# Signal-processing tunables.  These are deliberately close to the existing
# free-decay script, but the prominence thresholds are made adaptive so the 5 cm
# releases are not rejected.
PRE_BASELINE_S = 1.0
TAIL_FRACTION_FOR_SETTLED = 0.12
PREBUFFER_S = 0.15
SMOOTH_WINDOW_S = 0.15
SETTLE_BAND_CM = 0.50
SETTLE_BAND_FRAC_OF_RELEASE = 0.04
SETTLE_HOLD_S = 0.35
RELEASE_DROP_FRAC = 0.08
RELEASE_DROP_MIN_CM = 0.30
RELEASE_LOOKAHEAD_S = 6.0
RELEASE_ONSET_SLOPE_FRAC = 0.20
RELEASE_ONSET_SLOPE_MIN_CM_S = 1.5
MIN_EXTREMUM_DISTANCE_S = 0.35
MIN_EXTREMUM_PROM_CM = 0.12
MIN_EXTREMUM_PROM_FRAC = 0.035
ENVELOPE_MIN_AMP_CM = 0.20
ENVELOPE_MIN_AMP_FRAC = 0.06
KEMF_MIN_SPEED_MPS = 0.02
KEMF_SPEED_FRAC_OF_PEAK = 0.08

# Plot styling consistent with the other analysis scripts.
plt.rcParams.update({
    "font.family": "serif",
    "font.size": 11,
    "axes.labelsize": 12,
    "axes.titlesize": 13,
    "legend.fontsize": 9,
    "xtick.labelsize": 10,
    "ytick.labelsize": 10,
    "figure.dpi": 150,
    "savefig.dpi": 300,
    "savefig.bbox": "tight",
    "axes.grid": True,
    "grid.alpha": 0.3,
    "lines.linewidth": 1.2,
})

AMPLITUDE_COLORS = {
    "5cm": "#1b9e77",
    "10cm": "#d95f02",
    "15cm": "#7570b3",
    "20cm": "#e7298a",
    "25cm": "#66a61e",
}


# =============================================================================
# Data containers and logging
# =============================================================================

class Logger:
    """Duplicate stdout to both the terminal and a log file."""

    def __init__(self, filepath: Path):
        self.terminal = sys.stdout
        self.log = open(filepath, "w", encoding="utf-8")

    def write(self, message: str) -> None:
        self.terminal.write(message)
        self.log.write(message)

    def flush(self) -> None:
        self.terminal.flush()
        self.log.flush()

    def close(self) -> None:
        self.log.close()


@dataclass
class TrimResult:
    t: np.ndarray
    x_raw_cm: np.ndarray
    x_smooth_cm: np.ndarray
    x_rel_final_cm: np.ndarray
    x_rel_pre_cm: np.ndarray
    vgen_inst_V: np.ndarray
    release_idx: int
    start_idx: int
    settle_idx: int
    release_sign: float
    pre_position_cm: float
    final_position_cm: float


@dataclass
class RunMetrics:
    file: str
    amplitude_folder: str
    nominal_release_cm: float
    release_t_s: float
    start_t_s: float
    end_t_s: float
    analysis_duration_s: float
    pre_position_cm: float
    final_position_cm: float
    zero_drift_cm: float
    achieved_release_cm_pre: float
    achieved_release_cm_final: float
    first_trough_cm: float
    rebound_ratio: float
    settling_time_s: float
    freq_d_hz: float
    freq_n_hz: float
    zeta_logdec: float
    zeta_envelope: float
    zeta_best: float
    envelope_alpha_1_s: float
    c_total_Ns_per_m: float
    extrema_count: int
    kemf_Vs_per_m: float
    kemf_fit_R2: float
    kemf_points: int
    v_peak_mps: float
    vgen_peak_V: float
    quality_flag: str
    extrema_times_s: list = field(default_factory=list)
    extrema_amps_cm: list = field(default_factory=list)


# =============================================================================
# Basic utilities
# =============================================================================

def parse_nominal_release_cm(folder_name: str) -> float:
    m = re.search(r"([0-9]+(?:\.[0-9]+)?)\s*cm", folder_name.lower())
    if not m:
        return float("nan")
    return float(m.group(1))


def moving_dt_seconds(t: np.ndarray) -> float:
    dt = np.diff(t)
    dt = dt[np.isfinite(dt) & (dt > 0)]
    return float(np.median(dt)) if len(dt) else 0.05


def _odd_window_from_seconds(duration_s: float, dt: float, n_max: int) -> int:
    n = max(5, int(round(duration_s / max(dt, 1e-6))))
    if n % 2 == 0:
        n += 1
    n = min(n, n_max)
    if n % 2 == 0:
        n -= 1
    return max(5, n)


def smooth_translation(x_cm: np.ndarray, dt: float) -> np.ndarray:
    if len(x_cm) < 7:
        return x_cm.copy()
    n_max = len(x_cm) - 1 if len(x_cm) % 2 == 0 else len(x_cm)
    n = _odd_window_from_seconds(SMOOTH_WINDOW_S, dt, n_max)
    if n >= len(x_cm) or n < 5:
        return x_cm.copy()
    return savgol_filter(x_cm, window_length=n, polyorder=2, mode="interp")


def compute_velocity_mps(t: np.ndarray, x_cm: np.ndarray) -> np.ndarray:
    """Velocity from smoothed translation, returned in m/s."""
    dt = moving_dt_seconds(t)
    x_m = np.asarray(x_cm, dtype=float) / 100.0
    if len(x_m) < 7:
        return np.gradient(x_m, t)
    n_max = len(x_m) - 1 if len(x_m) % 2 == 0 else len(x_m)
    n = _odd_window_from_seconds(0.12, dt, n_max)
    if n < 5 or n >= len(x_m):
        return np.gradient(x_m, t)
    x_s = savgol_filter(x_m, window_length=n, polyorder=2, mode="interp")
    return np.gradient(x_s, t)


def fit_through_origin(x: np.ndarray, y: np.ndarray) -> Tuple[float, float, float, int]:
    """Return slope, intercept=0, through-origin R², and number of points."""
    x = np.asarray(x, dtype=float)
    y = np.asarray(y, dtype=float)
    good = np.isfinite(x) & np.isfinite(y) & (x > 0) & (y >= 0)
    if good.sum() < 8:
        return np.nan, 0.0, np.nan, int(good.sum())
    xx = x[good]
    yy = y[good]
    slope = float(np.sum(xx * yy) / max(np.sum(xx * xx), 1e-12))
    yhat = slope * xx
    r2 = float(1.0 - np.sum((yy - yhat) ** 2) / max(np.sum(yy ** 2), 1e-12))
    return slope, 0.0, r2, int(good.sum())


def exp_envelope(t: np.ndarray, A0: float, alpha: float) -> np.ndarray:
    return A0 * np.exp(-alpha * t)


# =============================================================================
# Trim-window detection
# =============================================================================

def estimate_pre_position(t: np.ndarray, x_s: np.ndarray) -> float:
    """Estimate the initial rest position before the carriage is lifted."""
    if len(t) < 5:
        return float(np.nanmedian(x_s))
    mask = t <= min(PRE_BASELINE_S, max(0.25, 0.12 * float(t[-1])))
    if mask.sum() < 5:
        mask = np.arange(len(t)) < min(len(t), 15)
    return float(np.nanmedian(x_s[mask]))


def estimate_final_position(x_s: np.ndarray) -> float:
    tail_n = max(8, int(round(TAIL_FRACTION_FOR_SETTLED * len(x_s))))
    tail_n = min(tail_n, len(x_s))
    return float(np.nanmedian(x_s[-tail_n:]))


def detect_release_idx(t: np.ndarray, x_s: np.ndarray, final_pos: float) -> Tuple[int, float]:
    """
    Detect release after manual displacement.

    The common case is a positive lift followed by a downward release, but the
    sign is inferred so the method also works if a record is released in the
    opposite direction.  The detector intentionally uses the strongest downward
    motion after the lifted/held peak, rather than the first small drop from the
    peak.  This avoids falsely triggering on small manual settling adjustments
    before the carriage is actually released.
    """
    x_rel = x_s - final_pos
    max_rel = float(np.nanmax(x_rel))
    min_rel = float(np.nanmin(x_rel))
    release_sign = 1.0 if abs(max_rel) >= abs(min_rel) else -1.0
    y = release_sign * x_rel

    peak_idx = int(np.nanargmax(y))
    dt = moving_dt_seconds(t)
    search_n = max(3, int(round(RELEASE_LOOKAHEAD_S / max(dt, 1e-6))))
    search_end = min(len(y), peak_idx + search_n)
    if search_end <= peak_idx + 2:
        return peak_idx, release_sign

    dydt = np.gradient(y, t)
    local = dydt[peak_idx:search_end]
    if not np.isfinite(local).any():
        return peak_idx, release_sign

    strongest_rel = int(np.nanargmin(local))
    strongest_idx = peak_idx + strongest_rel
    strongest_down = abs(float(dydt[strongest_idx]))

    # If no meaningful falling motion is found, fall back to the peak itself.
    if strongest_down < RELEASE_ONSET_SLOPE_MIN_CM_S:
        return peak_idx, release_sign

    onset_thresh = -max(RELEASE_ONSET_SLOPE_MIN_CM_S,
                        RELEASE_ONSET_SLOPE_FRAC * strongest_down)

    release_idx = strongest_idx
    while release_idx > peak_idx and dydt[release_idx - 1] < onset_thresh:
        release_idx -= 1

    # Guard against selecting a point after most of the drop has already occurred.
    # If needed, step back to the last near-constant held point just before onset.
    while release_idx > peak_idx + 1 and abs(dydt[release_idx - 1]) < 0.25 * abs(onset_thresh):
        release_idx -= 1

    return int(release_idx), release_sign


def detect_trim_window(df: pd.DataFrame) -> TrimResult:
    required = {"pc_recv_unix_ms", "translation_cm"}
    missing = sorted(required - set(df.columns))
    if missing:
        raise ValueError(f"Missing required column(s): {missing}")

    t = (df["pc_recv_unix_ms"].to_numpy(dtype=float) - float(df["pc_recv_unix_ms"].iloc[0])) / 1000.0
    x_raw = df["translation_cm"].to_numpy(dtype=float)
    vgen = df["vgen_inst"].to_numpy(dtype=float) if "vgen_inst" in df.columns else np.full_like(x_raw, np.nan)

    # Remove non-finite samples while preserving synchronisation.
    good = np.isfinite(t) & np.isfinite(x_raw)
    t = t[good]
    x_raw = x_raw[good]
    vgen = vgen[good]

    dt = moving_dt_seconds(t)
    x_s = smooth_translation(x_raw, dt)

    pre_pos = estimate_pre_position(t, x_s)
    final_pos = estimate_final_position(x_s)
    release_idx, release_sign = detect_release_idx(t, x_s, final_pos)

    x_rel_final = release_sign * (x_s - final_pos)
    x_rel_pre = release_sign * (x_s - pre_pos)

    start_t = max(float(t[0]), float(t[release_idx]) - PREBUFFER_S)
    start_idx = int(np.searchsorted(t, start_t, side="left"))

    achieved = max(0.1, float(abs(x_rel_final[release_idx])))
    band = max(SETTLE_BAND_CM, SETTLE_BAND_FRAC_OF_RELEASE * achieved)
    inside = np.abs(x_rel_final) <= band
    hold_n = max(3, int(round(SETTLE_HOLD_S / max(dt, 1e-6))))
    settle_idx = len(t) - 1
    for i in range(release_idx + 1, len(t) - hold_n + 1):
        if np.all(inside[i:i + hold_n]):
            settle_idx = i + hold_n - 1
            break

    # Add a small buffer so the plot and fit include the return into the band.
    settle_idx = min(len(t) - 1, settle_idx + max(2, int(round(0.08 / max(dt, 1e-6)))))

    return TrimResult(
        t=t,
        x_raw_cm=x_raw,
        x_smooth_cm=x_s,
        x_rel_final_cm=x_rel_final,
        x_rel_pre_cm=x_rel_pre,
        vgen_inst_V=vgen,
        release_idx=release_idx,
        start_idx=start_idx,
        settle_idx=settle_idx,
        release_sign=release_sign,
        pre_position_cm=pre_pos,
        final_position_cm=final_pos,
    )


# =============================================================================
# Metrics extraction
# =============================================================================

def _safe_zeta_from_logdec(delta: float) -> float:
    if not np.isfinite(delta) or delta <= 0:
        return float("nan")
    return float(delta / math.sqrt((2 * math.pi) ** 2 + delta ** 2))


def detect_extrema_for_decay(ta: np.ndarray, xa: np.ndarray, initial_amp_cm: float) -> Tuple[np.ndarray, np.ndarray, np.ndarray, np.ndarray]:
    """Return pos_peaks, neg_peaks, all_ext_times, all_ext_abs amplitudes."""
    if len(ta) < 5:
        return np.array([], dtype=int), np.array([], dtype=int), np.array([]), np.array([])

    dt = moving_dt_seconds(ta)
    distance = max(1, int(round(MIN_EXTREMUM_DISTANCE_S / max(dt, 1e-6))))
    prominence = max(MIN_EXTREMUM_PROM_CM, MIN_EXTREMUM_PROM_FRAC * max(initial_amp_cm, 1.0))

    pos_peaks, _ = find_peaks(xa, prominence=prominence, distance=distance)
    neg_peaks, _ = find_peaks(-xa, prominence=prominence, distance=distance)

    # Retry with lower prominence for very small or noisy decays.
    if len(pos_peaks) + len(neg_peaks) < 3:
        prominence = max(0.05, 0.5 * prominence)
        pos_peaks, _ = find_peaks(xa, prominence=prominence, distance=distance)
        neg_peaks, _ = find_peaks(-xa, prominence=prominence, distance=distance)

    all_idx = np.sort(np.concatenate([pos_peaks, neg_peaks]))
    all_t = ta[all_idx] if len(all_idx) else np.array([])
    all_abs = np.abs(xa[all_idx]) if len(all_idx) else np.array([])

    # Treat the release point as the first positive envelope point.
    if len(ta) and np.isfinite(xa[0]) and abs(xa[0]) > 0:
        all_t = np.concatenate([[0.0], all_t])
        all_abs = np.concatenate([[abs(float(xa[0]))], all_abs])

    return pos_peaks, neg_peaks, all_t, all_abs


def estimate_frequency_from_extrema(all_t: np.ndarray) -> float:
    if len(all_t) < 3:
        return float("nan")
    half_periods = np.diff(all_t)
    half_periods = half_periods[np.isfinite(half_periods) & (half_periods > 0)]
    if len(half_periods) == 0:
        return float("nan")
    # Consecutive maxima/minima are half-period apart.
    Td = 2.0 * float(np.nanmedian(half_periods))
    if Td <= 0:
        return float("nan")
    return float(1.0 / Td)


def estimate_logdec_zeta(ta: np.ndarray, xa: np.ndarray, pos_peaks: np.ndarray, neg_peaks: np.ndarray) -> Tuple[float, float]:
    """Estimate zeta using same-sign extrema where possible."""
    deltas = []

    # Positive maxima, including the initial release point as the first maximum.
    if len(ta) and xa[0] > 0:
        pos_amp = np.concatenate([[abs(float(xa[0]))], np.abs(xa[pos_peaks])])
    else:
        pos_amp = np.abs(xa[pos_peaks])
    if len(pos_amp) >= 2:
        good = (pos_amp[:-1] > 0) & (pos_amp[1:] > 0)
        d = np.log(pos_amp[:-1][good] / pos_amp[1:][good])
        deltas.extend(d[np.isfinite(d) & (d > 0)].tolist())

    # Negative troughs.
    neg_amp = np.abs(xa[neg_peaks])
    if len(neg_amp) >= 2:
        good = (neg_amp[:-1] > 0) & (neg_amp[1:] > 0)
        d = np.log(neg_amp[:-1][good] / neg_amp[1:][good])
        deltas.extend(d[np.isfinite(d) & (d > 0)].tolist())

    if not deltas:
        return float("nan"), float("nan")
    delta = float(np.nanmedian(deltas))
    return delta, _safe_zeta_from_logdec(delta)


def fit_envelope_zeta(all_t: np.ndarray, all_abs: np.ndarray, freq_d_hz: float, initial_amp_cm: float) -> Tuple[float, float, float, float]:
    """
    Fit A(t)=A0 exp(-alpha t) and convert alpha to zeta using
    omega_n = sqrt(omega_d^2 + alpha^2), zeta = alpha / omega_n.
    """
    if len(all_t) < 3 or not np.isfinite(freq_d_hz) or freq_d_hz <= 0:
        return np.nan, np.nan, np.nan, np.nan

    all_t = np.asarray(all_t, dtype=float)
    all_abs = np.asarray(all_abs, dtype=float)
    min_amp = max(ENVELOPE_MIN_AMP_CM, ENVELOPE_MIN_AMP_FRAC * max(initial_amp_cm, 1.0))
    good = np.isfinite(all_t) & np.isfinite(all_abs) & (all_abs >= min_amp)
    if good.sum() < 3:
        return np.nan, np.nan, np.nan, np.nan

    tt = all_t[good]
    aa = all_abs[good]
    try:
        popt, _ = curve_fit(
            exp_envelope,
            tt,
            aa,
            p0=[aa[0], 0.5],
            bounds=([0.0, 0.0], [np.inf, 10.0]),
            maxfev=10000,
        )
        A0, alpha = [float(v) for v in popt]
        omega_d = 2 * math.pi * freq_d_hz
        omega_n = math.sqrt(omega_d ** 2 + alpha ** 2)
        zeta = alpha / omega_n if omega_n > 0 else np.nan
        freq_n_hz = omega_n / (2 * math.pi)
        return zeta, alpha, freq_n_hz, A0
    except Exception:
        return np.nan, np.nan, np.nan, np.nan


def fit_open_circuit_kemf(trim: TrimResult) -> Tuple[float, float, int, float, float]:
    """Fit |V_gen| = K_emf |v| during the main decay phase."""
    t = trim.t
    x = trim.x_smooth_cm
    v = compute_velocity_mps(t, x)

    release_t = float(t[trim.release_idx])
    end_t = float(t[trim.settle_idx])
    mask = (t >= release_t) & (t <= end_t)
    if mask.sum() < 10 or not np.isfinite(trim.vgen_inst_V).any():
        return np.nan, np.nan, 0, np.nan, np.nan

    v_abs = np.abs(v[mask])
    vg_abs = np.abs(trim.vgen_inst_V[mask])
    v_peak = float(np.nanmax(v_abs)) if len(v_abs) else np.nan
    vg_peak = float(np.nanmax(vg_abs)) if len(vg_abs) else np.nan
    if not np.isfinite(v_peak) or v_peak <= 0:
        return np.nan, np.nan, 0, v_peak, vg_peak

    speed_thresh = max(KEMF_MIN_SPEED_MPS, KEMF_SPEED_FRAC_OF_PEAK * v_peak)
    fast = v_abs >= speed_thresh
    slope, _, r2, n = fit_through_origin(v_abs[fast], vg_abs[fast])
    return slope, r2, n, v_peak, vg_peak


def extract_metrics(trim: TrimResult, file_path: Path, amplitude_folder: str) -> RunMetrics:
    t = trim.t
    release_t = float(t[trim.release_idx])
    end_t = float(t[trim.settle_idx])
    start_t = float(t[trim.start_idx])

    mask = (t >= release_t) & (t <= end_t)
    ta = t[mask] - release_t
    xa = trim.x_rel_final_cm[mask]

    nominal_cm = parse_nominal_release_cm(amplitude_folder)
    achieved_pre = float(abs(trim.x_rel_pre_cm[trim.release_idx]))
    achieved_final = float(abs(trim.x_rel_final_cm[trim.release_idx]))
    zero_drift = float(trim.final_position_cm - trim.pre_position_cm)
    first_trough = float(abs(np.nanmin(xa))) if len(xa) else np.nan
    rebound_ratio = float(first_trough / achieved_final) if achieved_final > 0 else np.nan
    settling_time = max(0.0, end_t - release_t)

    pos_peaks, neg_peaks, all_t, all_abs = detect_extrema_for_decay(ta, xa, achieved_final)
    fd = estimate_frequency_from_extrema(all_t)
    log_dec, zeta_log = estimate_logdec_zeta(ta, xa, pos_peaks, neg_peaks)
    zeta_env, alpha, fn_env, A0_env = fit_envelope_zeta(all_t, all_abs, fd, achieved_final)

    if np.isfinite(zeta_env):
        zeta_best = zeta_env
        fn = fn_env
    else:
        zeta_best = zeta_log
        if np.isfinite(fd) and np.isfinite(zeta_best) and zeta_best < 1:
            fn = fd / math.sqrt(max(1e-12, 1.0 - zeta_best ** 2))
        else:
            fn = np.nan

    if np.isfinite(zeta_best) and np.isfinite(fn):
        c_total = 2.0 * M_CARRIAGE_KG * zeta_best * (2 * math.pi * fn)
    else:
        c_total = np.nan

    kemf, kemf_r2, kemf_n, v_peak, vg_peak = fit_open_circuit_kemf(trim)

    quality = "ok"
    if len(all_t) < 3:
        quality = "few_extrema"
    elif len(all_t) < 4:
        quality = "marginal_few_extrema"
    elif not np.isfinite(zeta_best):
        quality = "no_damping_fit"
    elif achieved_pre < 0.6 * nominal_cm and np.isfinite(nominal_cm):
        quality = "low_actual_release"

    return RunMetrics(
        file=file_path.name,
        amplitude_folder=amplitude_folder,
        nominal_release_cm=nominal_cm,
        release_t_s=release_t,
        start_t_s=start_t,
        end_t_s=end_t,
        analysis_duration_s=float(end_t - start_t),
        pre_position_cm=float(trim.pre_position_cm),
        final_position_cm=float(trim.final_position_cm),
        zero_drift_cm=zero_drift,
        achieved_release_cm_pre=achieved_pre,
        achieved_release_cm_final=achieved_final,
        first_trough_cm=first_trough,
        rebound_ratio=rebound_ratio,
        settling_time_s=settling_time,
        freq_d_hz=fd,
        freq_n_hz=fn,
        zeta_logdec=zeta_log,
        zeta_envelope=zeta_env,
        zeta_best=zeta_best,
        envelope_alpha_1_s=alpha,
        c_total_Ns_per_m=c_total,
        extrema_count=int(len(all_t)),
        kemf_Vs_per_m=kemf,
        kemf_fit_R2=kemf_r2,
        kemf_points=int(kemf_n),
        v_peak_mps=v_peak,
        vgen_peak_V=vg_peak,
        quality_flag=quality,
        extrema_times_s=all_t.tolist(),
        extrema_amps_cm=all_abs.tolist(),
    )


# =============================================================================
# Table helpers
# =============================================================================

def mean_std(series: pd.Series) -> Tuple[float, float, int]:
    s = pd.to_numeric(series, errors="coerce").dropna()
    n = int(len(s))
    if n == 0:
        return np.nan, np.nan, 0
    if n == 1:
        return float(s.iloc[0]), 0.0, 1
    return float(s.mean()), float(s.std(ddof=1)), n


def format_mean_std(mean: float, std: float, decimals: int) -> str:
    if not np.isfinite(mean):
        return ""
    if not np.isfinite(std) or abs(std) < 1e-12:
        return f"{mean:.{decimals}f}"
    return f"{mean:.{decimals}f} $\\pm$ {std:.{decimals}f}"


def build_summary_by_amplitude(run_df: pd.DataFrame) -> pd.DataFrame:
    rows = []
    ordered = sorted(run_df["amplitude_folder"].unique(), key=lambda x: parse_nominal_release_cm(x))
    for folder in ordered:
        sub = run_df[run_df["amplitude_folder"] == folder].copy()
        row = {
            "amplitude_folder": folder,
            "nominal_release_cm": parse_nominal_release_cm(folder),
            "runs": int(len(sub)),
        }
        metrics = [
            "achieved_release_cm_pre",
            "achieved_release_cm_final",
            "zero_drift_cm",
            "freq_d_hz",
            "freq_n_hz",
            "zeta_best",
            "c_total_Ns_per_m",
            "settling_time_s",
            "first_trough_cm",
            "rebound_ratio",
            "kemf_Vs_per_m",
            "v_peak_mps",
            "vgen_peak_V",
        ]
        for col in metrics:
            mu, sd, n = mean_std(sub[col])
            row[f"{col}_mean"] = mu
            row[f"{col}_std"] = sd
            row[f"{col}_n"] = n
        rows.append(row)
    return pd.DataFrame(rows)


def build_latex_summary(summary: pd.DataFrame) -> pd.DataFrame:
    rows = []
    for _, r in summary.iterrows():
        rows.append({
            "Nominal release": f"{r['nominal_release_cm']:.0f} cm",
            "Runs": int(r["runs"]),
            "Actual release [cm]": format_mean_std(r["achieved_release_cm_pre_mean"], r["achieved_release_cm_pre_std"], 2),
            "$f_d$ [Hz]": format_mean_std(r["freq_d_hz_mean"], r["freq_d_hz_std"], 3),
            "$f_n$ [Hz]": format_mean_std(r["freq_n_hz_mean"], r["freq_n_hz_std"], 3),
            "$\\zeta$ [-]": format_mean_std(r["zeta_best_mean"], r["zeta_best_std"], 4),
            "$c_\\mathrm{oc}$ [N s m$^{-1}$]": format_mean_std(r["c_total_Ns_per_m_mean"], r["c_total_Ns_per_m_std"], 2),
            "$K_\\mathrm{emf}$ [V s m$^{-1}$]": format_mean_std(r["kemf_Vs_per_m_mean"], r["kemf_Vs_per_m_std"], 2),
        })
    return pd.DataFrame(rows)



# =============================================================================
# Cycle-resolved Coulomb + viscous decomposition
# =============================================================================

def _safe_quality_for_cycle_fit(flag: str) -> bool:
    """Return True for runs suitable for cycle-resolved damping extraction."""
    bad = {"few_extrema", "marginal_few_extrema", "no_damping_fit"}
    return str(flag) not in bad


def build_cycle_resolved_pairs(
    results: Dict[str, List[Tuple[Path, TrimResult, RunMetrics]]],
    marginal_groups: set,
) -> pd.DataFrame:
    """Build one damping data point per same-sign extrema pair.

    For an alternating extrema sequence, extrema k and k+2 have the same sign
    and are separated by one full damped period.  Their logarithmic decrement
    gives a local equivalent viscous damping coefficient.  The representative
    oscillation amplitude for that interval is stored using three definitions:
    geometric, arithmetic, and harmonic mean.  The geometric mean is used as
    the primary estimate because it is the natural midpoint for a logarithmic
    decay.
    """
    rows = []

    for folder, items in results.items():
        if folder in marginal_groups:
            continue
        for _, _, m in items:
            if not _safe_quality_for_cycle_fit(m.quality_flag):
                continue
            ext_t = np.asarray(m.extrema_times_s, dtype=float)
            ext_a_cm = np.asarray(m.extrema_amps_cm, dtype=float)
            if len(ext_t) < 3 or len(ext_a_cm) < 3:
                continue

            # Exclude extrema near the noise floor.  Use the final-reference
            # release amplitude because the extrema amplitudes are measured
            # relative to the post-decay rest estimate.
            min_amp_cm = max(
                ENVELOPE_MIN_AMP_CM,
                ENVELOPE_MIN_AMP_FRAC * max(float(m.achieved_release_cm_final), 1.0),
            )

            for k in range(len(ext_a_cm) - 2):
                A1_cm = float(ext_a_cm[k])
                A2_cm = float(ext_a_cm[k + 2])
                t1 = float(ext_t[k])
                t2 = float(ext_t[k + 2])

                if not (np.isfinite(A1_cm) and np.isfinite(A2_cm) and np.isfinite(t1) and np.isfinite(t2)):
                    continue
                if A1_cm <= min_amp_cm or A2_cm <= min_amp_cm:
                    continue
                if A2_cm >= A1_cm:
                    # A same-sign peak that grows is normally a noise/trim artefact,
                    # not a valid decay decrement.
                    continue

                Td = t2 - t1
                if not np.isfinite(Td) or Td <= 0:
                    continue

                delta = math.log(A1_cm / A2_cm)
                zeta = _safe_zeta_from_logdec(delta)
                if not np.isfinite(zeta) or zeta <= 0 or zeta >= 0.8:
                    continue

                fd_hz = 1.0 / Td
                fn_hz = fd_hz / math.sqrt(max(1e-12, 1.0 - zeta ** 2))
                omega_n = 2.0 * math.pi * fn_hz
                c_eq = 2.0 * M_CARRIAGE_KG * zeta * omega_n

                X_geo_cm = math.sqrt(A1_cm * A2_cm)
                X_arith_cm = 0.5 * (A1_cm + A2_cm)
                X_harm_cm = 2.0 * A1_cm * A2_cm / (A1_cm + A2_cm)

                rows.append({
                    "file": m.file,
                    "amplitude_folder": folder,
                    "nominal_release_cm": m.nominal_release_cm,
                    "quality_flag": m.quality_flag,
                    "pair_index": k,
                    "t1_s": t1,
                    "t2_s": t2,
                    "A1_cm": A1_cm,
                    "A2_cm": A2_cm,
                    "X_geometric_cm": X_geo_cm,
                    "X_arithmetic_cm": X_arith_cm,
                    "X_harmonic_cm": X_harm_cm,
                    "delta_logdec": delta,
                    "zeta_pair": zeta,
                    "freq_d_pair_hz": fd_hz,
                    "freq_n_pair_hz": fn_hz,
                    "omega_n_pair_rad_per_s": omega_n,
                    "c_eq_pair_Ns_per_m": c_eq,
                })

    return pd.DataFrame(rows)


def fit_cycle_resolved_decomposition(
    pair_df: pd.DataFrame,
    amplitude_method: str = "geometric",
) -> Optional[CycleResolvedFit]:
    """Fit c_eq = c_visc + F_c*4/(pi*omega*X) over peak-pair data."""
    if pair_df is None or pair_df.empty:
        return None

    method_to_col = {
        "geometric": "X_geometric_cm",
        "arithmetic": "X_arithmetic_cm",
        "harmonic": "X_harmonic_cm",
    }
    if amplitude_method not in method_to_col:
        raise ValueError(f"Unknown amplitude method: {amplitude_method}")

    X_cm = pd.to_numeric(pair_df[method_to_col[amplitude_method]], errors="coerce").to_numpy(dtype=float)
    omega = pd.to_numeric(pair_df["omega_n_pair_rad_per_s"], errors="coerce").to_numpy(dtype=float)
    c_eq = pd.to_numeric(pair_df["c_eq_pair_Ns_per_m"], errors="coerce").to_numpy(dtype=float)

    X_m = X_cm / 100.0
    predictor = 4.0 / (np.pi * omega * X_m)
    good = (
        np.isfinite(X_m) & np.isfinite(omega) & np.isfinite(c_eq) & np.isfinite(predictor)
        & (X_m > 0) & (omega > 0) & (c_eq > 0) & (predictor > 0)
    )
    if int(np.count_nonzero(good)) < 3:
        return None

    x = predictor[good]
    y = c_eq[good]
    X_used = X_m[good]

    res = linregress(x, y)
    Fc = float(res.slope)
    c_visc = float(res.intercept)
    Fc_std = float(res.stderr) if np.isfinite(res.stderr) else float("nan")
    c_visc_std = (
        float(res.intercept_stderr)
        if hasattr(res, "intercept_stderr") and np.isfinite(res.intercept_stderr)
        else float("nan")
    )
    yhat = c_visc + Fc * x
    residuals = y - yhat
    r2 = float(res.rvalue ** 2)
    n_runs = int(pair_df.loc[good, "file"].nunique()) if "file" in pair_df.columns else 0

    return CycleResolvedFit(
        amplitude_method=amplitude_method,
        c_visc_Ns_per_m=c_visc,
        c_visc_std_Ns_per_m=c_visc_std,
        F_c_N=Fc,
        F_c_std_N=Fc_std,
        n_points=int(np.count_nonzero(good)),
        n_runs=n_runs,
        r_squared=r2,
        residuals_Ns_per_m=residuals,
        X_used_m=X_used,
        c_used_Ns_per_m=y,
        predictor_used_s_per_m=x,
    )


def build_cycle_resolved_fit_table(pair_df: pd.DataFrame) -> pd.DataFrame:
    """Return sensitivity table for geometric/arithmetic/harmonic amplitude definitions."""
    rows = []
    for method in ["geometric", "arithmetic", "harmonic"]:
        fit = fit_cycle_resolved_decomposition(pair_df, method)
        if fit is None:
            rows.append({
                "amplitude_method": method,
                "n_pairs": 0,
                "n_runs": 0,
                "c_visc_Ns_per_m": np.nan,
                "c_visc_std_Ns_per_m": np.nan,
                "F_c_N": np.nan,
                "F_c_std_N": np.nan,
                "R2": np.nan,
            })
        else:
            rows.append({
                "amplitude_method": method,
                "n_pairs": fit.n_points,
                "n_runs": fit.n_runs,
                "c_visc_Ns_per_m": fit.c_visc_Ns_per_m,
                "c_visc_std_Ns_per_m": fit.c_visc_std_Ns_per_m,
                "F_c_N": fit.F_c_N,
                "F_c_std_N": fit.F_c_std_N,
                "R2": fit.r_squared,
            })
    return pd.DataFrame(rows)


def build_latex_cycle_fit_table(cycle_table: pd.DataFrame) -> pd.DataFrame:
    """Format cycle-resolved sensitivity table for LaTeX export."""
    rows = []
    for _, r in cycle_table.iterrows():
        rows.append({
            "Amplitude definition": str(r["amplitude_method"]).capitalize(),
            "Peak pairs": int(r["n_pairs"]) if np.isfinite(r["n_pairs"]) else "",
            "Runs": int(r["n_runs"]) if np.isfinite(r["n_runs"]) else "",
            "$c_\\mathrm{visc}$ [N s m$^{-1}$]": format_mean_std(
                r["c_visc_Ns_per_m"], r["c_visc_std_Ns_per_m"], 2
            ),
            "$F_c$ [N]": format_mean_std(r["F_c_N"], r["F_c_std_N"], 2),
            "$R^2$": f"{r['R2']:.3f}" if np.isfinite(r["R2"]) else "",
        })
    return pd.DataFrame(rows)

# =============================================================================
# Plotting
# =============================================================================

def plot_decay_traces(results: Dict[str, List[Tuple[Path, TrimResult, RunMetrics]]], out_path: Path) -> None:
    folders = sorted(results.keys(), key=parse_nominal_release_cm)
    fig, axes = plt.subplots(len(folders), 1, figsize=(9.2, 2.1 * len(folders)), sharex=True, constrained_layout=True)
    if len(folders) == 1:
        axes = [axes]
    fig.suptitle("Open-circuit free-decay traces at different release amplitudes", fontweight="bold", fontsize=14)

    for ax, folder in zip(axes, folders):
        color = AMPLITUDE_COLORS.get(folder, None)
        traces = []
        t_ends = []
        for _, trim, m in results[folder]:
            tt = trim.t[trim.start_idx:trim.settle_idx + 1] - trim.t[trim.release_idx]
            yy = trim.x_rel_final_cm[trim.start_idx:trim.settle_idx + 1]
            ax.plot(tt, yy, color=color, alpha=0.35, lw=1.0)
            traces.append((tt, yy))
            t_ends.append(float(tt[-1]))

        if traces:
            grid_start = max(float(tt[0]) for tt, _ in traces)
            grid_end = min(float(tt[-1]) for tt, _ in traces)
            if grid_end > grid_start:
                grid = np.linspace(grid_start, grid_end, 400)
                interp = []
                for tt, yy in traces:
                    vals = np.interp(grid, tt, yy)
                    interp.append(vals)
                arr = np.vstack(interp)
                mean = np.nanmean(arr, axis=0)
                ax.plot(grid, mean, color=color, lw=2.3, label="mean")

        ax.axvline(0, color="k", ls="--", lw=0.8, alpha=0.6)
        ax.axhline(0, color="0.4", lw=0.7)
        ax.set_ylabel("Δx [cm]")
        ax.set_title(f"{folder} nominal release", loc="left", fontsize=11)
        ax.legend(loc="upper right")

    axes[-1].set_xlabel("Time from release [s]")
    fig.savefig(out_path)
    plt.close(fig)
    print(f"  → {out_path.name}")


def _errorbar_split_reliable(
    ax,
    summary: pd.DataFrame,
    marginal_groups: set,
    y_mean_col: str,
    y_std_col: str,
    label: str,
    marker: str = "o",
    color: Optional[str] = None,
):
    """Plot the summary column split into reliable (filled) vs marginal (open) markers.

    Marginal groups are still drawn so the dataset coverage is visible, but
    they are visually downweighted (open marker, lower alpha) so a reader is
    not misled into reading them as part of the trend.
    """
    x = summary["achieved_release_cm_pre_mean"].to_numpy(dtype=float)
    xerr = summary["achieved_release_cm_pre_std"].to_numpy(dtype=float)
    y = summary[y_mean_col].to_numpy(dtype=float)
    yerr = summary[y_std_col].to_numpy(dtype=float)
    rel_mask = reliable_summary_mask(summary, marginal_groups)
    good = np.isfinite(x) & np.isfinite(y)

    rel = good & rel_mask
    marg = good & ~rel_mask

    if np.any(rel):
        ax.errorbar(
            x[rel], y[rel], xerr=xerr[rel], yerr=yerr[rel],
            fmt=marker, capsize=3, color=color, label=label,
        )
    if np.any(marg):
        ax.errorbar(
            x[marg], y[marg], xerr=xerr[marg], yerr=yerr[marg],
            fmt=marker, mfc="white", capsize=3, color=color, alpha=0.7,
            label=f"{label} (marginal)",
        )
    return x[rel], y[rel]


def classify_marginal_groups(
    run_df: pd.DataFrame, summary: pd.DataFrame, marginal_flag: str = "marginal_few_extrema"
) -> set:
    """Identify amplitude groups whose mean f_n / zeta values are unreliable.

    A group is treated as marginal when at least half of its runs carry the
    ``marginal_few_extrema`` quality flag.  These groups are kept in the
    plots for completeness but excluded from the regression and from the
    Coulomb-viscous decomposition, because their f_n estimates rest on too
    few oscillation cycles to be physically meaningful.
    """
    if "quality_flag" not in run_df.columns:
        return set()
    marginal: set = set()
    for folder, group in run_df.groupby("amplitude_folder"):
        n_total = len(group)
        n_marg = int((group["quality_flag"] == marginal_flag).sum())
        if n_total > 0 and n_marg >= 0.5 * n_total:
            marginal.add(folder)
    return marginal


def reliable_summary_mask(summary: pd.DataFrame, marginal_groups: set) -> np.ndarray:
    """Boolean mask selecting summary rows that are NOT in marginal_groups."""
    return ~summary["amplitude_folder"].isin(marginal_groups).to_numpy()


@dataclass
class CoulombViscousFit:
    """Result of the linear-in-1/X fit c_total = c_visc + 4*F_c / (pi*omega*X)."""

    c_visc_Ns_per_m: float
    c_visc_std_Ns_per_m: float
    F_c_N: float
    F_c_std_N: float
    omega_used_rad_per_s: float
    n_points: int
    r_squared: float
    residuals_Ns_per_m: np.ndarray
    X_used_m: np.ndarray
    c_used_Ns_per_m: np.ndarray


@dataclass
class CycleResolvedFit:
    """Cycle-resolved Coulomb + viscous fit using same-sign extrema pairs.

    The fitted model is

        c_eq,i = c_visc + F_c * 4/(pi*omega_i*X_i)

    where each data point is one same-sign peak pair from one decay run.
    This avoids assigning an envelope-averaged damping value to the initial
    release amplitude.
    """

    amplitude_method: str
    c_visc_Ns_per_m: float
    c_visc_std_Ns_per_m: float
    F_c_N: float
    F_c_std_N: float
    n_points: int
    n_runs: int
    r_squared: float
    residuals_Ns_per_m: np.ndarray
    X_used_m: np.ndarray
    c_used_Ns_per_m: np.ndarray
    predictor_used_s_per_m: np.ndarray


def fit_coulomb_viscous_decomposition(
    summary: pd.DataFrame, marginal_groups: set
) -> Optional[CoulombViscousFit]:
    """Fit ``c_total(X) = c_visc + (4*F_c) / (pi*omega*X)`` over the reliable groups.

    The fit uses the achieved release amplitude X (in metres) as the kinematic
    proxy for the oscillation amplitude, and the mean fitted natural angular
    frequency from the reliable groups as a single representative omega.  This
    is the standard equivalent-viscous-damping decomposition for a Coulomb
    plus linear-viscous mechanical loss; the linearity of c_total in 1/X is
    the diagnostic signature of a Coulomb component.

    Returns None if fewer than two reliable amplitude groups are available.
    """
    mask = reliable_summary_mask(summary, marginal_groups)
    if int(np.count_nonzero(mask)) < 2:
        return None

    X_cm = summary.loc[mask, "achieved_release_cm_pre_mean"].to_numpy(dtype=float)
    c_total = summary.loc[mask, "c_total_Ns_per_m_mean"].to_numpy(dtype=float)
    fn_hz = summary.loc[mask, "freq_n_hz_mean"].to_numpy(dtype=float)

    finite = np.isfinite(X_cm) & np.isfinite(c_total) & np.isfinite(fn_hz) & (X_cm > 0)
    if int(np.count_nonzero(finite)) < 2:
        return None

    X_m = X_cm[finite] / 100.0
    c = c_total[finite]
    omega = float(2.0 * np.pi * np.nanmean(fn_hz[finite]))
    if not np.isfinite(omega) or omega <= 0:
        return None

    inv_X = 1.0 / X_m
    # Linear regression: c = a + b * inv_X with a = c_visc, b = 4*F_c/(pi*omega).
    res = linregress(inv_X, c)
    slope = float(res.slope)
    intercept = float(res.intercept)
    slope_se = float(res.stderr) if np.isfinite(res.stderr) else float("nan")
    inter_se = float(res.intercept_stderr) if hasattr(res, "intercept_stderr") and np.isfinite(res.intercept_stderr) else float("nan")
    r2 = float(res.rvalue ** 2)

    F_c = slope * np.pi * omega / 4.0
    F_c_std = slope_se * np.pi * omega / 4.0 if np.isfinite(slope_se) else float("nan")
    c_visc = intercept
    c_visc_std = inter_se

    fit_curve = intercept + slope * inv_X
    residuals = c - fit_curve

    return CoulombViscousFit(
        c_visc_Ns_per_m=c_visc,
        c_visc_std_Ns_per_m=c_visc_std,
        F_c_N=F_c,
        F_c_std_N=F_c_std,
        omega_used_rad_per_s=omega,
        n_points=int(np.count_nonzero(finite)),
        r_squared=r2,
        residuals_Ns_per_m=residuals,
        X_used_m=X_m,
        c_used_Ns_per_m=c,
    )


def plot_summary_vs_amplitude(summary: pd.DataFrame, out_path: Path, marginal_groups: set) -> None:
    fig, axes = plt.subplots(2, 2, figsize=(11, 8), constrained_layout=True)
    fig.suptitle("Multi-amplitude open-circuit decay summary", fontweight="bold", fontsize=14)

    # Actual release vs nominal.
    ax = axes[0, 0]
    nom = summary["nominal_release_cm"].to_numpy(dtype=float)
    act = summary["achieved_release_cm_pre_mean"].to_numpy(dtype=float)
    act_std = summary["achieved_release_cm_pre_std"].to_numpy(dtype=float)
    rel_mask = reliable_summary_mask(summary, marginal_groups)
    if np.any(rel_mask):
        ax.errorbar(nom[rel_mask], act[rel_mask], yerr=act_std[rel_mask],
                    fmt="o", capsize=3, label="reliable")
    if np.any(~rel_mask):
        ax.errorbar(nom[~rel_mask], act[~rel_mask], yerr=act_std[~rel_mask],
                    fmt="o", mfc="white", capsize=3, alpha=0.7, label="marginal")
    lim = [0, max(np.nanmax(nom), np.nanmax(act)) * 1.08]
    ax.plot(lim, lim, "k--", lw=1.0, alpha=0.6, label="1:1")
    ax.set_xlim(lim)
    ax.set_ylim(lim)
    ax.set_xlabel("Nominal release [cm]")
    ax.set_ylabel("Achieved release [cm]")
    ax.set_title("Release repeatability")
    ax.legend()

    # Frequency vs amplitude. Regression line fit ONLY to reliable groups.
    ax = axes[0, 1]
    _errorbar_split_reliable(ax, summary, marginal_groups, "freq_d_hz_mean", "freq_d_hz_std",
                             label="$f_d$", marker="o", color="C0")
    x_rel, y_rel = _errorbar_split_reliable(ax, summary, marginal_groups, "freq_n_hz_mean", "freq_n_hz_std",
                                            label="$f_n$", marker="s", color="C1")
    if len(x_rel) >= 2:
        slope, intercept, r, pval, _ = linregress(x_rel, y_rel)
        xx = np.linspace(np.nanmin(x_rel), np.nanmax(x_rel), 100)
        ax.plot(xx, intercept + slope * xx, "k--", lw=1.2, alpha=0.7,
                label=(f"$f_n$ fit (reliable only)\n"
                       f"slope={slope:.4f} Hz/cm, $R^2$={r*r:.3f}, $p$={pval:.3g}"))
    ax.set_xlabel("Achieved release [cm]")
    ax.set_ylabel("Frequency [Hz]")
    ax.set_title("Amplitude-dependent frequency")
    ax.legend()

    # Damping ratio vs amplitude.
    ax = axes[1, 0]
    _errorbar_split_reliable(ax, summary, marginal_groups, "zeta_best_mean", "zeta_best_std",
                             label="$\\zeta$", color="C0")
    ax.set_xlabel("Achieved release [cm]")
    ax.set_ylabel("Damping ratio [-]")
    ax.set_title("Open-circuit damping ratio")
    ax.legend()

    # K_emf cross-check.
    ax = axes[1, 1]
    _errorbar_split_reliable(ax, summary, marginal_groups, "kemf_Vs_per_m_mean", "kemf_Vs_per_m_std",
                             label="$K_\\mathrm{emf}$", color="C0")
    ax.set_xlabel("Achieved release [cm]")
    ax.set_ylabel("$K_\\mathrm{emf}$ [V s m$^{-1}$]")
    ax.set_title("Open-circuit voltage-speed diagnostic")
    ax.legend()

    fig.savefig(out_path)
    plt.close(fig)
    print(f"  → {out_path.name}")


def plot_representative_envelope_fits(results: Dict[str, List[Tuple[Path, TrimResult, RunMetrics]]], out_path: Path) -> None:
    folders = sorted(results.keys(), key=parse_nominal_release_cm)
    ncols = 2
    nrows = int(math.ceil(len(folders) / ncols))
    fig, axes = plt.subplots(nrows, ncols, figsize=(11, 3.4 * nrows), constrained_layout=True)
    axes_flat = np.atleast_1d(axes).ravel()
    fig.suptitle("Representative exponential envelope fits", fontweight="bold", fontsize=14)

    for ax, folder in zip(axes_flat, folders):
        color = AMPLITUDE_COLORS.get(folder, None)
        # Choose the run whose achieved release is closest to the group mean.
        runs = results[folder]
        mean_release = np.nanmean([m.achieved_release_cm_pre for _, _, m in runs])
        best = min(runs, key=lambda item: abs(item[2].achieved_release_cm_pre - mean_release))
        _, trim, m = best

        tt = trim.t[trim.start_idx:trim.settle_idx + 1] - trim.t[trim.release_idx]
        yy = trim.x_rel_final_cm[trim.start_idx:trim.settle_idx + 1]
        ax.plot(tt, yy, color=color, lw=1.2, label="decay signal")
        ax.axhline(0, color="0.4", lw=0.7)
        ax.axvline(0, color="k", ls="--", lw=0.8, alpha=0.6)

        if np.isfinite(m.envelope_alpha_1_s) and m.extrema_times_s and m.extrema_amps_cm:
            ext_t = np.array(m.extrema_times_s)
            ext_a = np.array(m.extrema_amps_cm)
            ax.scatter(ext_t, ext_a, s=16, color="k", zorder=4, label="|extrema|")
            ax.scatter(ext_t, -ext_a, s=16, color="k", zorder=4)
            tfit = np.linspace(0, max(0.1, np.nanmax(ext_t)), 200)
            A0 = ext_a[0]
            env = exp_envelope(tfit, A0, m.envelope_alpha_1_s)
            ax.plot(tfit, env, "k--", lw=1.2, label="envelope fit")
            ax.plot(tfit, -env, "k--", lw=1.2)

        ax.set_title(f"{folder}: $f_n$={m.freq_n_hz:.3f} Hz, $\\zeta$={m.zeta_best:.4f}", fontsize=11)
        ax.set_xlabel("Time from release [s]")
        ax.set_ylabel("Δx [cm]")
        ax.legend(fontsize=8)

    for ax in axes_flat[len(folders):]:
        ax.axis("off")

    fig.savefig(out_path)
    plt.close(fig)
    print(f"  → {out_path.name}")


def plot_voltage_speed(results: Dict[str, List[Tuple[Path, TrimResult, RunMetrics]]], out_path: Path) -> None:
    folders = sorted(results.keys(), key=parse_nominal_release_cm)
    ncols = 2
    nrows = int(math.ceil(len(folders) / ncols))
    fig, axes = plt.subplots(nrows, ncols, figsize=(11, 3.4 * nrows), constrained_layout=True)
    axes_flat = np.atleast_1d(axes).ravel()
    fig.suptitle("Open-circuit voltage-speed fits", fontweight="bold", fontsize=14)

    for ax, folder in zip(axes_flat, folders):
        color = AMPLITUDE_COLORS.get(folder, None)
        all_v = []
        all_vg = []
        for _, trim, m in results[folder]:
            t = trim.t
            v = compute_velocity_mps(t, trim.x_smooth_cm)
            mask = (t >= t[trim.release_idx]) & (t <= t[trim.settle_idx])
            v_abs = np.abs(v[mask])
            vg_abs = np.abs(trim.vgen_inst_V[mask])
            if len(v_abs) == 0:
                continue
            v_peak = np.nanmax(v_abs)
            thresh = max(KEMF_MIN_SPEED_MPS, KEMF_SPEED_FRAC_OF_PEAK * v_peak)
            good = np.isfinite(v_abs) & np.isfinite(vg_abs) & (v_abs >= thresh)
            all_v.append(v_abs[good])
            all_vg.append(vg_abs[good])
            ax.scatter(v_abs[good], vg_abs[good], s=4, alpha=0.20, color=color, rasterized=True)

        if all_v:
            vcat = np.concatenate(all_v)
            vgcat = np.concatenate(all_vg)
            slope, _, r2, n = fit_through_origin(vcat, vgcat)
            if np.isfinite(slope):
                vline = np.linspace(0, np.nanmax(vcat) * 1.05, 100)
                ax.plot(vline, slope * vline, "k--", lw=1.5,
                        label=f"K = {slope:.2f} V·s/m\n$R^2_0$ = {r2:.3f}, n = {n}")
                ax.legend(fontsize=8)

        ax.set_title(folder)
        ax.set_xlabel("|velocity| [m/s]")
        ax.set_ylabel("|open-circuit $V_\\mathrm{gen}$| [V]")
        ax.set_xlim(left=0)
        ax.set_ylim(bottom=0)

    for ax in axes_flat[len(folders):]:
        ax.axis("off")

    fig.savefig(out_path)
    plt.close(fig)
    print(f"  → {out_path.name}")


def plot_zero_drift(run_df: pd.DataFrame, out_path: Path) -> None:
    fig, ax = plt.subplots(figsize=(8.5, 4.8), constrained_layout=True)
    folders = sorted(run_df["amplitude_folder"].unique(), key=parse_nominal_release_cm)
    data = [run_df.loc[run_df["amplitude_folder"] == f, "zero_drift_cm"].dropna().to_numpy() for f in folders]
    ax.axhline(0, color="k", lw=0.8, alpha=0.7)
    ax.boxplot(data, labels=folders, showmeans=True)
    ax.set_xlabel("Nominal release group")
    ax.set_ylabel("Final - initial rest estimate [cm]")
    ax.set_title("Translation zero-drift diagnostic", fontweight="bold")
    fig.savefig(out_path)
    plt.close(fig)
    print(f"  → {out_path.name}")


def plot_coulomb_viscous_decomposition(
    summary: pd.DataFrame, marginal_groups: set, fit: Optional[CoulombViscousFit], out_path: Path
) -> None:
    """Plot the Coulomb-plus-viscous decomposition of the open-circuit damping.

    The equivalent viscous damping coefficient c_eq for a system with both
    a linear viscous term c_visc and a Coulomb friction term F_c is

        c_eq(X) = c_visc + (4 F_c) / (pi * omega * X)

    where X is the oscillation amplitude.  A linear-in-1/X relationship in
    the measured c_total is therefore a direct diagnostic of a Coulomb
    component, and the slope and intercept of that line yield F_c and c_visc
    respectively.  The fit shown here uses only the reliable amplitude groups
    (filled circles); marginal groups are plotted (open circles) but were
    not used in the fit.
    """
    fig, axes = plt.subplots(1, 2, figsize=(11, 4.5), constrained_layout=True)
    fig.suptitle("Open-circuit damping: Coulomb + viscous decomposition",
                 fontweight="bold", fontsize=13)

    # Left: c_total vs achieved release amplitude.
    axA = axes[0]
    X_cm = summary["achieved_release_cm_pre_mean"].to_numpy(dtype=float)
    c = summary["c_total_Ns_per_m_mean"].to_numpy(dtype=float)
    cerr = summary["c_total_Ns_per_m_std"].to_numpy(dtype=float)
    rel_mask = reliable_summary_mask(summary, marginal_groups)

    if np.any(rel_mask):
        axA.errorbar(X_cm[rel_mask], c[rel_mask], yerr=cerr[rel_mask],
                     fmt="o", capsize=3, color="C0", label="reliable")
    if np.any(~rel_mask):
        axA.errorbar(X_cm[~rel_mask], c[~rel_mask], yerr=cerr[~rel_mask],
                     fmt="o", mfc="white", capsize=3, color="C0", alpha=0.7,
                     label="marginal")

    if fit is not None and fit.n_points >= 2:
        # Curve the model out across the achieved-amplitude range.
        X_dense_m = np.linspace(np.min(fit.X_used_m) * 0.9, np.max(fit.X_used_m) * 1.05, 200)
        c_model = fit.c_visc_Ns_per_m + (4.0 * fit.F_c_N) / (np.pi * fit.omega_used_rad_per_s * X_dense_m)
        axA.plot(X_dense_m * 100.0, c_model, "k--", lw=1.4,
                 label=(f"$c_\\mathrm{{visc}}+4F_c/(\\pi\\omega X)$\n"
                        f"$c_\\mathrm{{visc}}={fit.c_visc_Ns_per_m:.2f}\\pm{fit.c_visc_std_Ns_per_m:.2f}$ "
                        f"N s m$^{{-1}}$\n"
                        f"$F_c={fit.F_c_N:.2f}\\pm{fit.F_c_std_N:.2f}$ N"
                        f" ($R^2={fit.r_squared:.3f}$)"))
        # Asymptote: c_visc.
        axA.axhline(fit.c_visc_Ns_per_m, color="k", ls=":", lw=0.9, alpha=0.6)

    axA.set_xlabel("Achieved release amplitude X [cm]")
    axA.set_ylabel("Equivalent viscous damping $c_\\mathrm{tot}$ [N s m$^{-1}$]")
    axA.set_title("$c_\\mathrm{tot}$ vs amplitude")
    axA.legend(loc="upper right", fontsize=8)

    # Right: c_total vs 1/X (the linearisation that defines the fit).
    axB = axes[1]
    inv_X = 1.0 / (X_cm / 100.0)
    if np.any(rel_mask):
        axB.errorbar(inv_X[rel_mask], c[rel_mask], yerr=cerr[rel_mask],
                     fmt="o", capsize=3, color="C0", label="reliable")
    if np.any(~rel_mask):
        axB.errorbar(inv_X[~rel_mask], c[~rel_mask], yerr=cerr[~rel_mask],
                     fmt="o", mfc="white", capsize=3, color="C0", alpha=0.7,
                     label="marginal")

    if fit is not None and fit.n_points >= 2:
        slope = (4.0 * fit.F_c_N) / (np.pi * fit.omega_used_rad_per_s)
        x_inv = np.linspace(np.min(1.0 / fit.X_used_m) * 0.9,
                            np.max(1.0 / fit.X_used_m) * 1.05, 200)
        axB.plot(x_inv, fit.c_visc_Ns_per_m + slope * x_inv, "k--", lw=1.4,
                 label=f"linear fit ($R^2={fit.r_squared:.3f}$)")

    axB.set_xlabel("1 / X [m$^{-1}$]")
    axB.set_ylabel("$c_\\mathrm{tot}$ [N s m$^{-1}$]")
    axB.set_title("$c_\\mathrm{tot}$ vs $1/X$ (Coulomb-signature linearisation)")
    axB.legend(loc="upper left", fontsize=8)

    fig.savefig(out_path)
    plt.close(fig)
    print(f"  → {out_path.name}")




def plot_cycle_resolved_coulomb_fit(
    pair_df: pd.DataFrame,
    primary_fit: Optional[CycleResolvedFit],
    out_path: Path,
    amplitude_method: str = "geometric",
) -> None:
    """Plot the cycle-resolved Coulomb + viscous decomposition."""
    fig, axes = plt.subplots(1, 2, figsize=(11, 4.5), constrained_layout=True)
    fig.suptitle("Cycle-resolved open-circuit damping decomposition", fontweight="bold", fontsize=13)

    axA, axB = axes
    if pair_df is None or pair_df.empty:
        for ax in axes:
            ax.text(0.5, 0.5, "No valid cycle-resolved peak pairs", ha="center", va="center")
            ax.axis("off")
        fig.savefig(out_path)
        plt.close(fig)
        print(f"  → {out_path.name}")
        return

    method_to_col = {
        "geometric": "X_geometric_cm",
        "arithmetic": "X_arithmetic_cm",
        "harmonic": "X_harmonic_cm",
    }
    x_col = method_to_col.get(amplitude_method, "X_geometric_cm")
    folders = sorted(pair_df["amplitude_folder"].dropna().unique(), key=parse_nominal_release_cm)

    for folder in folders:
        sub = pair_df[pair_df["amplitude_folder"] == folder]
        color = AMPLITUDE_COLORS.get(folder, None)
        X_cm = sub[x_col].to_numpy(dtype=float)
        c_eq = sub["c_eq_pair_Ns_per_m"].to_numpy(dtype=float)
        omega = sub["omega_n_pair_rad_per_s"].to_numpy(dtype=float)
        predictor = 4.0 / (np.pi * omega * (X_cm / 100.0))
        good = np.isfinite(X_cm) & np.isfinite(c_eq) & np.isfinite(predictor)
        axA.scatter(X_cm[good], c_eq[good], s=20, alpha=0.65, color=color, label=folder)
        axB.scatter(predictor[good], c_eq[good], s=20, alpha=0.65, color=color, label=folder)

    if primary_fit is not None and primary_fit.n_points >= 3:
        X_dense = np.linspace(np.nanmin(primary_fit.X_used_m) * 0.9,
                              np.nanmax(primary_fit.X_used_m) * 1.05, 200)
        # Use the median omega for the visual curve in c-vs-X space only.
        omega_med = float(np.nanmedian(pair_df["omega_n_pair_rad_per_s"].to_numpy(dtype=float)))
        c_curve = primary_fit.c_visc_Ns_per_m + primary_fit.F_c_N * 4.0 / (np.pi * omega_med * X_dense)
        axA.plot(X_dense * 100.0, c_curve, "k--", lw=1.4,
                 label=(f"fit using {amplitude_method} X\n"
                        f"$c_\\mathrm{{visc}}={primary_fit.c_visc_Ns_per_m:.2f}$ N s m$^{{-1}}$\n"
                        f"$F_c={primary_fit.F_c_N:.2f}$ N, $R^2={primary_fit.r_squared:.3f}$"))
        axA.axhline(primary_fit.c_visc_Ns_per_m, color="k", ls=":", lw=0.9, alpha=0.6)

        x_dense = np.linspace(np.nanmin(primary_fit.predictor_used_s_per_m) * 0.9,
                              np.nanmax(primary_fit.predictor_used_s_per_m) * 1.05, 200)
        axB.plot(x_dense, primary_fit.c_visc_Ns_per_m + primary_fit.F_c_N * x_dense,
                 "k--", lw=1.4, label=f"linear fit ($R^2={primary_fit.r_squared:.3f}$)")

    axA.set_xlabel(f"Same-sign peak-pair amplitude X [{amplitude_method}, cm]")
    axA.set_ylabel("Equivalent damping $c_\\mathrm{eq}$ [N s m$^{-1}$]")
    axA.set_title("Cycle-resolved $c_\\mathrm{eq}$ vs amplitude")
    axA.legend(fontsize=8)

    axB.set_xlabel("$4/(\\pi\\omega X)$ [s m$^{-1}$]")
    axB.set_ylabel("Equivalent damping $c_\\mathrm{eq}$ [N s m$^{-1}$]")
    axB.set_title("Linearised Coulomb + viscous fit")
    axB.legend(fontsize=8)

    fig.savefig(out_path)
    plt.close(fig)
    print(f"  → {out_path.name}")


# =============================================================================
# Notes and fitting diagnostics
# =============================================================================

def linear_fit_text(x: np.ndarray, y: np.ndarray, x_name: str, y_name: str, y_unit: str) -> str:
    good = np.isfinite(x) & np.isfinite(y)
    if good.sum() < 2:
        return f"No reliable linear fit for {y_name}; fewer than two valid amplitude groups."
    slope, intercept, r, p, stderr = linregress(x[good], y[good])
    return (
        f"Linear fit {y_name} versus {x_name}: {y_name} = {intercept:.5g} + "
        f"{slope:.5g}*{x_name}; slope = {slope:.5g} {y_unit}/cm, "
        f"R^2 = {r*r:.3f}, p = {p:.3g}."
    )



# =============================================================================
# Main entry point
# =============================================================================

def discover_csvs(base_dir: Path) -> Dict[str, List[Path]]:
    out: Dict[str, List[Path]] = {}
    for folder in AMPLITUDE_FOLDERS_TO_INCLUDE:
        path = base_dir / folder
        if not path.exists():
            print(f"WARNING: amplitude folder not found: {path}")
            continue
        exclude = set(RUN_FILES_TO_EXCLUDE.get(folder, []))
        csvs = [p for p in sorted(path.glob("*.csv")) if p.name not in exclude]
        out[folder] = csvs
    return out


def main() -> None:
    global M_CARRIAGE_KG
    parser = argparse.ArgumentParser(description="Analyse multi-amplitude open-circuit free-decay experiments.")

    script_dir = Path(__file__).resolve().parent
    default_out_dir = script_dir / "output"

    parser.add_argument("--base-dir", type=str, default=None,
                        help="Root folder containing 5cm/10cm/... CSV subfolders.")
    parser.add_argument("--output-dir", type=str, default=None,
                        help="Output folder. Defaults to ./output next to this script.")
    parser.add_argument("--m-carriage", type=float, default=M_CARRIAGE_KG,
                        help="Moving carriage mass [kg] used for c_total. Default: 6.5 kg.")
    args = parser.parse_args()

    M_CARRIAGE_KG = float(args.m_carriage)

    project_dir = find_repository_root(script_dir)
    base_dir = Path(args.base_dir).expanduser() if args.base_dir else experimental_data_dir(script_dir, "multi_amplitude_free_decay")
    out_dir = Path(args.output_dir).expanduser() if args.output_dir else default_out_dir
    base_dir = base_dir.resolve()
    out_dir = out_dir.resolve()
    out_dir.mkdir(parents=True, exist_ok=True)

    sys.stdout = Logger(out_dir / "console_output_log.txt")

    print("MULTI-AMPLITUDE OPEN-CIRCUIT FREE-DECAY ANALYSIS")
    print("=" * 78)
    print(f"Script directory : {script_dir}")
    print(f"Project directory: {project_dir}")
    print(f"Data directory   : {base_dir}")
    print(f"Output directory : {out_dir}")
    print(f"Moving mass      : {M_CARRIAGE_KG:.3f} kg")
    print("Electrical state : OPEN CIRCUIT (CSV rload/mode/p_bypass ignored)")
    print("=" * 78 + "\n")

    csvs_by_amp = discover_csvs(base_dir)
    if not csvs_by_amp or all(len(v) == 0 for v in csvs_by_amp.values()):
        raise FileNotFoundError(f"No CSV files found under {base_dir}")

    all_results: Dict[str, List[Tuple[Path, TrimResult, RunMetrics]]] = {}
    metrics: List[RunMetrics] = []

    for folder, files in csvs_by_amp.items():
        print(f"Amplitude group {folder}: {len(files)} file(s)")
        all_results[folder] = []
        for fpath in files:
            try:
                df = pd.read_csv(fpath)
                trim = detect_trim_window(df)
                m = extract_metrics(trim, fpath, folder)
                all_results[folder].append((fpath, trim, m))
                metrics.append(m)
                print(
                    f"  {fpath.name}: release={m.achieved_release_cm_pre:.2f} cm "
                    f"(final-ref {m.achieved_release_cm_final:.2f} cm), "
                    f"f_n={m.freq_n_hz:.3f} Hz, zeta={m.zeta_best:.4f}, "
                    f"K={m.kemf_Vs_per_m:.2f}, flag={m.quality_flag}"
                )
            except Exception as exc:
                print(f"  ERROR processing {fpath.name}: {exc}")
        print()

    if not metrics:
        raise RuntimeError("No valid runs were processed.")

    # Save per-run metrics.  The extrema arrays are left out of the flat CSV to
    # keep it readable.
    run_df = pd.DataFrame([
        {k: v for k, v in m.__dict__.items() if k not in ("extrema_times_s", "extrema_amps_cm")}
        for m in metrics
    ])
    run_df = run_df.sort_values(["nominal_release_cm", "file"]).reset_index(drop=True)
    run_df.to_csv(out_dir / "run_metrics.csv", index=False)
    print("Saved tables:")
    print("  → run_metrics.csv")

    summary = build_summary_by_amplitude(run_df)
    summary.to_csv(out_dir / "summary_by_amplitude.csv", index=False)
    print("  → summary_by_amplitude.csv")

    latex_summary = build_latex_summary(summary)
    try:
        latex_summary.to_latex(out_dir / "table_multi_amplitude_decay_summary.tex", index=False, escape=False)
        print("  → table_multi_amplitude_decay_summary.tex")
    except Exception as exc:
        print(f"WARNING: could not write LaTeX table: {exc}")

    print("\nSUMMARY BY AMPLITUDE")
    print("=" * 78)
    print(latex_summary.to_string(index=False))
    print("=" * 78 + "\n")

    print("Generating figures...")
    plot_decay_traces(all_results, out_dir / "fig_01_decay_traces_by_amplitude.png")

    # Identify amplitude groups whose mean f_n is unreliable. These are
    # excluded from the regression in fig_02 and from the Coulomb-viscous
    # fit in fig_06; they are still plotted with hollow markers so the
    # dataset coverage is visible.
    marginal_groups = classify_marginal_groups(run_df, summary)
    if marginal_groups:
        print("  marginal amplitude groups (excluded from fits): "
              + ", ".join(sorted(marginal_groups, key=parse_nominal_release_cm)))

    # Coulomb-plus-viscous decomposition of the open-circuit damping.
    cv_fit = fit_coulomb_viscous_decomposition(summary, marginal_groups)
    if cv_fit is not None:
        print(
            f"  Group-level C+V fit : c_visc = {cv_fit.c_visc_Ns_per_m:.2f} "
            f"± {cv_fit.c_visc_std_Ns_per_m:.2f} N s/m, "
            f"F_c = {cv_fit.F_c_N:.2f} ± {cv_fit.F_c_std_N:.2f} N "
            f"(R^2 = {cv_fit.r_squared:.3f}, n = {cv_fit.n_points})"
        )

    cycle_pair_df = build_cycle_resolved_pairs(all_results, marginal_groups)
    cycle_pair_df.to_csv(out_dir / "cycle_resolved_pairs.csv", index=False)
    print("  → cycle_resolved_pairs.csv")

    cycle_fit_table = build_cycle_resolved_fit_table(cycle_pair_df)
    cycle_fit_table.to_csv(out_dir / "cycle_resolved_coulomb_viscous_fit.csv", index=False)
    print("  → cycle_resolved_coulomb_viscous_fit.csv")

    latex_cycle_fit = build_latex_cycle_fit_table(cycle_fit_table)
    try:
        latex_cycle_fit.to_latex(out_dir / "table_cycle_resolved_coulomb_viscous_fit.tex", index=False, escape=False)
        print("  → table_cycle_resolved_coulomb_viscous_fit.tex")
    except Exception as exc:
        print(f"WARNING: could not write cycle-resolved LaTeX table: {exc}")

    primary_cycle_fit = fit_cycle_resolved_decomposition(cycle_pair_df, "geometric")
    if primary_cycle_fit is not None:
        print(
            f"  Cycle-resolved fit : c_visc = {primary_cycle_fit.c_visc_Ns_per_m:.2f} "
            f"± {primary_cycle_fit.c_visc_std_Ns_per_m:.2f} N s/m, "
            f"F_c = {primary_cycle_fit.F_c_N:.2f} ± {primary_cycle_fit.F_c_std_N:.2f} N "
            f"(R^2 = {primary_cycle_fit.r_squared:.3f}, "
            f"n_pairs = {primary_cycle_fit.n_points}, n_runs = {primary_cycle_fit.n_runs})"
        )

    plot_summary_vs_amplitude(summary, out_dir / "fig_02_summary_vs_amplitude.png", marginal_groups)
    plot_representative_envelope_fits(all_results, out_dir / "fig_03_representative_envelope_fits.png")
    plot_voltage_speed(all_results, out_dir / "fig_04_voltage_speed_kemf.png")
    plot_zero_drift(run_df, out_dir / "fig_05_zero_drift_diagnostic.png")
    plot_coulomb_viscous_decomposition(
        summary, marginal_groups, cv_fit, out_dir / "fig_06_coulomb_viscous_decomposition.png"
    )
    plot_cycle_resolved_coulomb_fit(
        cycle_pair_df, primary_cycle_fit, out_dir / "fig_07_cycle_resolved_coulomb_fit.png",
        amplitude_method="geometric",
    )


    print("\nDone.")
    print(f"Output written to: {out_dir}")


if __name__ == "__main__":
    main()