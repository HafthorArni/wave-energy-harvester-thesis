#!/usr/bin/env python3
"""
Frequency-response and harmonic analysis for the internal wave-energy-harvester.

Place this script at:
    experiments/analysis/04_frequency_sweep/analyze_frequency_response.py

It analyzes both campaigns:
    <repository-root>/experimental_data/frequency_sweep/                 (variable-amplitude sweep)
    <repository-root>/experimental_data/frequency_sweep_same_amplitude/  (constant-amplitude sweep)

and writes results to:
    experiments/analysis/04_frequency_sweep/output/

The outputs include a frequency-response comparison against an SDOF reference,
a constant-amplitude harmonic-content summary, a power-versus-reconstructed-
velocity check, and representative waveform/FFT diagnostics.

Dependencies: numpy, pandas, matplotlib, scipy.
"""

from __future__ import annotations

import math
import re
import warnings
from dataclasses import dataclass
from pathlib import Path
import sys
from typing import Dict, Iterable, List, Optional, Sequence, Tuple

import numpy as np
import pandas as pd

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib.ticker import MultipleLocator, MaxNLocator

try:
    from scipy.optimize import curve_fit
    HAS_SCIPY = True
except ImportError:
    HAS_SCIPY = False



# Shared repository-relative path discovery.
_ANALYSIS_DIR_FOR_IMPORT = Path(__file__).resolve().parents[1]
if str(_ANALYSIS_DIR_FOR_IMPORT) not in sys.path:
    sys.path.insert(0, str(_ANALYSIS_DIR_FOR_IMPORT))
from path_helpers import experimental_data_dir, find_repository_root

# =============================================================================
# User settings
# =============================================================================

# Reference parameters from the free-decay analysis. Update if the
# decay identification changes. These are used only for predicted reference
# curves and consistency checks; the analysis does not depend on them.
FN_HZ_REF = 0.83          # open-circuit fitted natural frequency
ZETA_LOADED_REF = 0.2945  # damping ratio at the 9.8 Ohm load used in the sweep
KEMF_REF_VS_PER_M = 12.70 # adopted multi-amplitude voltage--speed value

# Generator electrical configuration during these experiments.
# Three coils in parallel, bypass mode, R_ext = 9.8 Ohm + R_shunt = 0.2 Ohm.
RCOIL_PER_COIL_OHM = 9.1
N_COILS_PARALLEL = 3
RCOIL_EFF_OHM = RCOIL_PER_COIL_OHM / N_COILS_PARALLEL  # ~3.03 Ohm

# Analysis settings
HARMONICS = (1, 2, 3, 4, 5)
TRANSIENT_REJECT_CYCLES = 2.0
END_TRIM_CYCLES = 0.10
MIN_SAMPLES = 20
FFT_SEARCH_BINS = 2

# Plot settings
FIG_DPI = 200
plt.rcParams.update({
    "figure.dpi": FIG_DPI,
    "savefig.dpi": FIG_DPI,
    "font.size": 10,
    "axes.grid": True,
    "grid.alpha": 0.28,
    "axes.spines.top": False,
    "axes.spines.right": False,
    "legend.frameon": True,
    "legend.framealpha": 0.92,
})

# Colour scheme used consistently across figures
C_CONST = "#1f77b4"   # constant-amplitude (~A=0.4 m off-resonance branch)
C_VAR   = "#d97706"   # variable-amplitude (full range including peak)
C_PRED  = "#2ca02c"   # SDOF prediction
C_FN    = "#7f7f7f"   # natural frequency marker


# =============================================================================
# File discovery and general utilities
# =============================================================================

@dataclass
class RunPair:
    campaign: str
    folder: Path
    gen_path: Path
    sim_path: Path
    timestamp: str
    folder_amplitude_cmd_m: float
    folder_period_s: float


def find_experiment_root(script_dir: Path) -> Path:
    return find_repository_root(script_dir)


def safe_read_csv(path: Path) -> pd.DataFrame:
    try:
        return pd.read_csv(path)
    except pd.errors.ParserError:
        return pd.read_csv(path, engine="python")


def first_existing_col(df: pd.DataFrame, names: Iterable[str]) -> Optional[str]:
    for name in names:
        if name in df.columns:
            return name
    return None


def numeric_array(df: pd.DataFrame, col: str) -> np.ndarray:
    return pd.to_numeric(df[col], errors="coerce").to_numpy(dtype=float)


def median_col(df: pd.DataFrame, names: Iterable[str], fallback: float = np.nan) -> float:
    col = first_existing_col(df, names)
    if col is None:
        return float(fallback)
    s = pd.to_numeric(df[col], errors="coerce").dropna()
    if s.empty:
        return float(fallback)
    return float(s.median())


def time_seconds(df: pd.DataFrame, kind: str) -> np.ndarray:
    if kind == "sim":
        candidates = ["recv_unix_ms", "pc_recv_unix_ms", "sim_t_s"]
    else:
        candidates = ["pc_recv_unix_ms", "recv_unix_ms", "device_t_ms"]
    col = first_existing_col(df, candidates)
    if col is None:
        return np.arange(len(df), dtype=float)
    raw = numeric_array(df, col)
    t = raw / 1000.0 if "ms" in col else raw.astype(float)
    if np.isfinite(t).any():
        t = t - np.nanmin(t)
    return t


def finite_xy(t: np.ndarray, y: np.ndarray) -> Tuple[np.ndarray, np.ndarray]:
    m = np.isfinite(t) & np.isfinite(y)
    t, y = t[m], y[m]
    if len(t) > 1:
        order = np.argsort(t)
        t, y = t[order], y[order]
        keep = np.r_[True, np.diff(t) > 0]
        t, y = t[keep], y[keep]
    return t, y


def remove_linear_trend(t: np.ndarray, y: np.ndarray) -> np.ndarray:
    t, y = finite_xy(t, y)
    if len(t) < 3:
        return y - np.nanmean(y)
    x = t - t[0]
    try:
        p = np.polyfit(x, y, deg=1)
        return y - np.polyval(p, x)
    except Exception:
        return y - np.nanmean(y)


def trim_window(t: np.ndarray, y: np.ndarray, period_s: float) -> Tuple[np.ndarray, np.ndarray]:
    t, y = finite_xy(t, y)
    if len(t) < MIN_SAMPLES or not np.isfinite(period_s) or period_s <= 0:
        return t, y
    t_start = np.nanmin(t) + TRANSIENT_REJECT_CYCLES * period_s
    t_end = np.nanmax(t) - END_TRIM_CYCLES * period_s
    if t_end <= t_start:
        return t, y
    m = (t >= t_start) & (t <= t_end)
    if m.sum() < MIN_SAMPLES:
        return t, y
    return t[m], y[m]


def extract_timestamp(path: Path) -> Optional[str]:
    m = re.search(r"(20\d{2}-\d{2}-\d{2}T\d{2}-\d{2}-\d{2})", path.name)
    return m.group(1) if m else None


def parse_folder_amplitude_period(folder: Path) -> Tuple[float, float]:
    text = folder.name
    pats = [r"(?P<A>[0-9.]+)A_(?P<T>[0-9.]+)T", r"A(?P<A>[0-9.]+)_T(?P<T>[0-9.]+)"]
    for pat in pats:
        m = re.search(pat, text)
        if m:
            return float(m.group("A")), float(m.group("T"))
    return np.nan, np.nan


def discover_pairs(root: Path) -> List[RunPair]:
    data_root = experimental_data_dir(root)
    specs = [
        ("variable_amplitude", data_root / "frequency_sweep"),
        ("constant_amplitude", data_root / "frequency_sweep_same_amplitude"),
    ]
    pairs: List[RunPair] = []
    for campaign, folder in specs:
        if not folder.is_dir():
            print(f"Warning: missing {folder}")
            continue
        for leaf in sorted([p for p in folder.rglob("*") if p.is_dir()]):
            gen_files = sorted(leaf.glob("wave_genmon*.csv"))
            sim_files = sorted(leaf.glob("wave_sim*.csv"))
            if not gen_files or not sim_files:
                continue
            sim_by_ts = {extract_timestamp(p): p for p in sim_files if extract_timestamp(p)}
            a_folder, t_folder = parse_folder_amplitude_period(leaf)
            for gen in gen_files:
                ts = extract_timestamp(gen)
                if not ts:
                    continue
                sim = sim_by_ts.get(ts)
                if sim is None:
                    continue
                pairs.append(RunPair(
                    campaign=campaign, folder=leaf,
                    gen_path=gen, sim_path=sim, timestamp=ts,
                    folder_amplitude_cmd_m=a_folder,
                    folder_period_s=t_folder,
                ))
    pairs.sort(key=lambda r: (r.campaign, r.folder_period_s, r.timestamp))
    return pairs


# =============================================================================
# Per-run amplitude, FFT, and FRF helpers
# =============================================================================

def cycle_half_peak_to_peak(t: np.ndarray, y: np.ndarray, period_s: float) -> Tuple[float, float, int]:
    """Median half peak-to-peak amplitude per cycle (robust to slow drift)."""
    t, y = finite_xy(t, y)
    if len(t) < MIN_SAMPLES or not np.isfinite(period_s) or period_s <= 0:
        return np.nan, np.nan, 0
    y_d = remove_linear_trend(t, y)
    cycle_idx = np.floor((t - t[0]) / period_s).astype(int)
    amps = []
    for c in np.unique(cycle_idx):
        yc = y_d[cycle_idx == c]
        if len(yc) < 4:
            continue
        amps.append(0.5 * (np.nanmax(yc) - np.nanmin(yc)))
    amps = np.asarray(amps, dtype=float)
    amps = amps[np.isfinite(amps)]
    if len(amps) == 0:
        return np.nan, np.nan, 0
    med = np.nanmedian(amps)
    if np.isfinite(med) and med > 0:
        good = (amps > 0.5 * med) & (amps < 1.5 * med)
        if good.sum() >= max(2, len(amps) // 2):
            amps = amps[good]
    return float(np.nanmedian(amps)), float(np.nanstd(amps, ddof=1) if len(amps) > 1 else 0.0), int(len(amps))


def rms_value(t: np.ndarray, y: np.ndarray, detrend: bool = True) -> float:
    t, y = finite_xy(t, y)
    if len(y) == 0:
        return np.nan
    yd = remove_linear_trend(t, y) if detrend else y
    return float(np.sqrt(np.nanmean(yd ** 2)))


def fft_harmonic_amplitudes(
    t: np.ndarray, y: np.ndarray, period_s: float,
    harmonics: Sequence[int] = HARMONICS,
) -> Dict[str, float]:
    """Peak-amplitude harmonic content via Hann-windowed FFT."""
    out: Dict[str, float] = {f"h{k}_amp": np.nan for k in harmonics}
    out.update({f"h{k}_freq": np.nan for k in harmonics})
    out["sample_rate_hz"] = np.nan
    out["thd"] = np.nan
    t, y = finite_xy(t, y)
    if len(t) < MIN_SAMPLES or not np.isfinite(period_s) or period_s <= 0:
        return out
    y = remove_linear_trend(t, y)
    dt = np.nanmedian(np.diff(t))
    if not np.isfinite(dt) or dt <= 0:
        return out
    fs = 1.0 / dt
    t_uniform = np.arange(t[0], t[-1], dt)
    if len(t_uniform) < MIN_SAMPLES:
        return out
    y_uniform = np.interp(t_uniform, t, y)
    y_uniform = y_uniform - np.nanmean(y_uniform)
    w = np.hanning(len(y_uniform))
    if np.sum(w) <= 0:
        return out
    yf = np.fft.rfft(y_uniform * w)
    freqs = np.fft.rfftfreq(len(y_uniform), d=dt)
    amps = 2.0 * np.abs(yf) / np.sum(w)
    f0 = 1.0 / period_s
    out["sample_rate_hz"] = float(fs)
    for k in harmonics:
        target = k * f0
        idx0 = int(np.argmin(np.abs(freqs - target)))
        lo = max(1, idx0 - FFT_SEARCH_BINS)
        hi = min(len(freqs) - 1, idx0 + FFT_SEARCH_BINS)
        if hi < lo:
            continue
        loc = lo + int(np.argmax(amps[lo:hi + 1]))
        out[f"h{k}_amp"] = float(amps[loc])
        out[f"h{k}_freq"] = float(freqs[loc])
    h1 = out.get("h1_amp", np.nan)
    if np.isfinite(h1) and h1 > 0:
        others = [out.get(f"h{k}_amp", np.nan) for k in harmonics if k >= 2]
        others = np.asarray([x for x in others if np.isfinite(x)], dtype=float)
        if len(others):
            out["thd"] = float(np.sqrt(np.sum(others ** 2)) / h1)
    return out


def frf_relative_transmissibility(freq_hz, fn_hz: float = FN_HZ_REF,
                                  zeta: float = ZETA_LOADED_REF) -> np.ndarray:
    """SDOF base-excitation relative-displacement transmissibility:
       X / A = r^2 / sqrt((1 - r^2)^2 + (2 zeta r)^2)
    """
    f = np.asarray(freq_hz, dtype=float)
    r = f / fn_hz
    H = (r ** 2) / np.sqrt((1.0 - r ** 2) ** 2 + (2.0 * zeta * r) ** 2)
    return H if np.ndim(freq_hz) else float(H)


def analyze_pair(pair: RunPair) -> Dict[str, float | str]:
    gen = safe_read_csv(pair.gen_path)
    sim = safe_read_csv(pair.sim_path)

    period_s = median_col(gen, ["period_cmd_s"], fallback=pair.folder_period_s)
    if not np.isfinite(period_s):
        period_s = median_col(sim, ["wave_period_s", "sweep_period_s"], fallback=pair.folder_period_s)
    amp_cmd_m = median_col(gen, ["amplitude_cmd_m"], fallback=pair.folder_amplitude_cmd_m)
    if not np.isfinite(amp_cmd_m):
        amp_cmd_m = median_col(sim, ["wave_amplitude_m"], fallback=pair.folder_amplitude_cmd_m)

    rload = median_col(gen, ["rload_ohm"], fallback=np.nan)
    rshunt = median_col(gen, ["rshunt_ohm"], fallback=0.2)
    rtot_load = rload + rshunt if np.isfinite(rload) and np.isfinite(rshunt) else np.nan
    # Total electrical resistance seen by the generator including parallel coils.
    rcircuit = RCOIL_EFF_OHM + rtot_load if np.isfinite(rtot_load) else np.nan

    t_sim = time_seconds(sim, "sim")
    t_gen = time_seconds(gen, "gen")

    y_base = numeric_array(sim, "displayed_position_m")
    y_car = numeric_array(gen, "translation_cm") / 100.0 if "translation_cm" in gen.columns else np.full(len(gen), np.nan)
    vgen = numeric_array(gen, "vgen_inst") if "vgen_inst" in gen.columns else np.full(len(gen), np.nan)

    tb, base_trim = trim_window(t_sim, y_base, period_s)
    tc, car_trim = trim_window(t_gen, y_car, period_s)
    tv, vgen_trim = trim_window(t_gen, vgen, period_s)

    base_amp, base_amp_sd, base_cycles = cycle_half_peak_to_peak(tb, base_trim, period_s)
    car_amp, car_amp_sd, car_cycles = cycle_half_peak_to_peak(tc, car_trim, period_s)

    base_fft = fft_harmonic_amplitudes(tb, base_trim, period_s)
    car_fft = fft_harmonic_amplitudes(tc, car_trim, period_s)
    volt_fft = fft_harmonic_amplitudes(tv, vgen_trim, period_s)

    p_col = first_existing_col(gen, ["p_bypass", "p_rect"])
    if p_col is not None:
        p_raw = numeric_array(gen, p_col)
        tg2, p_trim = trim_window(time_seconds(gen, "gen"), p_raw, period_s)
        p_mean_w = float(np.nanmean(p_trim)) if len(p_trim) else np.nan
    else:
        p_mean_w = np.nan

    vgen_rms_from_inst = rms_value(tv, vgen_trim, detrend=True)
    if not np.isfinite(p_mean_w) and np.isfinite(vgen_rms_from_inst) and np.isfinite(rtot_load) and rtot_load > 0:
        p_mean_w = vgen_rms_from_inst ** 2 / rtot_load

    f0 = 1.0 / period_s if period_s > 0 else np.nan

    out: Dict[str, float | str] = {
        "campaign": pair.campaign,
        "folder": pair.folder.name,
        "timestamp": pair.timestamp,
        "period_s": period_s,
        "forcing_frequency_hz": f0,
        "amplitude_cmd_m": amp_cmd_m,
        "rload_ohm": rload,
        "rshunt_ohm": rshunt,
        "rtot_load_ohm": rtot_load,
        "rcircuit_ohm": rcircuit,
        "base_amp_p2p_m": base_amp,
        "base_amp_p2p_sd_m": base_amp_sd,
        "carriage_amp_p2p_m": car_amp,
        "carriage_amp_p2p_sd_m": car_amp_sd,
        "transmissibility_p2p": car_amp / base_amp if np.isfinite(base_amp) and base_amp > 0 else np.nan,
        "power_mean_w": p_mean_w,
        "vgen_rms_from_inst_v": vgen_rms_from_inst,
    }

    for prefix, fft in [("base", base_fft), ("carriage", car_fft), ("vgen", volt_fft)]:
        out[f"{prefix}_thd"] = fft.get("thd", np.nan)
        for k in HARMONICS:
            out[f"{prefix}_h{k}_amp"] = fft.get(f"h{k}_amp", np.nan)
            out[f"{prefix}_h{k}_freq_hz"] = fft.get(f"h{k}_freq", np.nan)

    # Harmonic transmissibility and harmonic carriage velocity (for fig_04 cross-check)
    v_rms2_sum = 0.0
    for k in HARMONICS:
        xb = out.get(f"base_h{k}_amp", np.nan)
        xc = out.get(f"carriage_h{k}_amp", np.nan)
        freq = k * f0 if np.isfinite(f0) else np.nan
        out[f"h{k}_measured_transmissibility"] = (
            xc / xb if np.isfinite(xb) and xb > 0 and np.isfinite(xc) else np.nan
        )
        if np.isfinite(xc) and np.isfinite(freq):
            # For sinusoidal displacement amplitude X: velocity RMS = 2*pi*f*X/sqrt(2)
            v_rms_k = 2.0 * math.pi * freq * xc / math.sqrt(2.0)
            v_rms2_sum += v_rms_k ** 2
    out["harmonic_velocity_rms_sum_mps"] = math.sqrt(v_rms2_sum) if v_rms2_sum > 0 else np.nan
    return out


def summarize_by_period(df: pd.DataFrame, campaign: str) -> pd.DataFrame:
    sub = df[df["campaign"] == campaign].copy()
    if sub.empty:
        return pd.DataFrame()
    numeric_cols = [
        "amplitude_cmd_m", "base_amp_p2p_m", "carriage_amp_p2p_m",
        "transmissibility_p2p", "power_mean_w", "vgen_rms_from_inst_v",
        "harmonic_velocity_rms_sum_mps", "base_thd", "carriage_thd",
    ] + [f"h{k}_measured_transmissibility" for k in HARMONICS] \
      + [f"carriage_h{k}_amp" for k in HARMONICS]
    rows = []
    for period, g in sub.groupby("period_s", sort=True):
        row = {"campaign": campaign, "period_s": period, "n_runs": len(g),
               "forcing_frequency_hz": 1.0 / period}
        for col in numeric_cols:
            if col in g.columns:
                row[f"{col}_mean"] = float(pd.to_numeric(g[col], errors="coerce").mean())
                row[f"{col}_sd"] = float(pd.to_numeric(g[col], errors="coerce").std(ddof=1)) if len(g) > 1 else 0.0
        rows.append(row)
    return pd.DataFrame(rows)


# =============================================================================
# SDOF fit to the FRF data (independent identification of fn and zeta)
# =============================================================================

def sdof_fit(freqs: np.ndarray, H_meas: np.ndarray) -> Optional[Dict[str, float]]:
    """Fit X/A = r^2 / sqrt((1 - r^2)^2 + (2 zeta r)^2) with r = f / fn.

    Returns None if scipy is unavailable or the fit fails.
    """
    if not HAS_SCIPY:
        return None
    f = np.asarray(freqs, dtype=float)
    H = np.asarray(H_meas, dtype=float)
    m = np.isfinite(f) & np.isfinite(H) & (H > 0)
    if m.sum() < 4:
        return None
    f = f[m]; H = H[m]

    def model(f, fn, zeta):
        r = f / fn
        return r ** 2 / np.sqrt((1 - r ** 2) ** 2 + (2 * zeta * r) ** 2)

    try:
        popt, pcov = curve_fit(
            model, f, H, p0=[FN_HZ_REF, ZETA_LOADED_REF],
            bounds=([0.4, 0.05], [1.5, 0.9]),
            maxfev=10000,
        )
        perr = np.sqrt(np.diag(pcov))
        return {
            "fn_hz": float(popt[0]),
            "fn_hz_sd": float(perr[0]) if np.isfinite(perr[0]) else float("nan"),
            "zeta": float(popt[1]),
            "zeta_sd": float(perr[1]) if np.isfinite(perr[1]) else float("nan"),
            "n_points": int(len(f)),
        }
    except Exception:
        return None


def power_velocity_slope_fit(v_rms_sq: np.ndarray, p_mean: np.ndarray) -> Optional[Dict[str, float]]:
    """Fit P = k * v_rms^2 (zero intercept). Returns slope and implied K_emf."""
    if not HAS_SCIPY:
        # numpy lstsq fallback
        x = np.asarray(v_rms_sq, dtype=float)
        y = np.asarray(p_mean, dtype=float)
        m = np.isfinite(x) & np.isfinite(y) & (x > 0)
        if m.sum() < 3:
            return None
        x = x[m]; y = y[m]
        slope = np.sum(x * y) / np.sum(x * x)
        return {"slope_w_per_m2s2": float(slope), "slope_sd": float("nan"), "n_points": int(len(x))}
    x = np.asarray(v_rms_sq, dtype=float)
    y = np.asarray(p_mean, dtype=float)
    m = np.isfinite(x) & np.isfinite(y) & (x > 0)
    if m.sum() < 3:
        return None
    x = x[m]; y = y[m]
    try:
        popt, pcov = curve_fit(lambda x, k: k * x, x, y, p0=[10.0])
        return {
            "slope_w_per_m2s2": float(popt[0]),
            "slope_sd": float(np.sqrt(np.diag(pcov))[0]),
            "n_points": int(len(x)),
        }
    except Exception:
        return None


# =============================================================================
# Plotting
# =============================================================================

def savefig(fig: plt.Figure, path: Path) -> None:
    fig.tight_layout()
    fig.savefig(path, bbox_inches="tight")
    plt.close(fig)


def add_errorbar(ax, x, y, yerr=None, **kw):
    return ax.errorbar(x, y, yerr=yerr, capsize=3, **kw)


def carriage_plot_segment(pair: RunPair, n_cycles: float = 10.0, start_cycles: float = 0.0):
    gen = safe_read_csv(pair.gen_path)
    if "translation_cm" not in gen.columns:
        return np.array([]), np.array([]), pair.folder_period_s
    period_s = median_col(gen, ["period_cmd_s"], fallback=pair.folder_period_s)
    if not np.isfinite(period_s) or period_s <= 0:
        period_s = pair.folder_period_s
    t = time_seconds(gen, "gen")
    y = numeric_array(gen, "translation_cm") / 100.0
    t, y = finite_xy(t, y)
    if len(t) < MIN_SAMPLES:
        return np.array([]), np.array([]), period_s
    t0 = np.nanmin(t) + start_cycles * period_s
    t1 = t0 + n_cycles * period_s
    if t1 > np.nanmax(t):
        t1 = np.nanmax(t)
    m = (t >= t0) & (t <= t1)
    if m.sum() < MIN_SAMPLES:
        t0 = max(np.nanmin(t), np.nanmax(t) - n_cycles * period_s)
        t1 = np.nanmax(t)
        m = (t >= t0) & (t <= t1)
    ts = t[m]; ys = y[m]
    if len(ts) < MIN_SAMPLES:
        return np.array([]), np.array([]), period_s
    ys_d = remove_linear_trend(ts, ys)
    x_cycles = (ts - ts[0]) / period_s
    return x_cycles, ys_d, period_s


def harmonic_reconstruction_one_cycle(pair: RunPair, bins: int = 400):
    x_cycles, y, period_s = carriage_plot_segment(pair, n_cycles=10.0)
    if len(x_cycles) < MIN_SAMPLES:
        return np.array([]), np.array([]), {}, period_s
    x = np.asarray(x_cycles, dtype=float)
    yy = np.asarray(y, dtype=float)
    m = np.isfinite(x) & np.isfinite(yy)
    cols = [np.ones_like(x[m])]
    for k in HARMONICS:
        cols.append(np.cos(2.0 * np.pi * k * x[m]))
        cols.append(np.sin(2.0 * np.pi * k * x[m]))
    A = np.column_stack(cols)
    try:
        coeff, *_ = np.linalg.lstsq(A, yy[m], rcond=None)
    except np.linalg.LinAlgError:
        return np.array([]), np.array([]), {}, period_s
    x_phase = np.linspace(0.0, 1.0, bins)
    cols_phase = [np.ones_like(x_phase)]
    for k in HARMONICS:
        cols_phase.append(np.cos(2.0 * np.pi * k * x_phase))
        cols_phase.append(np.sin(2.0 * np.pi * k * x_phase))
    y_phase = np.column_stack(cols_phase) @ coeff
    amps = {}
    idx = 1
    for k in HARMONICS:
        amps[k] = float(np.sqrt(coeff[idx] ** 2 + coeff[idx + 1] ** 2))
        idx += 2
    return x_phase, y_phase, amps, period_s


# -----------------------------------------------------------------------------
# fig_03: Constant-amplitude summary
# -----------------------------------------------------------------------------

def plot_constant_summary(s: pd.DataFrame, out_dir: Path) -> None:
    if s.empty:
        return
    x = s["period_s"].to_numpy()

    fig, axs = plt.subplots(2, 2, figsize=(13.2, 7.6), sharex=True)
    xmin = float(np.nanmin(x) - 0.2)
    xmax = float(np.nanmax(x) + 0.2)

    # (a) achieved simulator amplitude
    axs[0, 0].fill_between([xmin, xmax], 0.38, 0.42, color="0.86", alpha=0.85,
                           zorder=0, label=r"$\pm 5\%$ band around 0.4 m")
    axs[0, 0].axhline(0.4, ls="--", lw=1.0, color="0.35", zorder=1)
    add_errorbar(axs[0, 0], x, s["base_amp_p2p_m_mean"],
                 s.get("base_amp_p2p_m_sd", None),
                 marker="o", linestyle="-", color=C_CONST,
                 label="achieved base amplitude")
    axs[0, 0].set_ylim(0.0, 1.0)
    axs[0, 0].set_ylabel("Base amplitude $A$ [m]")
    axs[0, 0].set_title("(a) achieved simulator amplitude")
    axs[0, 0].legend(loc="best")

    # (b) bypass-path power on a zero-based linear axis. A log axis is less
    # useful here because the panel is intended to compare the period-to-period
    # trend rather than orders of magnitude.
    power_mean_w = s["power_mean_w_mean"].to_numpy(dtype=float)
    power_sd_w = s["power_mean_w_sd"].to_numpy(dtype=float) if "power_mean_w_sd" in s else None
    max_power_w = np.nanmax(power_mean_w) if np.isfinite(power_mean_w).any() else np.nan
    power_scale = 1000.0 if np.isfinite(max_power_w) and max_power_w < 1.0 else 1.0
    power_unit = "mW" if power_scale == 1000.0 else "W"
    add_errorbar(axs[0, 1], x, power_scale * power_mean_w,
                 None if power_sd_w is None else power_scale * power_sd_w,
                 marker="o", linestyle="-", color=C_CONST,
                 label="mean bypass-path power")
    axs[0, 1].set_ylim(bottom=0)
    axs[0, 1].yaxis.set_major_locator(MaxNLocator(nbins=5))
    axs[0, 1].set_ylabel(f"Mean bypass-path power [{power_unit}]")
    axs[0, 1].set_title("(b) bypass-path power")
    axs[0, 1].legend(loc="best")

    # (c) carriage half peak-to-peak amplitude in cm
    add_errorbar(axs[1, 0], x, 100.0 * s["carriage_amp_p2p_m_mean"],
                 100.0 * s.get("carriage_amp_p2p_m_sd", 0),
                 marker="o", linestyle="-", color=C_CONST,
                 label="median half peak-to-peak")
    axs[1, 0].set_ylabel("Carriage amplitude $X$ [cm]")
    axs[1, 0].set_xlabel("Forcing period $T$ [s]")
    axs[1, 0].set_title("(c) carriage half peak-to-peak amplitude")
    axs[1, 0].legend(loc="best")

    # (d) transmissibility – fundamental vs peak-to-peak vs SDOF prediction
    f = 1.0 / x
    H_pred = frf_relative_transmissibility(f, FN_HZ_REF, ZETA_LOADED_REF)
    add_errorbar(axs[1, 1], x, s["h1_measured_transmissibility_mean"],
                 s.get("h1_measured_transmissibility_sd", None),
                 marker="o", linestyle="-", color=C_CONST,
                 label="FFT fundamental $X_1/A_1$")
    add_errorbar(axs[1, 1], x, s["transmissibility_p2p_mean"],
                 s.get("transmissibility_p2p_sd", None),
                 marker="s", linestyle="--", color=C_VAR,
                 label="peak-to-peak $X/A$")
    axs[1, 1].plot(x, H_pred, ls=":", color=C_PRED, lw=1.6,
                   label=f"SDOF FRF ($f_n$={FN_HZ_REF:.2f} Hz, $\\zeta$={ZETA_LOADED_REF:.2f})")
    # Shade the harmonic-content gap between the two transmissibility measures.
    axs[1, 1].fill_between(
        x, s["h1_measured_transmissibility_mean"], s["transmissibility_p2p_mean"],
        color="0.85", alpha=0.55, label="harmonic content"
    )
    axs[1, 1].set_ylabel("Transmissibility [-]")
    axs[1, 1].set_xlabel("Forcing period $T$ [s]")
    axs[1, 1].set_title("(d) transmissibility and harmonic content")
    axs[1, 1].legend(loc="best", fontsize=9)

    for ax in axs.ravel():
        ax.set_xlim(xmin, xmax)
        ax.xaxis.set_major_locator(MultipleLocator(0.5))

    fig.suptitle("Constant-amplitude sweep ($A \\approx 0.4$ m, $R_{ext}=9.8\\,\\Omega$)", y=1.00)
    savefig(fig, out_dir / "fig_03_constant_amplitude_summary.png")


# -----------------------------------------------------------------------------
# fig_02: Frequency-response peak figure
# -----------------------------------------------------------------------------

def plot_frequency_response_main(metrics: pd.DataFrame,
                                 summary_const: pd.DataFrame,
                                 summary_var: pd.DataFrame,
                                 out_dir: Path) -> Optional[Dict[str, float]]:
    if summary_const.empty and summary_var.empty:
        return None

    # Use the run-level metrics for the variable-amp fit (3 runs per period
    # gives more points and correct uncertainty handling) but plot the
    # period-mean values for clarity.
    var_runs = metrics[metrics.campaign == "variable_amplitude"].copy()
    fit = sdof_fit(
        var_runs["forcing_frequency_hz"].to_numpy(),
        var_runs["h1_measured_transmissibility"].to_numpy(),
    )

    fig, axs = plt.subplots(2, 1, figsize=(12.5, 8.4), sharex=True,
                            gridspec_kw={"height_ratios": [1, 1]})

    # x-axis range (frequency)
    f_grid = np.linspace(0.05, 1.10, 400)

    # ---- (a) Transmissibility vs frequency ----
    H_decay = frf_relative_transmissibility(f_grid, FN_HZ_REF, ZETA_LOADED_REF)
    axs[0].plot(f_grid, H_decay, color=C_PRED, ls="-", lw=1.6,
                label=f"SDOF prediction (decay: $f_n$={FN_HZ_REF:.2f} Hz, $\\zeta$={ZETA_LOADED_REF:.2f})")

    if fit is not None:
        H_fit = frf_relative_transmissibility(f_grid, fit["fn_hz"], fit["zeta"])
        axs[0].plot(f_grid, H_fit, color="#7f3fbf", ls="--", lw=1.6,
                    label=f"SDOF fit to var-A: $f_n$={fit['fn_hz']:.3f} Hz, $\\zeta$={fit['zeta']:.3f}")

    if not summary_var.empty:
        axs[0].errorbar(
            summary_var["forcing_frequency_hz"],
            summary_var["h1_measured_transmissibility_mean"],
            yerr=summary_var.get("h1_measured_transmissibility_sd", None),
            marker="s", linestyle="None", capsize=3, color=C_VAR, ms=8,
            label="variable-amplitude sweep",
        )
        # annotate amplitude at the variable-amp points whose A is meaningfully
        # different from the constant-A campaign (i.e. the small-A, high-f points
        # that capture the resonance peak). Skip the long-period points where
        # the var-A and const-A markers overlap.
        for _, row in summary_var.iterrows():
            f0 = row["forcing_frequency_hz"]
            if f0 < 0.30:
                continue
            ha, dx, dy = ("left", 7, 3)
            if f0 > 0.45:
                ha, dx, dy = ("center", 0, -16)
            axs[0].annotate(
                f"$A$={row['base_amp_p2p_m_mean']*100:.0f} cm",
                (f0, row["h1_measured_transmissibility_mean"]),
                textcoords="offset points", xytext=(dx, dy),
                fontsize=8, color="0.25", ha=ha,
            )

    if not summary_const.empty:
        axs[0].errorbar(
            summary_const["forcing_frequency_hz"],
            summary_const["h1_measured_transmissibility_mean"],
            yerr=summary_const.get("h1_measured_transmissibility_sd", None),
            marker="o", linestyle="None", capsize=3, color=C_CONST, ms=7,
            label=f"constant-amplitude sweep ($A\\approx 0.4$ m)",
        )

    axs[0].axvline(FN_HZ_REF, color=C_FN, ls=":", lw=1.4, alpha=0.9, zorder=0)

    axs[0].set_ylabel("Fundamental transmissibility $X_1 / A_1$ [-]")
    axs[0].set_title("(a) frequency response: locating the resonance peak")
    axs[0].set_ylim(0, 2.05)
    axs[0].set_xlim(0.0, 1.10)
    # Annotate fn marker just below the top of the axis, clear of the legend
    axs[0].text(FN_HZ_REF + 0.012, 0.18, f"$f_n$ = {FN_HZ_REF:.2f} Hz\n(from decay)",
                color=C_FN, fontsize=9, ha="left", va="bottom")
    axs[0].legend(loc="upper left", fontsize=9, framealpha=0.92)

    # ---- (b) Mean bypass-path power vs frequency ----
    if not summary_var.empty:
        axs[1].errorbar(
            summary_var["forcing_frequency_hz"],
            summary_var["power_mean_w_mean"],
            yerr=summary_var.get("power_mean_w_sd", None),
            marker="s", linestyle="-", capsize=3, color=C_VAR, ms=7,
            label="variable-amplitude sweep",
        )
    if not summary_const.empty:
        axs[1].errorbar(
            summary_const["forcing_frequency_hz"],
            summary_const["power_mean_w_mean"],
            yerr=summary_const.get("power_mean_w_sd", None),
            marker="o", linestyle="-", capsize=3, color=C_CONST, ms=6,
            label=f"constant-amplitude sweep ($A\\approx 0.4$ m)",
        )
    axs[1].axvline(FN_HZ_REF, color=C_FN, ls=":", lw=1.2, alpha=0.8)
    axs[1].set_yscale("log")
    axs[1].set_xlabel("Forcing frequency $f_0$ [Hz]")
    axs[1].set_ylabel("Mean bypass-path power [W]")
    axs[1].set_title("(b) bypass-path power versus forcing frequency")
    axs[1].legend(loc="upper left", fontsize=9)

    # Add a few period markers as text on panel (b) – no broken secondary axis
    for T_mark in [1.2, 1.5, 2.0, 3.0, 5.0]:
        f_mark = 1.0 / T_mark
        if 0.0 < f_mark < 1.10:
            axs[1].annotate(
                f"$T$={T_mark:g}s", xy=(f_mark, axs[1].get_ylim()[0]),
                xytext=(0, 4), textcoords="offset points",
                ha="center", va="bottom", fontsize=8, color="0.4",
            )

    fig.suptitle("Internal harvester frequency response (bypass mode, $R_{ext}=9.8\\,\\Omega$)", y=1.00)
    savefig(fig, out_dir / "fig_02_frequency_response_main.png")
    return fit


# -----------------------------------------------------------------------------
# fig_06: Constant-amplitude carriage shape overlay
# -----------------------------------------------------------------------------

def plot_carriage_overlay(pairs: List[RunPair], metrics: pd.DataFrame, out_dir: Path) -> None:
    run_pairs = sorted([p for p in pairs if p.campaign == "constant_amplitude"],
                       key=lambda p: p.folder_period_s)
    if not run_pairs:
        return
    thd_lookup = {
        (r["folder"], r["timestamp"]): r["carriage_thd"]
        for _, r in metrics.iterrows()
    }
    fig, ax = plt.subplots(figsize=(11.4, 6.0))
    cmap = plt.get_cmap("viridis")
    for idx, pair in enumerate(run_pairs):
        phase, y_rec, _amps, _T = harmonic_reconstruction_one_cycle(pair)
        if not len(phase):
            continue
        thd = thd_lookup.get((pair.folder.name, pair.timestamp), float("nan"))
        col = cmap(idx / max(1, len(run_pairs) - 1))
        label = f"$T$={pair.folder_period_s:g} s   THD={thd*100:.0f}%" if np.isfinite(thd) else f"$T$={pair.folder_period_s:g} s"
        ax.plot(phase, 100.0 * y_rec, lw=2.0, color=col, label=label)

    ax.axhline(0, color="0.7", lw=0.8, zorder=0)
    ax.set_xlim(0, 1)
    ax.set_xlabel("Phase within one forcing cycle [-]")
    ax.set_ylabel("Reconstructed carriage motion [cm]")
    ax.set_title(
        "Constant-amplitude sweep: 1f–5f reconstructed carriage motion\n"
        "Waveform distortion increases at long periods because higher harmonics are amplified"
    )
    ax.grid(True, alpha=0.25)
    ax.legend(loc="center left", bbox_to_anchor=(1.02, 0.5), borderaxespad=0.0)
    savefig(fig, out_dir / "fig_06_constantA_carriage_fft_reconstructed_overlay.png")


# -----------------------------------------------------------------------------
# fig_04: Power vs reconstructed velocity – with linear fit
# -----------------------------------------------------------------------------

def plot_power_vs_velocity(df: pd.DataFrame, out_dir: Path) -> Optional[Dict[str, float]]:
    if df.empty or "harmonic_velocity_rms_sum_mps" not in df.columns:
        return None

    fig, ax = plt.subplots(figsize=(12.5, 6.2))

    x_all = (df["harmonic_velocity_rms_sum_mps"] ** 2).to_numpy()
    y_all = df["power_mean_w"].to_numpy()
    fit = power_velocity_slope_fit(x_all, y_all)

    for campaign, marker, color in [
        ("variable_amplitude", "s", C_VAR),
        ("constant_amplitude", "o", C_CONST),
    ]:
        sub = df[df["campaign"] == campaign].copy()
        if sub.empty:
            continue
        x = sub["harmonic_velocity_rms_sum_mps"] ** 2
        y = sub["power_mean_w"]
        ax.scatter(x, y, marker=marker, color=color, alpha=0.45,
                   s=42, label=f"{campaign.replace('_', '-')} runs",
                   edgecolors="none")
        grouped = sub.groupby("period_s", sort=True).agg(
            v_mean=("harmonic_velocity_rms_sum_mps", "mean"),
            p_mean=("power_mean_w", "mean"),
            p_sd=("power_mean_w", "std"),
        ).reset_index()
        ax.errorbar(grouped["v_mean"] ** 2, grouped["p_mean"],
                    yerr=grouped["p_sd"].fillna(0),
                    marker=marker, linestyle="-", capsize=3,
                    color=color, ms=8, mfc="white", mew=1.6,
                    label=f"{campaign.replace('_', '-')} period means")
        if campaign == "constant_amplitude":
            for _, row in grouped.iterrows():
                ax.annotate(
                    f"$T$={row['period_s']:g}s",
                    (row["v_mean"] ** 2, row["p_mean"]),
                    textcoords="offset points", xytext=(6, -8),
                    fontsize=8, color="0.3",
                )

    fit_label_extras: List[str] = []
    if fit is not None:
        x_line = np.linspace(0, np.nanmax(x_all) * 1.05, 200)
        ax.plot(x_line, fit["slope_w_per_m2s2"] * x_line, "k-", lw=1.4, alpha=0.9,
                label=f"linear fit $P = k\\,v_{{rms}}^2$, $k$={fit['slope_w_per_m2s2']:.2f} W/(m/s)$^2$")

        # Implied K_emf from k = K_emf^2 * Rload / Rcircuit^2 (steady-state matched)
        Rload = 10.0
        Rcircuit = RCOIL_EFF_OHM + Rload
        kemf_implied = math.sqrt(fit["slope_w_per_m2s2"] * Rcircuit ** 2 / Rload)
        fit_label_extras.append(
            f"Implied $K_{{emf}}\\approx${kemf_implied:.2f} V·s/m  "
            f"(adopted: {KEMF_REF_VS_PER_M:.2f} V·s/m)"
        )

    ax.set_xlabel(r"Reconstructed carriage velocity $v_{rms,1\text{--}5f}^2$ [(m/s)$^2$]")
    ax.set_ylabel("Measured mean bypass-path power [W]")
    title = "Bypass-path power versus reconstructed carriage velocity (linearity check)"
    if fit_label_extras:
        title += "\n" + " ; ".join(fit_label_extras)
    ax.set_title(title)
    ax.legend(loc="upper left", ncols=1, fontsize=9)
    ax.grid(True, alpha=0.25)
    ax.set_xlim(left=0)
    ax.set_ylim(bottom=0)

    savefig(fig, out_dir / "fig_04_power_vs_reconstructed_velocity.png")
    return fit


# -----------------------------------------------------------------------------
# fig_05: harmonic-resonance figure
# -----------------------------------------------------------------------------

def plot_harmonic_resonance(metrics: pd.DataFrame, out_dir: Path) -> None:
    """For each forcing period, show the carriage harmonic content (h1..h5)
    and mark the harmonics that fall near fn. This explains why long periods
    have high THD even though they are far from fn fundamentally."""
    sub = metrics.copy()
    if sub.empty:
        return

    # Aggregate per (campaign, period)
    agg_cols = {f"carriage_h{k}_amp": "mean" for k in HARMONICS}
    agg_cols["base_amp_p2p_m"] = "mean"
    agg_cols["forcing_frequency_hz"] = "mean"
    agg_cols["carriage_thd"] = "mean"
    grp = sub.groupby(["campaign", "period_s"]).agg(agg_cols).reset_index()

    # Show only the constant-amplitude long-period set since it's the cleaner
    # demonstration (fixed A, sweep T from 3 to 6 s where the resonance lies
    # in the harmonics).
    grp = grp[grp.campaign == "constant_amplitude"].sort_values("period_s")
    if grp.empty:
        return

    fig, (ax_top, ax_bot) = plt.subplots(
        2, 1, figsize=(13.2, 8.2), sharex=False,
        gridspec_kw={"height_ratios": [2, 1]},
    )

    # ---- Top: stacked bar of harmonic-amplitude content ----
    periods = grp["period_s"].to_numpy()
    x_idx = np.arange(len(periods))
    width = 0.7
    bottom = np.zeros(len(periods))
    harm_colors = ["#1f77b4", "#ff7f0e", "#2ca02c", "#d62728", "#9467bd"]
    for k, col in zip(HARMONICS, harm_colors):
        amp = (grp[f"carriage_h{k}_amp"] * 100).to_numpy()
        ax_top.bar(x_idx, amp, width=width, bottom=bottom,
                   color=col, edgecolor="white", linewidth=0.8,
                   label=f"{k}f harmonic")
        bottom += amp

    # Annotate which harmonic is CLOSEST to fn for each period (within 15% tolerance)
    for i, T in enumerate(periods):
        f0 = 1.0 / T
        best_k, best_d = None, np.inf
        for k in HARMONICS:
            d = abs(k * f0 - FN_HZ_REF) / FN_HZ_REF
            if d < best_d:
                best_d = d; best_k = k
        if best_k is not None and best_d < 0.15:
            ax_top.annotate(
                f"{best_k}f$\\approx f_n$",
                xy=(i, bottom[i]),
                xytext=(0, 6), textcoords="offset points",
                ha="center", va="bottom",
                fontsize=9, color="#444",
                bbox=dict(boxstyle="round,pad=0.18", fc="#fff8c5",
                          ec="#888", lw=0.6),
            )

    ax_top.set_xticks(x_idx)
    ax_top.set_xticklabels([f"{T:g}" for T in periods])
    ax_top.set_xlabel("Forcing period $T$ [s]")
    ax_top.set_ylabel("Carriage harmonic amplitude [cm]")
    ax_top.set_title(
        "(a) carriage harmonic content vs forcing period\n"
        "Highlighted boxes mark periods where the n-th forcing harmonic lands within 15% of $f_n$"
    )
    ax_top.legend(loc="upper right", ncols=5, fontsize=9)

    # ---- Bottom: harmonic frequency map ----
    # For each period, plot all harmonic frequencies vs T, with marker size
    # proportional to carriage amplitude at that harmonic
    for k, col in zip(HARMONICS, harm_colors):
        f_k = k / periods
        amp_k = (grp[f"carriage_h{k}_amp"] * 100).to_numpy()
        sizes = 6 + 200.0 * (amp_k / max(amp_k.max(), 1e-6))
        ax_bot.scatter(periods, f_k, s=sizes, color=col, alpha=0.75,
                       edgecolors="white", linewidth=0.8, label=f"{k}f")
    ax_bot.axhline(FN_HZ_REF, color=C_FN, ls="--", lw=1.4, zorder=2)
    # Place fn label clear of the 5f markers, at the right edge of the axis
    x_label = periods.max() + 0.45
    ax_bot.text(x_label, FN_HZ_REF, f" $f_n$={FN_HZ_REF:.2f} Hz",
                ha="left", va="center", color=C_FN, fontsize=9,
                bbox=dict(boxstyle="round,pad=0.2", fc="white", ec="none", alpha=0.8))
    # Shade ±15% band around fn
    ax_bot.axhspan(0.85 * FN_HZ_REF, 1.15 * FN_HZ_REF,
                   color=C_FN, alpha=0.10, zorder=0)
    ax_bot.set_xlabel("Forcing period $T$ [s]")
    ax_bot.set_ylabel("Harmonic frequency [Hz]")
    ax_bot.set_xlim(periods.min() - 0.25, periods.max() + 0.7)
    ax_bot.set_ylim(0.10, 2.5)
    ax_bot.set_title(
        "(b) where each forcing harmonic falls relative to $f_n$  (marker size $\\propto$ carriage amplitude)"
    )
    ax_bot.set_yscale("log")
    ax_bot.legend(loc="upper right", ncols=5, fontsize=9)
    ax_bot.grid(True, which="both", alpha=0.2)

    fig.suptitle("Harmonic resonance mechanism in the constant-amplitude sweep", y=1.00)
    savefig(fig, out_dir / "fig_05_harmonic_resonance_mechanism.png")


# =============================================================================
# Reporting
# =============================================================================

def write_latex_table(s: pd.DataFrame, path: Path) -> None:
    if s.empty:
        return
    cols = [
        ("period_s", "T [s]"),
        ("base_amp_p2p_m_mean", "$A$ [m]"),
        ("power_mean_w_mean", "$P_{\\mathrm{bypass}}$ [W]"),
        ("carriage_amp_p2p_m_mean", "$X$ [m] half p--p"),
        ("transmissibility_p2p_mean", "$X/A$ p--p"),
        ("h1_measured_transmissibility_mean", "$X_1/A_1$"),
        ("carriage_thd_mean", "Carriage THD [\\%]"),
    ]
    table = s[[c for c, _ in cols if c in s.columns]].copy()
    rename = {c: name for c, name in cols if c in table.columns}
    table = table.rename(columns=rename)
    if "Carriage THD [\\%]" in table.columns:
        table["Carriage THD [\\%]"] = 100.0 * table["Carriage THD [\\%]"]
    with open(path, "w", encoding="utf-8") as f:
        f.write(table.to_latex(index=False, float_format=lambda x: f"{x:.3g}", escape=False))



# =============================================================================
# Main
# =============================================================================

def main() -> None:
    script_dir = Path(__file__).resolve().parent
    root = find_experiment_root(script_dir)
    out_dir = script_dir / "output"
    out_dir.mkdir(parents=True, exist_ok=True)

    for pattern in ("fig_*.png", "summary_*.csv", "run_metrics.csv",
                    "table_*.tex"):
        for old_file in out_dir.glob(pattern):
            try:
                old_file.unlink()
            except OSError:
                pass

    pairs = discover_pairs(root)
    if not pairs:
        raise FileNotFoundError(
            "No paired wave_genmon/wave_sim CSV files found in "
            "experimental_data/frequency_sweep or experimental_data/frequency_sweep_same_amplitude."
        )

    print(f"Found {len(pairs)} paired runs.")
    print(f"  variable_amplitude: {sum(p.campaign == 'variable_amplitude' for p in pairs)} runs")
    print(f"  constant_amplitude: {sum(p.campaign == 'constant_amplitude' for p in pairs)} runs")

    rows = []
    for i, pair in enumerate(pairs, start=1):
        print(f"[{i:02d}/{len(pairs)}] {pair.campaign}  T={pair.folder_period_s:g}s  {pair.timestamp}")
        try:
            rows.append(analyze_pair(pair))
        except Exception as exc:
            warnings.warn(f"Failed to analyze {pair.gen_path}: {exc}")

    metrics = pd.DataFrame(rows).sort_values(["campaign", "period_s", "timestamp"])
    metrics.to_csv(out_dir / "run_metrics.csv", index=False)

    summary_var = summarize_by_period(metrics, "variable_amplitude")
    summary_const = summarize_by_period(metrics, "constant_amplitude")
    summary_var.to_csv(out_dir / "summary_variable_amplitude.csv", index=False)
    summary_const.to_csv(out_dir / "summary_constant_amplitude.csv", index=False)

    compact_cols = [
        "campaign", "period_s", "n_runs", "forcing_frequency_hz",
        "base_amp_p2p_m_mean", "power_mean_w_mean",
        "carriage_amp_p2p_m_mean", "transmissibility_p2p_mean",
        "h1_measured_transmissibility_mean", "carriage_thd_mean",
        "harmonic_velocity_rms_sum_mps_mean",
    ]
    compact = pd.concat([summary_var, summary_const], ignore_index=True)
    compact = compact[[c for c in compact_cols if c in compact.columns]]
    compact.to_csv(out_dir / "summary_compact.csv", index=False)

    plot_constant_summary(summary_const, out_dir)
    sdof_fit_result = plot_frequency_response_main(metrics, summary_const, summary_var, out_dir)
    plot_carriage_overlay(pairs, metrics, out_dir)
    pv_fit = plot_power_vs_velocity(metrics, out_dir)
    plot_harmonic_resonance(metrics, out_dir)

    write_latex_table(summary_const, out_dir / "table_frequency_response_constant_amplitude.tex")

    print(f"\nDone. Results written to:\n{out_dir}")


if __name__ == "__main__":
    main()