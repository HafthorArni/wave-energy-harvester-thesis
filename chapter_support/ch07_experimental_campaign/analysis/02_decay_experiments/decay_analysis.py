"""
Free-decay analysis for the internal wave-energy-harvester prototype.

The script analyses load-dependent free-decay experiments, estimates damping
and natural-frequency metrics, decomposes mechanical and electromagnetic
damping, and writes the associated figures and summary tables.

Usage:
  Place this script in:
    analysis/02_decay_experiments/decay_analysis.py

  Then run:
    python decay_analysis.py

Default folder layout:
  experiments/
    analysis/
      02_decay_experiments/
        decay_analysis.py
        output/                         <-- generated automatically
    experimental_data/
      decay_experiments/
        open_circuit/  *.csv
        19.7ohm/       *.csv
        9.8ohm/        *.csv
        5ohm/          *.csv
        3.2ohm/        *.csv
        2ohm/          *.csv

Optional overrides:
  python decay_analysis.py --base-dir PATH --output-dir PATH
"""

from __future__ import annotations

import argparse
import math
from dataclasses import dataclass, field
from pathlib import Path
import sys
from typing import Dict, List, Optional, Tuple

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import matplotlib.ticker as ticker
import numpy as np
import pandas as pd
from scipy.optimize import curve_fit
from scipy.signal import find_peaks, savgol_filter


# Shared repository-relative path discovery.
_ANALYSIS_DIR_FOR_IMPORT = Path(__file__).resolve().parents[1]
if str(_ANALYSIS_DIR_FOR_IMPORT) not in sys.path:
    sys.path.insert(0, str(_ANALYSIS_DIR_FOR_IMPORT))
from path_helpers import experimental_data_dir, find_repository_root

# ============================================================
# Matplotlib style
# ============================================================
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

# ============================================================
# Physical / experiment parameters
# ============================================================
LOAD_ORDER = ["Open circuit", "19.7 Ω", "9.8 Ω", "5.0 Ω", "3.2 Ω", "2.0 Ω"]
LOAD_INFO = {
    "Open circuit": {"folder": "open_circuit", "r_ext": np.nan, "r_total": np.nan},
    "19.7 Ω":       {"folder": "19.7ohm",      "r_ext": 19.7,   "r_total": 19.9},
    "9.8 Ω":        {"folder": "9.8ohm",       "r_ext": 9.8,    "r_total": 10.0},
    "5.0 Ω":        {"folder": "5ohm",         "r_ext": 5.0,    "r_total": 5.2},
    "3.2 Ω":        {"folder": "3.2ohm",       "r_ext": 3.2,    "r_total": 3.4},
    "2.0 Ω":        {"folder": "2ohm",         "r_ext": 2.0,    "r_total": 2.2},
}
LOAD_COLORS = {
    "Open circuit": "#1b9e77",
    "19.7 Ω": "#d95f02",
    "9.8 Ω":  "#7570b3",
    "5.0 Ω":  "#e7298a",
    "3.2 Ω":  "#66a61e",
    "2.0 Ω":  "#e6ab02",
}

POWER_COL = "p_bypass"
POWER_LABEL = "Bypass-path power [W]"

# Coil wiring: 3 coils in parallel for bypass-mode decay tests
R_COIL_PER_COIL = 9.1        # Ω per coil, documented prototype value
R_COIL = R_COIL_PER_COIL / 3 # ≈ 3.03 Ω in parallel

# Signal-processing tunables
PREBUFFER_S = 0.15
SETTLE_BAND_CM = 0.5
SETTLE_HOLD_S = 0.35
SMOOTH_WINDOW_S = 0.15
RELEASE_DROP_FRAC = 0.08
RELEASE_DROP_MIN_CM = 1.0
RELEASE_LOOKAHEAD_S = 5.0
RELEASE_ONSET_SLOPE_FRAC = 0.20
RELEASE_ONSET_SLOPE_MIN = 3.0
MIN_PEAK_DISTANCE_S = 0.45
MIN_PEAK_PROM_CM = 0.6
MIN_PRESENT_FRAC = 0.5


# ============================================================
# Data-class definitions
# ============================================================
@dataclass
class TrimResult:
    t: np.ndarray
    x_raw: np.ndarray
    x_smooth: np.ndarray
    x_rel: np.ndarray           # displacement relative to settled position
    p: np.ndarray
    release_idx: int
    start_idx: int
    settle_idx: int
    settled_pos_cm: float


@dataclass
class RunMetrics:
    file: str
    load_label: str
    r_ext_ohm: float
    r_total_ohm: float
    release_t_s: float
    start_t_s: float
    end_t_s: float
    analysis_duration_s: float
    settled_position_cm: float
    settling_time_s: float
    first_trough_cm: float
    energy_J: float
    peak_power_W: float
    mean_power_W: float
    freq_hz: float
    zeta: float
    log_dec: float
    extrema_basis: int
    # --- envelope and full-curve fit fields ---
    zeta_envelope: float        # from exponential envelope fit
    omega_n_hz: float           # undamped natural frequency
    c_total: float              # total equivalent viscous damping coefficient [N·s/m]
    zeta_curvefit: float = np.nan   # from full-curve 2nd-order fit (uses fixed ω_n)
    r_squared_fit: float = np.nan   # goodness of full-curve fit
    peak_amplitudes: list = field(default_factory=list)
    peak_times: list = field(default_factory=list)


# ============================================================
# Helper functions
# ============================================================
def moving_dt_seconds(t: np.ndarray) -> float:
    dt = np.diff(t)
    dt = dt[np.isfinite(dt) & (dt > 0)]
    return float(np.median(dt)) if len(dt) else 0.05


def smooth_translation(x: np.ndarray, dt: float) -> np.ndarray:
    n = max(5, int(round(SMOOTH_WINDOW_S / dt)))
    if n % 2 == 0:
        n += 1
    if len(x) < 5:
        return x.copy()
    n = min(n, len(x) - 1 if len(x) % 2 == 0 else len(x))
    if n < 5:
        return x.copy()
    if n % 2 == 0:
        n -= 1
    poly = 2 if n >= 5 else 1
    return savgol_filter(x, window_length=n, polyorder=poly, mode="interp")


def estimate_settled_position(x_s: np.ndarray) -> float:
    tail_n = max(8, int(0.12 * len(x_s)))
    return float(np.median(x_s[-tail_n:]))


def detect_release_idx(t: np.ndarray, x_s: np.ndarray, settled_pos: float) -> int:
    peak_idx = int(np.argmax(x_s))
    dt = moving_dt_seconds(t)
    total_drop = max(1.0, float(x_s[peak_idx] - settled_pos))
    drop_cm = max(RELEASE_DROP_MIN_CM, RELEASE_DROP_FRAC * total_drop)
    drop_threshold = float(x_s[peak_idx] - drop_cm)
    search_n = max(3, int(round(RELEASE_LOOKAHEAD_S / dt)))
    search_end = min(len(x_s), peak_idx + search_n)
    drop_hits = np.where(x_s[peak_idx:search_end] <= drop_threshold)[0]
    if len(drop_hits) == 0:
        return peak_idx
    fall_idx = peak_idx + int(drop_hits[0])
    dxdt = np.gradient(x_s, t)
    local_strongest_down = abs(float(np.min(dxdt[peak_idx:fall_idx + 1])))
    onset_slope_thresh = -max(RELEASE_ONSET_SLOPE_MIN,
                              RELEASE_ONSET_SLOPE_FRAC * local_strongest_down)
    release_idx = fall_idx
    while release_idx > peak_idx and dxdt[release_idx - 1] < onset_slope_thresh:
        release_idx -= 1
    return int(release_idx)


def detect_trim_window(df: pd.DataFrame) -> TrimResult:
    t = (df["pc_recv_unix_ms"].to_numpy(dtype=float) - df["pc_recv_unix_ms"].iloc[0]) / 1000.0
    x = df["translation_cm"].to_numpy(dtype=float)
    p = df[POWER_COL].to_numpy(dtype=float) if POWER_COL in df.columns else np.zeros_like(x)
    dt = moving_dt_seconds(t)
    x_s = smooth_translation(x, dt)
    settled_pos = estimate_settled_position(x_s)
    release_idx = detect_release_idx(t, x_s, settled_pos)
    start_t = max(t[0], t[release_idx] - PREBUFFER_S)
    start_idx = int(np.searchsorted(t, start_t, side="left"))
    band = max(SETTLE_BAND_CM, 0.02 * max(1.0, float(np.nanmax(x_s) - np.nanmin(x_s))))
    inside = np.abs(x_s - settled_pos) <= band
    hold_n = max(3, int(round(SETTLE_HOLD_S / dt)))
    settle_idx = len(x_s) - 1
    for i in range(release_idx + 1, len(x_s) - hold_n + 1):
        if np.all(inside[i:i + hold_n]):
            settle_idx = i + hold_n - 1
            break
    settle_idx = min(len(x_s) - 1, settle_idx + max(2, int(round(0.08 / dt))))
    x_rel = x_s - settled_pos
    return TrimResult(t=t, x_raw=x, x_smooth=x_s, x_rel=x_rel, p=p,
                      release_idx=release_idx, start_idx=start_idx,
                      settle_idx=settle_idx, settled_pos_cm=settled_pos)


# ============================================================
# Metric extraction with envelope fitting
# ============================================================
def _decay_envelope(t, A0, alpha):
    """Exponential decay envelope: A0 * exp(-alpha * t)."""
    return A0 * np.exp(-alpha * t)


def _second_order_decay(t, x0, zeta, omega_n):
    """
    Analytical free-decay response of a 2nd-order system from initial
    displacement x0 with zero initial velocity.
    Handles underdamped, critically damped, and overdamped regimes.
    """
    sigma = zeta * omega_n
    zeta = max(zeta, 1e-6)  # numerical guard

    if zeta < 0.9999:
        # Underdamped
        omega_d = omega_n * math.sqrt(1 - zeta**2)
        return x0 * np.exp(-sigma * t) * (
            np.cos(omega_d * t) + (zeta / math.sqrt(1 - zeta**2)) * np.sin(omega_d * t)
        )
    elif zeta < 1.0001:
        # Critically damped
        return x0 * (1 + omega_n * t) * np.exp(-omega_n * t)
    else:
        # Overdamped
        disc = omega_n * math.sqrt(zeta**2 - 1)
        s1 = -sigma + disc
        s2 = -sigma - disc
        return x0 / (s1 - s2) * (s1 * np.exp(s2 * t) - s2 * np.exp(s1 * t))


def fit_full_curve_zeta(ta, xa, omega_n_fixed, m_carriage=6.5):
    """
    Fit the full decay curve to the analytical second-order free response.
    Fixes omega_n from the open-circuit measurement; fits x0 and zeta.

    Returns (zeta_fit, omega_n_hz, c_total, x0_fit) or (NaN, ...) on failure.
    """
    x0_guess = float(xa[0]) if len(xa) > 0 else 15.0

    def _model(t, x0, zeta):
        return _second_order_decay(t, x0, zeta, omega_n_fixed)

    try:
        popt, pcov = curve_fit(
            _model, ta, xa,
            p0=[x0_guess, 0.5],
            bounds=([0, 0.01], [50, 5.0]),
            maxfev=10000,
        )
        x0_fit, zeta_fit = popt

        # Compute derived quantities
        sigma = zeta_fit * omega_n_fixed
        omega_n_hz = omega_n_fixed / (2 * np.pi)
        c_total = 2 * m_carriage * sigma

        # Quality check: R² of the fit
        residuals = xa - _model(ta, *popt)
        ss_res = np.sum(residuals**2)
        ss_tot = np.sum((xa - np.mean(xa))**2)
        r_squared = 1 - ss_res / max(ss_tot, 1e-12)

        if r_squared < 0.7:
            return np.nan, np.nan, np.nan, np.nan, np.nan

        # Damped frequency (for underdamped cases)
        if zeta_fit < 1:
            freq_hz = omega_n_fixed * math.sqrt(1 - zeta_fit**2) / (2 * np.pi)
        else:
            freq_hz = np.nan

        return zeta_fit, omega_n_hz, c_total, freq_hz, r_squared

    except Exception:
        return np.nan, np.nan, np.nan, np.nan, np.nan


def extract_decay_metrics(
    trim: TrimResult,
    load_label: str,
    file_name: str,
    r_ext: float,
    r_total: float,
    m_carriage: float = 6.5,
) -> RunMetrics:
    t = trim.t
    x_rel = trim.x_rel
    p = trim.p

    release_t = float(t[trim.release_idx])
    end_t = float(t[trim.settle_idx])
    analysis_mask = (t >= release_t) & (t <= end_t)
    ta = t[analysis_mask] - release_t        # time from release
    xa = x_rel[analysis_mask]
    pa = p[analysis_mask]

    settling_time = max(0.0, end_t - release_t)
    first_trough = float(abs(np.nanmin(xa))) if len(xa) else np.nan
    energy_J = float(np.trapezoid(pa, ta + release_t)) if len(ta) > 1 else np.nan
    peak_power_W = float(np.nanmax(pa)) if len(pa) else np.nan
    mean_power_W = float(np.nanmean(pa)) if len(pa) else np.nan

    # --- peak detection using ALL extrema (peaks + troughs) ---
    dt = moving_dt_seconds(ta + release_t)
    min_distance = max(1, int(round(MIN_PEAK_DISTANCE_S / max(dt, 1e-6))))

    # Use a lower prominence for heavily-damped loaded cases
    prom_cm = MIN_PEAK_PROM_CM
    pos_peaks, _ = find_peaks(xa, prominence=prom_cm, distance=min_distance)
    neg_peaks, _ = find_peaks(-xa, prominence=prom_cm, distance=min_distance)

    # If we found very few peaks, retry with halved prominence
    if len(pos_peaks) + len(neg_peaks) < 3:
        prom_cm = MIN_PEAK_PROM_CM * 0.4
        pos_peaks, _ = find_peaks(xa, prominence=prom_cm, distance=min_distance)
        neg_peaks, _ = find_peaks(-xa, prominence=prom_cm, distance=min_distance)

    # Merge all extrema, sorted by time
    all_ext_idx = np.sort(np.concatenate([pos_peaks, neg_peaks]))
    all_ext_times = ta[all_ext_idx] if len(all_ext_idx) else np.array([])
    all_ext_vals  = xa[all_ext_idx] if len(all_ext_idx) else np.array([])
    all_ext_abs   = np.abs(all_ext_vals)

    freq_hz = np.nan
    zeta = np.nan
    log_dec = np.nan
    zeta_envelope = np.nan
    omega_n_hz = np.nan
    c_total = np.nan
    extrema_basis = int(len(all_ext_idx))
    peak_amplitudes = all_ext_abs.tolist()    # absolute amplitudes of all extrema
    peak_times_list = all_ext_times.tolist()

    # --- Frequency from successive SAME-SIGN extrema (half-period from alternating) ---
    if len(all_ext_idx) >= 2:
        # Successive extrema alternate sign → half-periods
        half_periods = np.diff(all_ext_times)
        half_periods = half_periods[np.isfinite(half_periods) & (half_periods > 0)]
        if len(half_periods):
            T_d = float(2.0 * np.mean(half_periods))   # full period = 2 × half-period
            freq_hz = 1.0 / T_d

    # --- Classic log-decrement from same-sign successive extrema ---
    if len(pos_peaks) >= 2:
        pp_amps = np.abs(xa[pos_peaks])
        pp_times = ta[pos_peaks]
        valid = (pp_amps[:-1] > 0) & (pp_amps[1:] > 0)
        if np.any(valid):
            decrements = np.log(pp_amps[:-1][valid] / pp_amps[1:][valid])
            decrements = decrements[np.isfinite(decrements) & (decrements > 0)]
            if len(decrements):
                log_dec = float(np.mean(decrements))
                zeta = float(log_dec / math.sqrt((2 * math.pi) ** 2 + log_dec ** 2))

    # Also try log-dec from troughs if positive peaks were too few
    if np.isnan(zeta) and len(neg_peaks) >= 2:
        tr_amps = np.abs(xa[neg_peaks])
        valid = (tr_amps[:-1] > 0) & (tr_amps[1:] > 0)
        if np.any(valid):
            decrements = np.log(tr_amps[:-1][valid] / tr_amps[1:][valid])
            decrements = decrements[np.isfinite(decrements) & (decrements > 0)]
            if len(decrements):
                log_dec = float(np.mean(decrements))
                zeta = float(log_dec / math.sqrt((2 * math.pi) ** 2 + log_dec ** 2))

    # If still no log-dec from same-sign pairs, try consecutive |extrema|
    if np.isnan(zeta) and len(all_ext_abs) >= 2:
        valid = (all_ext_abs[:-1] > 0) & (all_ext_abs[1:] > 0)
        if np.any(valid):
            # Each consecutive pair spans a half-period, so δ_half = ln(A_k / A_{k+1})
            # and the full-cycle log-dec is 2 × δ_half
            decrements = np.log(all_ext_abs[:-1][valid] / all_ext_abs[1:][valid])
            decrements = decrements[np.isfinite(decrements) & (decrements > 0)]
            if len(decrements):
                log_dec = float(2.0 * np.mean(decrements))  # scale to full period
                zeta = float(log_dec / math.sqrt((2 * math.pi) ** 2 + log_dec ** 2))

    # --- Exponential envelope fit to |extrema| ---
    if len(all_ext_abs) >= 2 and np.all(all_ext_abs > 0):
        try:
            popt, _ = curve_fit(
                _decay_envelope, all_ext_times, all_ext_abs,
                p0=[all_ext_abs[0], 1.0], maxfev=5000,
                bounds=([0, 0.01], [np.inf, np.inf]),
            )
            alpha_fit = popt[1]     # decay rate [1/s]
            if not np.isnan(freq_hz) and freq_hz > 0:
                omega_d = 2 * np.pi * freq_hz
                omega_n = math.sqrt(omega_d**2 + alpha_fit**2)
                zeta_envelope = alpha_fit / omega_n
                omega_n_hz = omega_n / (2 * np.pi)
                c_total = 2 * m_carriage * alpha_fit   # c = 2 m α
            elif not np.isnan(zeta) and zeta > 0:
                # Have zeta from log-dec but no freq — derive c from alpha alone
                c_total = 2 * m_carriage * alpha_fit
        except Exception:
            pass

    # Undamped natural frequency from damped + zeta (classic route, fallback)
    if np.isnan(omega_n_hz) and not np.isnan(freq_hz) and not np.isnan(zeta):
        try:
            omega_n_hz = freq_hz / math.sqrt(1 - zeta**2)
        except (ValueError, ZeroDivisionError):
            pass

    # Fallback: c_total from log-dec zeta if envelope didn't produce it
    if np.isnan(c_total) and not np.isnan(zeta) and not np.isnan(freq_hz):
        omega_d = 2 * np.pi * freq_hz
        c_total = 2 * m_carriage * zeta * omega_d / math.sqrt(1 - zeta**2)

    return RunMetrics(
        file=file_name, load_label=load_label,
        r_ext_ohm=r_ext, r_total_ohm=r_total,
        release_t_s=float(t[trim.release_idx]),
        start_t_s=float(t[trim.start_idx]),
        end_t_s=end_t,
        analysis_duration_s=float(end_t - t[trim.start_idx]),
        settled_position_cm=float(trim.settled_pos_cm),
        settling_time_s=settling_time,
        first_trough_cm=first_trough,
        energy_J=energy_J,
        peak_power_W=peak_power_W, mean_power_W=mean_power_W,
        freq_hz=freq_hz, zeta=zeta, log_dec=log_dec,
        extrema_basis=extrema_basis,
        zeta_envelope=zeta_envelope,
        omega_n_hz=omega_n_hz,
        c_total=c_total,
        peak_amplitudes=peak_amplitudes,
        peak_times=peak_times_list,
    )


# ============================================================
# File discovery
# ============================================================
def list_csvs_by_load(base_dir: Path) -> Dict[str, List[Path]]:
    out = {k: [] for k in LOAD_ORDER}
    for label, info in LOAD_INFO.items():
        folder_path = base_dir / info["folder"]
        if folder_path.exists():
            out[label] = sorted(folder_path.glob("*.csv"))
    return out


# ============================================================
# Interpolated mean-curve builder
# ============================================================
def build_interpolated_mean(
    curves: List[Tuple[np.ndarray, np.ndarray]],
) -> Tuple[np.ndarray, np.ndarray, np.ndarray]:
    starts = [c[0][0] for c in curves]
    ends = [c[0][-1] for c in curves]
    tmin, tmax = min(starts), max(ends)
    n = max(400, int(200 * (tmax - tmin)))
    grid = np.linspace(tmin, tmax, n)
    stack = np.full((len(curves), n), np.nan)
    for i, (tt, yy) in enumerate(curves):
        mask = (grid >= tt[0]) & (grid <= tt[-1])
        stack[i, mask] = np.interp(grid[mask], tt, yy)
    counts = np.sum(np.isfinite(stack), axis=0)
    min_present = max(1, int(math.ceil(MIN_PRESENT_FRAC * len(curves))))
    mean = np.nanmean(stack, axis=0)
    sd = np.nanstd(stack, axis=0)
    mean[counts < min_present] = np.nan
    sd[counts < min_present] = np.nan
    return grid, mean, sd


# ============================================================
# PLOT 1: Translation decay traces by load (individual subplots)
# ============================================================
def plot_translation_by_load(results, out_path):
    fig, axes = plt.subplots(len(LOAD_ORDER), 1, figsize=(12, 14),
                             constrained_layout=True)
    fig.suptitle("Free-decay displacement traces by electrical load",
                 fontsize=16, fontweight="bold")

    for ax, load_label in zip(axes, LOAD_ORDER):
        color = LOAD_COLORS[load_label]
        curves = []
        for _, trim in results[load_label]:
            tt = trim.t[trim.start_idx:trim.settle_idx + 1] - trim.t[trim.release_idx]
            yy = trim.x_rel[trim.start_idx:trim.settle_idx + 1]
            ax.plot(tt, yy, color=color, alpha=0.35, lw=0.9)
            curves.append((tt, yy))

        if curves:
            grid, mean, sd = build_interpolated_mean(curves)
            finite = np.isfinite(mean)
            if np.any(finite):
                gp, mp, sp = grid[finite], mean[finite], sd[finite]
                ax.fill_between(gp, mp - sp, mp + sp, color=color, alpha=0.15, lw=0)
                ax.plot(gp, mp, color=color, lw=2.2, label="Mean ± 1 σ")

        ax.axvline(0, color="k", ls="--", lw=0.7, alpha=0.5)
        ax.axhline(0, color="0.4", lw=0.7, alpha=0.5)
        ax.set_title(load_label, fontsize=11)
        ax.set_ylabel("Δx [cm]")
        if ax is axes[-1]:
            ax.set_xlabel("Time from release [s]")
        ax.legend(loc="upper right", framealpha=0.7)

    fig.savefig(out_path)
    plt.close(fig)
    print(f"  → {out_path.name}")


# ============================================================
# PLOT 2: All loads overlaid (mean curves only) for direct comparison
# ============================================================
def plot_overlay_mean_traces(results, out_path):
    fig, ax = plt.subplots(figsize=(10, 5), constrained_layout=True)
    ax.set_title("Mean free-decay traces — all loads compared", fontweight="bold")

    for load_label in LOAD_ORDER:
        curves = []
        for _, trim in results[load_label]:
            tt = trim.t[trim.start_idx:trim.settle_idx + 1] - trim.t[trim.release_idx]
            yy = trim.x_rel[trim.start_idx:trim.settle_idx + 1]
            curves.append((tt, yy))
        if not curves:
            continue
        grid, mean, sd = build_interpolated_mean(curves)
        finite = np.isfinite(mean)
        if np.any(finite):
            gp, mp = grid[finite], mean[finite]
            ax.plot(gp, mp, lw=2.0, label=load_label, color=LOAD_COLORS[load_label])

    ax.axvline(0, color="k", ls="--", lw=0.7, alpha=0.5)
    ax.axhline(0, color="0.4", lw=0.7, alpha=0.5)
    ax.set_xlabel("Time from release [s]")
    ax.set_ylabel("Displacement from equilibrium [cm]")
    ax.legend(loc="upper right", ncol=2, framealpha=0.8)
    fig.savefig(out_path)
    plt.close(fig)
    print(f"  → {out_path.name}")


# ============================================================
# PLOT 3: Power traces by load
# ============================================================
def plot_power_by_load(results, out_path):
    power_loads = [x for x in LOAD_ORDER if x != "Open circuit"]
    fig, axes = plt.subplots(len(power_loads), 1, figsize=(10, 13),
                             constrained_layout=True)
    fig.suptitle("Bypass-path power traces by electrical load",
                 fontsize=16, fontweight="bold")

    for ax, load_label in zip(axes, power_loads):
        color = LOAD_COLORS[load_label]
        curves = []
        for _, trim in results[load_label]:
            tt = trim.t[trim.start_idx:trim.settle_idx + 1] - trim.t[trim.release_idx]
            yy = trim.p[trim.start_idx:trim.settle_idx + 1]
            ax.plot(tt, yy, color=color, alpha=0.35, lw=0.9)
            curves.append((tt, yy))
        if curves:
            grid, mean, sd = build_interpolated_mean(curves)
            finite = np.isfinite(mean)
            if np.any(finite):
                gp, mp, sp = grid[finite], mean[finite], sd[finite]
                ax.fill_between(gp, mp - sp, mp + sp, color=color, alpha=0.15, lw=0)
                ax.plot(gp, mp, color=color, lw=2.2)
        ax.axvline(0, color="k", ls="--", lw=0.7, alpha=0.5)
        ax.set_title(load_label, fontsize=11)
        ax.set_ylabel("Power [W]")
        if ax is axes[-1]:
            ax.set_xlabel("Time from release [s]")

    fig.savefig(out_path)
    plt.close(fig)
    print(f"  → {out_path.name}")


# ============================================================
# PLOT 4: Envelope-fit demonstration for one representative run per load
# ============================================================
def plot_envelope_fits(results, metrics_list, out_path):
    """Show one representative run per load with the fitted exponential envelope."""
    fig, axes = plt.subplots(2, 3, figsize=(14, 8), constrained_layout=True)
    fig.suptitle("Exponential envelope fits on decay extrema", fontweight="bold", fontsize=14)
    axes_flat = axes.flatten()

    for idx, load_label in enumerate(LOAD_ORDER):
        ax = axes_flat[idx]
        color = LOAD_COLORS[load_label]

        # Find first run with valid envelope or at least valid zeta
        best_m = None
        best_trim = None
        for m in metrics_list:
            if m.load_label == load_label and (not np.isnan(m.zeta_envelope) or not np.isnan(m.zeta)):
                for fname, trim in results[load_label]:
                    if fname == m.file:
                        best_m = m
                        best_trim = trim
                        break
            if best_m is not None:
                break

        if best_m is None or best_trim is None:
            ax.set_title(f"{load_label}\n(no valid fit)")
            continue

        # Plot the trimmed decay
        tt = best_trim.t[best_trim.start_idx:best_trim.settle_idx + 1] - best_trim.t[best_trim.release_idx]
        yy = best_trim.x_rel[best_trim.start_idx:best_trim.settle_idx + 1]
        ax.plot(tt, yy, color=color, alpha=0.7, lw=1.0, label="Smoothed signal")

        # Overlay detected extrema (these are now |extrema|)
        if best_m.peak_times and best_m.peak_amplitudes:
            pt = np.array(best_m.peak_times)
            pa = np.array(best_m.peak_amplitudes)   # absolute values
            # Re-read the signed values from the signal for scatter plot placement
            signed_vals = np.interp(pt, tt, yy)
            ax.scatter(pt, signed_vals, color="k", s=25, zorder=5, label="Detected extrema")

            # Fit envelope to absolute values and plot both ± envelopes
            if len(pt) >= 2 and np.all(pa > 0):
                try:
                    popt, _ = curve_fit(_decay_envelope, pt, pa,
                                        p0=[pa[0], 1.0], maxfev=5000,
                                        bounds=([0, 0.01], [np.inf, np.inf]))
                    t_env = np.linspace(0, max(tt[-1], pt[-1] * 1.1), 200)
                    ax.plot(t_env, _decay_envelope(t_env, *popt),
                            "k--", lw=1.5, alpha=0.8,
                            label=f"±A₀e⁻ᵅᵗ, α={popt[1]:.2f}")
                    ax.plot(t_env, -_decay_envelope(t_env, *popt),
                            "k--", lw=1.5, alpha=0.4)
                except Exception:
                    pass

        ax.axhline(0, color="0.4", lw=0.6)
        # Show whichever zeta is available
        if not np.isnan(best_m.zeta_envelope):
            zeta_str = f"ζ_env = {best_m.zeta_envelope:.3f}"
        elif not np.isnan(best_m.zeta):
            zeta_str = f"ζ_log = {best_m.zeta:.3f}"
        else:
            zeta_str = ""
        ax.set_title(f"{load_label}  {zeta_str}", fontsize=10)
        ax.set_xlabel("t [s]")
        ax.set_ylabel("Δx [cm]")
        ax.legend(fontsize=7, loc="upper right")

    fig.savefig(out_path)
    plt.close(fig)
    print(f"  → {out_path.name}")


# ============================================================
# PLOT 5: Summary metrics — damping, frequency, energy vs load
# ============================================================
def plot_damping_and_frequency_vs_load(run_df, out_path):
    """4-panel summary: ζ vs load, f vs load, settling time, energy."""
    fig, axes = plt.subplots(2, 2, figsize=(12, 9), constrained_layout=True)
    fig.suptitle("Free-decay summary metrics vs. electrical load",
                 fontweight="bold", fontsize=14)

    # Aggregate per load — use best available ζ
    rows = []
    for label in LOAD_ORDER:
        sub = run_df[run_df["load_label"] == label]
        if sub.empty:
            continue
        # Best zeta: prefer curve-fit, then envelope, then log-dec
        zeta_best = sub["zeta_curvefit"].copy()
        zeta_best = zeta_best.fillna(sub["zeta_envelope"])
        zeta_best = zeta_best.fillna(sub["zeta"])
        rows.append({
            "label": label,
            "r_total": sub["r_total_ohm"].dropna().iloc[0] if sub["r_total_ohm"].notna().any() else np.nan,
            "zeta_mean": zeta_best.dropna().mean(),
            "zeta_std":  zeta_best.dropna().std(ddof=1) if zeta_best.dropna().shape[0] > 1 else 0,
            "freq_mean": sub["freq_hz"].dropna().mean(),
            "freq_std":  sub["freq_hz"].dropna().std(ddof=1) if sub["freq_hz"].dropna().shape[0] > 1 else 0,
            "fn_mean":   sub["omega_n_hz"].dropna().mean(),
            "fn_std":    sub["omega_n_hz"].dropna().std(ddof=1) if sub["omega_n_hz"].dropna().shape[0] > 1 else 0,
            "settle_mean": sub["settling_time_s"].mean(),
            "settle_std":  sub["settling_time_s"].std(ddof=1),
            "energy_mean": sub["energy_J"].mean(),
            "energy_std":  sub["energy_J"].std(ddof=1),
            "trough_mean": sub["first_trough_cm"].mean(),
            "trough_std":  sub["first_trough_cm"].std(ddof=1),
            "c_total_mean": sub["c_total"].dropna().mean(),
            "c_total_std":  sub["c_total"].dropna().std(ddof=1) if sub["c_total"].dropna().shape[0] > 1 else 0,
        })
    summary = pd.DataFrame(rows)
    x = np.arange(len(summary))
    labels = summary["label"].tolist()
    colors = [LOAD_COLORS[l] for l in labels]

    # --- Panel (a): Damping ratio ---
    ax = axes[0, 0]
    ax.bar(x, summary["zeta_mean"], yerr=summary["zeta_std"],
           color=colors, capsize=4, edgecolor="0.3", linewidth=0.5)
    ax.set_xticks(x, labels, rotation=30, ha="right")
    ax.set_ylabel("Damping ratio ζ")
    ax.set_title("(a) Identified damping ratio by load")
    ax.set_ylim(bottom=0)

    # --- Panel (b): Damped frequency ---
    ax = axes[0, 1]
    ax.errorbar(x, summary["freq_mean"], yerr=summary["freq_std"],
                fmt="o-", color="C0", capsize=4, label="Damped freq $f_d$")
    # Show ω_n as a fixed horizontal reference (from open-circuit identification)
    oc_fn = summary.loc[summary["label"] == "Open circuit", "fn_mean"]
    if not oc_fn.empty and oc_fn.notna().any():
        fn_ref = float(oc_fn.iloc[0])
        ax.axhline(fn_ref, color="C3", ls="--", lw=1.3,
                    label=f"$f_n$ (open circuit) = {fn_ref:.3f} Hz")
    ax.set_xticks(x, labels, rotation=30, ha="right")
    ax.set_ylabel("Frequency [Hz]")
    ax.set_title("(b) Damped and natural frequency estimates")
    ax.legend(fontsize=8)

    # --- Panel (c): Settling time ---
    ax = axes[1, 0]
    ax.bar(x, summary["settle_mean"], yerr=summary["settle_std"],
           color=colors, capsize=4, edgecolor="0.3", linewidth=0.5)
    ax.set_xticks(x, labels, rotation=30, ha="right")
    ax.set_ylabel("Settling time [s]")
    ax.set_title("(c) Settling time by load")

    # --- Panel (d): Extracted energy ---
    ax = axes[1, 1]
    power_mask = summary["label"] != "Open circuit"
    xp = x[power_mask]
    lp = [l for l in labels if l != "Open circuit"]
    cp = [LOAD_COLORS[l] for l in lp]
    ax.bar(xp, summary.loc[power_mask, "energy_mean"],
           yerr=summary.loc[power_mask, "energy_std"],
           color=cp, capsize=4, edgecolor="0.3", linewidth=0.5)
    ax.set_xticks(x, labels, rotation=30, ha="right")
    ax.set_ylabel("Extracted energy [J]")
    ax.set_title("(d) Energy extracted per decay event")

    fig.savefig(out_path)
    plt.close(fig)
    print(f"  → {out_path.name}")


# ============================================================
# Damping decomposition and validation helpers
# ============================================================
def _finite_mean_std(values):
    """Return (mean, std, n) for finite numeric values."""
    arr = pd.Series(values).dropna().to_numpy(dtype=float)
    arr = arr[np.isfinite(arr)]
    if len(arr) == 0:
        return np.nan, np.nan, 0
    if len(arr) == 1:
        return float(arr[0]), 0.0, 1
    return float(np.mean(arr)), float(np.std(arr, ddof=1)), int(len(arr))


def compute_damping_decomposition(run_df: pd.DataFrame):
    """
    Compute mechanical/electromagnetic damping and the physically expected
    c_em = K_emf^2 / R_circuit relationship.

    Use the same damping metric as the exported summary table. The preferred
    value is the final second-order curve-fit damping ratio where available;
    envelope and log-decrement estimates are retained as fallbacks.

    Returns:
        dd: per-load damping decomposition table
        fit: one-row DataFrame containing the fitted K_emf information
        c_mech_mean, c_mech_std: open-circuit mechanical damping estimate
    """
    df = run_df.copy()

    # Use the reported damping ratio if available, with the same priority used
    # in the exported tables: curve-fit first, then envelope, then log-dec.
    if "zeta_used" in df.columns:
        zeta_for_c = df["zeta_used"].copy()
    else:
        zeta_for_c = df.get("zeta_curvefit", pd.Series(np.nan, index=df.index)).copy()
        if "zeta_envelope" in df.columns:
            zeta_for_c = zeta_for_c.fillna(df["zeta_envelope"])
        if "zeta" in df.columns:
            zeta_for_c = zeta_for_c.fillna(df["zeta"])

    # Prefer the fixed natural frequency from the full-curve fit. If any rows
    # are missing it, use the open-circuit mean as a fallback.
    fn_hz = df.get("omega_n_hz", pd.Series(np.nan, index=df.index)).copy()
    oc_fn = fn_hz[df["load_label"] == "Open circuit"].dropna()
    fn_ref = float(oc_fn.mean()) if len(oc_fn) else np.nan
    fn_hz = fn_hz.fillna(fn_ref)

    df["c_total_for_decomp"] = 2.0 * 6.5 * zeta_for_c * (2.0 * np.pi * fn_hz)

    oc = df[df["load_label"] == "Open circuit"]["c_total_for_decomp"].dropna()
    if oc.empty:
        return pd.DataFrame(), pd.DataFrame(), np.nan, np.nan

    c_mech_mean = float(oc.mean())
    c_mech_std = float(oc.std(ddof=1)) if len(oc) > 1 else 0.0

    rows = []
    for label in LOAD_ORDER:
        if label == "Open circuit":
            continue
        sub = df[df["load_label"] == label]
        ct = sub["c_total_for_decomp"].dropna()
        if ct.empty:
            continue
        if not sub["r_total_ohm"].notna().any():
            continue
        r_path = float(sub["r_total_ohm"].dropna().iloc[0])   # R_ext + R_shunt
        r_circuit = R_COIL + r_path                            # R_coil + R_ext + R_shunt
        c_total_mean, c_total_std, n = _finite_mean_std(ct)
        c_em_mean = c_total_mean - c_mech_mean
        c_em_std = math.sqrt((c_total_std if np.isfinite(c_total_std) else 0.0)**2 + c_mech_std**2)
        rows.append({
            "load_label": label,
            "n_runs": n,
            "r_path_ohm": r_path,
            "r_circuit_ohm": r_circuit,
            "inv_r_circuit_1_per_ohm": 1.0 / r_circuit,
            "c_mech_Ns_per_m": c_mech_mean,
            "c_mech_std_Ns_per_m": c_mech_std,
            "c_total_Ns_per_m": c_total_mean,
            "c_total_std_Ns_per_m": c_total_std,
            "c_em_Ns_per_m": max(0.0, c_em_mean),
            "c_em_raw_Ns_per_m": c_em_mean,
            "c_em_std_Ns_per_m": c_em_std,
        })

    dd = pd.DataFrame(rows)
    if dd.empty:
        return dd, pd.DataFrame(), c_mech_mean, c_mech_std

    valid = dd["c_em_Ns_per_m"] > 0
    x = dd.loc[valid, "inv_r_circuit_1_per_ohm"].to_numpy(dtype=float)
    y = dd.loc[valid, "c_em_Ns_per_m"].to_numpy(dtype=float)
    yerr = dd.loc[valid, "c_em_std_Ns_per_m"].replace(0, np.nan).to_numpy(dtype=float)

    fit_rows = []
    if len(x) >= 2:
        # Weighted through-origin fit: y = slope*x, where slope = K_emf^2.
        w = np.ones_like(x)
        finite_yerr = np.isfinite(yerr) & (yerr > 0)
        if np.any(finite_yerr):
            med = np.nanmedian(yerr[finite_yerr])
            safe_yerr = np.where(finite_yerr, yerr, med)
            w = 1.0 / np.maximum(safe_yerr, 1e-12)**2

        slope = float(np.sum(w * x * y) / np.sum(w * x * x))
        yhat = slope * x
        resid = y - yhat
        dof = max(1, len(x) - 1)
        sigma2 = float(np.sum(w * resid**2) / dof)
        slope_se = float(math.sqrt(sigma2 / np.sum(w * x * x)))
        r2_origin = float(1.0 - np.sum(resid**2) / max(np.sum(y**2), 1e-12))

        # Unconstrained line is saved only as a diagnostic.
        if len(x) >= 3:
            coef = np.polyfit(x, y, deg=1)
            slope_free, intercept_free = float(coef[0]), float(coef[1])
            yhat_free = slope_free * x + intercept_free
            ss_res = float(np.sum((y - yhat_free)**2))
            ss_tot = float(np.sum((y - np.mean(y))**2))
            r2_free = float(1.0 - ss_res / max(ss_tot, 1e-12))
        else:
            slope_free = np.nan
            intercept_free = np.nan
            r2_free = np.nan

        K = math.sqrt(max(slope, 0.0))
        K_se = slope_se / (2.0 * K) if K > 0 else np.nan
        fit_rows.append({
            "fit_model": "through_origin",
            "slope_Kemf_squared": slope,
            "slope_std_err": slope_se,
            "K_emf_from_damping_Vs_per_m": K,
            "K_emf_from_damping_std_err": K_se,
            "r_squared_through_origin": r2_origin,
            "free_intercept_slope": slope_free,
            "free_intercept": intercept_free,
            "free_intercept_r_squared": r2_free,
            "n_loaded_points": int(len(x)),
            "R_coil_assumed_ohm": R_COIL,
            "c_mech_mean_Ns_per_m": c_mech_mean,
            "c_mech_std_Ns_per_m": c_mech_std,
        })

    fit = pd.DataFrame(fit_rows)
    return dd, fit, c_mech_mean, c_mech_std


def plot_damping_decomposition(run_df, out_path):
    """
    Plot and export the damping decomposition.

    Panel (a): absolute damping decomposition.
    Panel (b): mean bypass-path electrical energy dissipated per decay event.

    This avoids duplicating the c_em vs 1/R_circuit scaling plot, which is
    already shown in fig_free_decay_core_validation.png.
    """
    dd, fit, c_mech_mean, c_mech_std = compute_damping_decomposition(run_df)
    if dd.empty:
        print("  ⚠ No valid open-circuit/loaded damping data — skipping damping decomposition.")
        return dd, fit

    out_dir = Path(out_path).parent
    dd.to_csv(out_dir / "damping_decomposition_table.csv", index=False)
    if not fit.empty:
        fit.to_csv(out_dir / "damping_fit_summary.csv", index=False)

    # Build per-load energy summary for loaded cases
    energy_rows = []
    for label in LOAD_ORDER:
        if label == "Open circuit":
            continue
        sub = run_df[run_df["load_label"] == label]
        if sub.empty:
            continue
        e_mean, e_std, n = _finite_mean_std(sub["energy_J"])
        energy_rows.append({
            "load_label": label,
            "energy_mean_J": e_mean,
            "energy_std_J": e_std,
            "n_runs": n,
        })
    energy_df = pd.DataFrame(energy_rows)
    if not energy_df.empty:
        energy_df.to_csv(out_dir / "energy_by_load_table.csv", index=False)

    fig, axes = plt.subplots(1, 2, figsize=(12.8, 5.2), constrained_layout=True)
    fig.suptitle("Free-decay damping and electrical extraction", fontweight="bold", fontsize=14)

    # ------------------------------------------------------------------
    # Panel (a): absolute damping decomposition
    # ------------------------------------------------------------------
    ax = axes[0]
    xbar = np.arange(len(dd))

    ax.bar(
        xbar,
        c_mech_mean,
        yerr=c_mech_std,
        color="0.70",
        edgecolor="0.3",
        lw=0.5,
        capsize=4,
        label="mechanical baseline (open circuit)",
    )

    ax.bar(
        xbar,
        dd["c_em_Ns_per_m"],
        bottom=c_mech_mean,
        yerr=dd["c_em_std_Ns_per_m"],
        capsize=4,
        color=[LOAD_COLORS[l] for l in dd["load_label"]],
        edgecolor="0.3",
        lw=0.5,
        label="additional electrical damping",
    )

    ax.set_xticks(xbar, dd["load_label"].tolist(), rotation=30, ha="right")
    ax.set_ylabel("Equivalent damping coefficient [N s m$^{-1}$]")
    ax.set_title("(a) Absolute damping decomposition")
    ax.legend(fontsize=8)

    # ------------------------------------------------------------------
    # Panel (b): bypass-path electrical energy per decay event
    # ------------------------------------------------------------------
    ax = axes[1]
    if not energy_df.empty:
        xeng = np.arange(len(energy_df))
        cols = [LOAD_COLORS[l] for l in energy_df["load_label"]]

        ax.bar(
            xeng,
            energy_df["energy_mean_J"],
            yerr=energy_df["energy_std_J"],
            color=cols,
            edgecolor="0.3",
            lw=0.5,
            capsize=4,
        )

        # Optional value labels
        for i, row in energy_df.iterrows():
            if np.isfinite(row["energy_mean_J"]):
                ax.text(
                    i,
                    row["energy_mean_J"] + (row["energy_std_J"] if np.isfinite(row["energy_std_J"]) else 0) + 0.03,
                    f"{row['energy_mean_J']:.2f}",
                    ha="center",
                    va="bottom",
                    fontsize=8,
                )

        ax.set_xticks(xeng, energy_df["load_label"].tolist(), rotation=30, ha="right")
        ax.set_ylabel("Bypass-path electrical energy [J]")
        ax.set_title("(b) Electrical energy dissipated per decay event")
        ax.set_ylim(bottom=0)
    else:
        ax.text(0.5, 0.5, "No valid energy data", ha="center", va="center", transform=ax.transAxes)
        ax.set_title("(b) Electrical energy dissipated per decay event")

    fig.savefig(out_path)
    plt.close(fig)

    print(f"  → {out_path.name}")
    print("  → damping_decomposition_table.csv")
    if not fit.empty:
        print("  → damping_fit_summary.csv")
    if not energy_df.empty:
        print("  → energy_by_load_table.csv")

    return dd, fit

def plot_core_free_decay_figure(results, run_df, out_path):
    """Compact figure: mean decay traces and EM damping scaling."""
    dd, fit, _, _ = compute_damping_decomposition(run_df)
    fig, axes = plt.subplots(1, 2, figsize=(13.0, 5.0), constrained_layout=True)

    # Panel (a): mean free-decay traces only
    ax = axes[0]
    for load_label in LOAD_ORDER:
        curves = []
        for _, trim in results[load_label]:
            tt = trim.t[trim.start_idx:trim.settle_idx + 1] - trim.t[trim.release_idx]
            yy = trim.x_rel[trim.start_idx:trim.settle_idx + 1]
            curves.append((tt, yy))
        if not curves:
            continue
        grid, mean, sd = build_interpolated_mean(curves)
        finite = np.isfinite(mean)
        if np.any(finite):
            ax.plot(
                grid[finite], mean[finite],
                lw=2.0, label=load_label, color=LOAD_COLORS[load_label],
            )
    ax.axvline(0, color="k", ls="--", lw=0.7, alpha=0.5)
    ax.axhline(0, color="0.4", lw=0.7, alpha=0.5)
    ax.set_xlabel("Time from release [s]")
    ax.set_ylabel("Displacement from equilibrium [cm]")
    ax.set_title("(a) Mean free-decay response")
    ax.legend(loc="upper right", ncol=2, fontsize=8, framealpha=0.85)

    # Panel (b): damping scaling, colour-coded by load
    ax = axes[1]
    if not dd.empty:
        # Plot fitted inverse-resistance line first so points stay on top
        if not fit.empty:
            slope = float(fit["slope_Kemf_squared"].iloc[0])
            slope_se = float(fit["slope_std_err"].iloc[0])
            K = float(fit["K_emf_from_damping_Vs_per_m"].iloc[0])
            K_se = float(fit["K_emf_from_damping_std_err"].iloc[0])
            r2o = float(fit["r_squared_through_origin"].iloc[0])

            xline = np.linspace(0, dd["inv_r_circuit_1_per_ohm"].max() * 1.15, 100)
            yline = slope * xline

            ax.plot(
                xline, yline, "k--", lw=1.4,
                label=(
                    f"fit: $c_{{em}}=K^2/R$\n"
                    f"$K$={K:.2f}±{K_se:.2f} V s m$^{{-1}}$, $R^2_o$={r2o:.2f}"
                )
            )

            if np.isfinite(slope_se):
                ax.fill_between(
                    xline,
                    np.maximum(0, (slope - slope_se) * xline),
                    (slope + slope_se) * xline,
                    color="0.5",
                    alpha=0.12,
                    lw=0,
                )

        # Plot each load separately so colours match panel (a)
        for _, row in dd.iterrows():
            label = row["load_label"]
            x = row["inv_r_circuit_1_per_ohm"]
            y = row["c_em_Ns_per_m"]
            yerr = row["c_em_std_Ns_per_m"]

            ax.errorbar(
                x, y, yerr=yerr,
                fmt="o",
                color=LOAD_COLORS.get(label, "C0"),
                ecolor=LOAD_COLORS.get(label, "C0"),
                capsize=4,
                ms=7,
                label=label,
                zorder=3,
            )

            # Add a small text label so the x-axis formula is not the only clue
            ax.annotate(
                label,
                xy=(x, y),
                xytext=(5, 4),
                textcoords="offset points",
                fontsize=8,
                color=LOAD_COLORS.get(label, "C0"),
            )

        ax.legend(fontsize=8, loc="upper left", framealpha=0.85)

    ax.set_xlabel(
        "$1/R_{circuit}$ [Ω$^{-1}$]\n"
        "$R_{circuit}=R_{coil}+R_{ext}+R_{shunt}$"
    )
    ax.set_ylabel("Electromagnetic damping $c_{em}$ [N s m$^{-1}$]")
    ax.set_title("(b) Inverse-resistance scaling check")
    ax.set_xlim(left=0)
    ax.set_ylim(bottom=0)

    fig.savefig(out_path)
    plt.close(fig)
    print(f"  → {out_path.name}")

def assign_identification_quality(run_df: pd.DataFrame) -> pd.DataFrame:
    """Add columns that make heavily damped / curve-fit-only cases explicit."""
    df = run_df.copy()
    methods = []
    quality_flags = []
    zeta_used = []
    for _, row in df.iterrows():
        z = np.nan
        method = "not identified"
        quality_flag = "insufficient"
        if np.isfinite(row.get("zeta_curvefit", np.nan)):
            z = float(row["zeta_curvefit"])
            method = "second-order curve fit"
            r2 = row.get("r_squared_fit", np.nan)
            n_ext = row.get("extrema_basis", 0)
            if z >= 0.65 or n_ext < 3:
                quality_flag = "approximate_curve_fit"
            elif np.isfinite(r2) and r2 < 0.85:
                quality_flag = "moderate_curve_fit"
            else:
                quality_flag = "good_curve_fit"
        elif np.isfinite(row.get("zeta_envelope", np.nan)):
            z = float(row["zeta_envelope"])
            method = "exponential envelope"
            quality_flag = "envelope_fit"
        elif np.isfinite(row.get("zeta", np.nan)):
            z = float(row["zeta"])
            method = "log decrement"
            quality_flag = "log_decrement_fit"
        zeta_used.append(z)
        methods.append(method)
        quality_flags.append(quality_flag)
    df["zeta_used"] = zeta_used
    df["identification_method"] = methods
    df["fit_quality_flag"] = quality_flags
    return df



def save_analysis_tables(run_df: pd.DataFrame, summary: pd.DataFrame, damping_fit: pd.DataFrame, out_dir: Path):
    """Save analysis CSV and LaTeX tables."""
    cols = [c for c in [
        "load_label", "file", "extrema_basis", "zeta_used", "zeta_curvefit",
        "zeta_envelope", "zeta", "r_squared_fit", "identification_method", "fit_quality_flag"
    ] if c in run_df.columns]
    run_df[cols].to_csv(out_dir / "identification_quality_table.csv", index=False)

    try:
        summary.to_latex(out_dir / "free_decay_summary_table.tex", index=False, escape=False)
    except Exception as exc:
        print(f"  ⚠ Could not write LaTeX table: {exc}")

    print("  → identification_quality_table.csv")
    print("  → free_decay_summary_table.tex")


# ============================================================
# PLOT 7: Full-curve 2nd-order fit demonstration for each load
# ============================================================
def plot_curvefit_demos(results, metrics_list, omega_n_rad, out_path):
    """Show one representative run per load with the 2nd-order analytical fit."""
    if omega_n_rad is None:
        return
    fig, axes = plt.subplots(2, 3, figsize=(14, 8), constrained_layout=True)
    fig.suptitle("Second-order free-decay fits (fixed ω_n from open circuit)",
                 fontweight="bold", fontsize=14)
    axes_flat = axes.flatten()

    for idx, load_label in enumerate(LOAD_ORDER):
        ax = axes_flat[idx]
        color = LOAD_COLORS[load_label]

        # Find best run (highest R²)
        best_m = None
        best_trim = None
        best_r2 = -1
        for m in metrics_list:
            if m.load_label == load_label and not np.isnan(m.zeta_curvefit):
                if m.r_squared_fit > best_r2:
                    for fname, trim in results[load_label]:
                        if fname == m.file:
                            best_m = m
                            best_trim = trim
                            best_r2 = m.r_squared_fit
                            break

        if best_m is None or best_trim is None:
            ax.set_title(f"{load_label}\n(no valid fit)")
            continue

        # Plot measured decay
        tt = best_trim.t[best_trim.start_idx:best_trim.settle_idx + 1] - best_trim.t[best_trim.release_idx]
        yy = best_trim.x_rel[best_trim.start_idx:best_trim.settle_idx + 1]
        ax.plot(tt, yy, color=color, alpha=0.8, lw=1.2, label="Measured")

        # Plot analytical fit
        release_t = float(best_trim.t[best_trim.release_idx])
        end_t = float(best_trim.t[best_trim.settle_idx])
        mask = (best_trim.t >= release_t) & (best_trim.t <= end_t)
        ta = best_trim.t[mask] - release_t
        xa = best_trim.x_rel[mask]

        # Re-fit to get x0
        try:
            def _model(t, x0, zeta):
                return _second_order_decay(t, x0, zeta, omega_n_rad)
            popt, _ = curve_fit(_model, ta, xa, p0=[xa[0], 0.5],
                                bounds=([0, 0.01], [50, 5.0]), maxfev=10000)
            t_fit = np.linspace(0, ta[-1], 500)
            ax.plot(t_fit, _model(t_fit, *popt), "k--", lw=1.5, alpha=0.8,
                    label=f"ζ = {popt[1]:.3f}")
        except Exception:
            pass

        ax.axhline(0, color="0.4", lw=0.6)
        regime = "underdamped" if best_m.zeta_curvefit < 1 else "overdamped"
        ax.set_title(f"{load_label}  ζ = {best_m.zeta_curvefit:.3f} ({regime})\n"
                     f"R² = {best_m.r_squared_fit:.3f}", fontsize=10)
        ax.set_xlabel("t [s]")
        ax.set_ylabel("Δx [cm]")
        ax.legend(fontsize=8, loc="upper right")

    fig.savefig(out_path)
    plt.close(fig)
    print(f"  → {out_path.name}")


# ============================================================
# Summary table builder
# ============================================================
def build_summary_table(run_df: pd.DataFrame) -> pd.DataFrame:
    def _fmt(series, decimals=3):
        """Format mean ± std, handling cases with 0 or 1 valid values."""
        s = series.dropna()
        if len(s) == 0:
            return ""
        if len(s) == 1:
            return f"{s.iloc[0]:.{decimals}f}"
        return f"{s.mean():.{decimals}f} ± {s.std(ddof=1):.{decimals}f}"

    rows = []
    for label in LOAD_ORDER:
        sub = run_df[run_df["load_label"] == label].copy()
        if sub.empty:
            continue
        # Best zeta: prefer curve-fit, then envelope, then log-dec
        zeta_best = sub["zeta_curvefit"].copy()
        zeta_best = zeta_best.fillna(sub["zeta_envelope"])
        zeta_best = zeta_best.fillna(sub["zeta"])
        row = {
            "Load": label,
            "Runs": int(len(sub)),
            "R_total [Ω]": sub["r_total_ohm"].dropna().iloc[0] if sub["r_total_ohm"].notna().any() else np.nan,
            "f_d [Hz]": _fmt(sub["freq_hz"]),
            "f_n [Hz]": _fmt(sub["omega_n_hz"]),
            "ζ (best)": _fmt(zeta_best, 4),
            "ζ (curve-fit)": _fmt(sub["zeta_curvefit"], 4),
            "ζ (log-dec)": _fmt(sub["zeta"], 4),
            "c_total [N·s/m]": _fmt(sub["c_total"], 2),
            "Settling [s]": _fmt(sub["settling_time_s"], 2),
            "Energy [J]": _fmt(sub["energy_J"], 4),
            "Peak P [W]": _fmt(sub["peak_power_W"]),
        }
        rows.append(row)
    return pd.DataFrame(rows)


# ============================================================
# Main
# ============================================================
def main():
    parser = argparse.ArgumentParser(description="Free-decay analysis")

    # This script is intended to live in:
    #   experiments/analysis/02_decay_experiments/decay_analysis.py
    # and read data from:
    #   <repository-root>/experimental_data/decay_experiments/
    SCRIPT_DIR = Path(__file__).resolve().parent
    DEFAULT_OUT_DIR = SCRIPT_DIR / "output"

    parser.add_argument(
        "--base-dir",
        type=str,
        default=None,
        help=(
            "Root folder containing the per-load decay-experiment subfolders. "
            "Defaults to <repository-root>/experimental_data/decay_experiments."
        ),
    )
    parser.add_argument(
        "--output-dir",
        type=str,
        default=None,
        help=(
            "Folder for generated figures/tables. "
            "Defaults to ./output next to this script."
        ),
    )
    args = parser.parse_args()

    REPOSITORY_ROOT = None if args.base_dir else find_repository_root(SCRIPT_DIR)
    BASE_DIR = Path(args.base_dir).expanduser() if args.base_dir else experimental_data_dir(SCRIPT_DIR, "decay_experiments")
    OUT_DIR = Path(args.output_dir).expanduser() if args.output_dir else DEFAULT_OUT_DIR
    BASE_DIR = BASE_DIR.resolve()
    OUT_DIR = OUT_DIR.resolve()
    OUT_DIR.mkdir(parents=True, exist_ok=True)

    print(f"Script directory : {SCRIPT_DIR}")
    print(f"Repository root : {REPOSITORY_ROOT if REPOSITORY_ROOT is not None else 'not used (--base-dir provided)'}")
    print(f"Data directory   : {BASE_DIR}")
    print(f"Output directory : {OUT_DIR}")

    if not BASE_DIR.exists():
        print(f"ERROR: Data directory does not exist: {BASE_DIR}")
        return

    csvs_by_load = list_csvs_by_load(BASE_DIR)
    total_files = sum(len(v) for v in csvs_by_load.values())
    print(f"Found {total_files} CSV files across {sum(1 for v in csvs_by_load.values() if v)} load folders.\n")

    if total_files == 0:
        print("ERROR: No CSV files found. Expected per-load folders such as open_circuit, 19.7ohm, 9.8ohm, 5ohm, 3.2ohm, and 2ohm.")
        return

    # ================================================================
    # PASS 1: Process all runs with peak-based methods
    # ================================================================
    all_results: Dict[str, List[Tuple[str, TrimResult]]] = {k: [] for k in LOAD_ORDER}
    run_metrics: List[RunMetrics] = []

    for load_label in LOAD_ORDER:
        info = LOAD_INFO[load_label]
        for file_path in csvs_by_load[load_label]:
            try:
                df = pd.read_csv(file_path)
                trim = detect_trim_window(df)
                metrics = extract_decay_metrics(
                    trim, load_label, file_path.name,
                    info["r_ext"], info["r_total"],
                )
                all_results[load_label].append((file_path.name, trim))
                run_metrics.append(metrics)
            except Exception as e:
                print(f"  ⚠ Failed to process {file_path.name}: {e}")

    print(f"Pass 1 complete: {len(run_metrics)} runs processed (peak-based).\n")

    # ================================================================
    # Extract ω_n from open-circuit runs
    # ================================================================
    oc_omega_n = [m.omega_n_hz for m in run_metrics
                  if m.load_label == "Open circuit" and not np.isnan(m.omega_n_hz)]
    if oc_omega_n:
        omega_n_hz_ref = float(np.median(oc_omega_n))
        omega_n_rad_ref = 2 * np.pi * omega_n_hz_ref
        print(f"Reference ω_n from open-circuit: {omega_n_hz_ref:.4f} Hz "
              f"({omega_n_rad_ref:.3f} rad/s, T_n = {1/omega_n_hz_ref:.3f} s)")
    else:
        print("WARNING: No valid ω_n from open-circuit runs. Cannot do full-curve fitting.")
        omega_n_rad_ref = None

    # ================================================================
    # PASS 2: Full-curve fitting with fixed ω_n for ALL runs
    # ================================================================
    if omega_n_rad_ref is not None:
        print("\nPass 2: Full-curve fitting with fixed ω_n...")
        for i, m in enumerate(run_metrics):
            # Find the corresponding TrimResult
            trim_match = None
            for fname, trim in all_results[m.load_label]:
                if fname == m.file:
                    trim_match = trim
                    break
            if trim_match is None:
                continue

            t = trim_match.t
            x_rel = trim_match.x_rel
            release_t = float(t[trim_match.release_idx])
            end_t = float(t[trim_match.settle_idx])
            mask = (t >= release_t) & (t <= end_t)
            ta = t[mask] - release_t
            xa = x_rel[mask]

            if len(ta) < 10:
                continue

            zeta_cf, fn_cf, c_cf, fd_cf, r2 = fit_full_curve_zeta(
                ta, xa, omega_n_rad_ref
            )

            m.zeta_curvefit = zeta_cf
            m.r_squared_fit = r2

            # Keep c_total and omega_n consistent with the same damping metric
            # used in the exported summary table.
            if not np.isnan(zeta_cf):
                if np.isnan(m.zeta):
                    m.zeta = zeta_cf
                if np.isnan(m.zeta_envelope):
                    m.zeta_envelope = zeta_cf
                m.omega_n_hz = fn_cf
                m.c_total = c_cf
                if np.isnan(m.freq_hz) and not np.isnan(fd_cf):
                    m.freq_hz = fd_cf

        # Count successes
        n_cf = sum(1 for m in run_metrics if not np.isnan(m.zeta_curvefit))
        print(f"Pass 2 complete: {n_cf}/{len(run_metrics)} runs fitted successfully.\n")

    # Build DataFrame
    run_df = pd.DataFrame([{
        k: v for k, v in m.__dict__.items()
        if k not in ("peak_amplitudes", "peak_times")
    } for m in run_metrics])
    run_df = assign_identification_quality(run_df)

    # ---- Generate all plots ----
    print("Generating plots...")
    plot_translation_by_load(all_results, OUT_DIR / "fig_decay_translation_by_load.png")
    plot_overlay_mean_traces(all_results, OUT_DIR / "fig_decay_overlay_means.png")
    plot_power_by_load(all_results, OUT_DIR / "fig_decay_power_by_load.png")
    plot_envelope_fits(all_results, run_metrics, OUT_DIR / "fig_envelope_fits.png")
    plot_curvefit_demos(all_results, run_metrics, omega_n_rad_ref, OUT_DIR / "fig_curvefit_fits.png")
    plot_damping_and_frequency_vs_load(run_df, OUT_DIR / "fig_summary_metrics.png")
    damping_table, damping_fit = plot_damping_decomposition(run_df, OUT_DIR / "fig_damping_decomposition.png")
    plot_core_free_decay_figure(all_results, run_df, OUT_DIR / "fig_free_decay_core_validation.png")

    # ---- Summary table ----
    summary = build_summary_table(run_df)
    print("\n" + "=" * 100)
    print("SUMMARY TABLE")
    print("=" * 100)
    print(summary.to_string(index=False))
    print("=" * 100 + "\n")

    # ---- Save CSVs and analysis tables ----
    run_df.to_csv(OUT_DIR / "run_metrics.csv", index=False)
    summary.to_csv(OUT_DIR / "summary_table.csv", index=False)
    save_analysis_tables(run_df, summary, damping_fit, OUT_DIR)
    print(f"\nAll outputs saved to: {OUT_DIR}")
    for f in sorted(OUT_DIR.glob("*")):
        print(f"  {f.name}")


if __name__ == "__main__":
    main()