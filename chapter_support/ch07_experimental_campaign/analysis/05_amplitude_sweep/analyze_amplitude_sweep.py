#!/usr/bin/env python3
"""
Amplitude-sweep analysis for the internal wave-energy-harvester.

Place this script at:
    experiments/analysis/05_amplitude_sweep/analyze_amplitude_sweep.py

It analyses:
    <repository-root>/experimental_data/amplitude_sweep/
      0.2A_4T/, 0.3A_4T/, 0.4A_4T/, 0.5A_4T/, 0.6A_4T/

(Five commanded amplitudes from 0.2 to 0.6 m, all at fixed period T = 4 s,
3 paired wave_genmon/wave_sim runs per folder, bypass mode at R_ext = 9.8 Ohm.)

Results are written to:
    experiments/analysis/05_amplitude_sweep/output/

Analysis objectives:
  1. Quantify the wave simulator's amplitude-tracking limit at small commands.
  2. Estimate the amplitude dependence of the rope-restored system response.
  3. Identify the transition from harmonic-resonance-dominated carriage motion
     to forced-fundamental-dominated carriage motion.
  4. Cross-check the linear electromagnetic damping assumption using
     P proportional to v_rms^2 across the tested amplitude range.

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
from matplotlib.ticker import MultipleLocator

try:
    from scipy.optimize import curve_fit, brentq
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

# Reference values from earlier chapters (decay analysis, freq-sweep analysis,
# linearised rope model). These appear only as reference lines in the figures
# and do not affect the data analysis itself.
FN_HZ_DECAY_OPEN = 0.83        # open-circuit decay-identified fn (X release ~20 cm)
FN_HZ_DECAY_LOADED = 0.798     # 9.8 Ohm decay-identified fn
ZETA_LOADED_REF = 0.2945       # loaded decay-identified zeta
FN_HZ_LINEARISED = 0.65        # small-amplitude rope-model prediction
KEMF_REF_VS_PER_M = 12.85      # decay-identified electromechanical coupling

# Generator electrical configuration during these experiments
RCOIL_PER_COIL_OHM = 9.1
N_COILS_PARALLEL = 3
RCOIL_EFF_OHM = RCOIL_PER_COIL_OHM / N_COILS_PARALLEL  # ~3.03 Ohm

# Forcing condition for this campaign
FORCING_PERIOD_S = 4.0
FORCING_FREQ_HZ = 1.0 / FORCING_PERIOD_S

# Threshold for flagging a run as "simulator-tracking-limited" (delivered
# amplitude noticeably below commanded).
SIM_DELIVERY_THRESHOLD = 0.85   # 85 % of commanded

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

# Colour scheme used consistently
C_DATA   = "#1f77b4"
C_X1     = "#1f77b4"
C_X3     = "#2ca02c"
C_X5     = "#9467bd"
C_PRED   = "#2ca02c"
C_FN     = "#7f7f7f"
C_WARN   = "#d62728"   # used to highlight simulator-limited region
C_POWER  = "#d97706"


# =============================================================================
# Discovery and helpers
# =============================================================================

@dataclass
class RunPair:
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
    m = re.search(r"(?P<A>[0-9.]+)A_(?P<T>[0-9.]+)T", text)
    if m:
        return float(m.group("A")), float(m.group("T"))
    return np.nan, np.nan


def discover_pairs(root: Path) -> List[RunPair]:
    base = experimental_data_dir(root, "amplitude_sweep")
    if not base.is_dir():
        raise FileNotFoundError(f"Missing folder: {base}")
    pairs: List[RunPair] = []
    for leaf in sorted([p for p in base.rglob("*") if p.is_dir()]):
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
                folder=leaf, gen_path=gen, sim_path=sim, timestamp=ts,
                folder_amplitude_cmd_m=a_folder, folder_period_s=t_folder,
            ))
    pairs.sort(key=lambda r: (r.folder_amplitude_cmd_m, r.timestamp))
    return pairs


def cycle_half_peak_to_peak(t: np.ndarray, y: np.ndarray, period_s: float) -> Tuple[float, float, int]:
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


def fft_harmonic_amplitudes(t: np.ndarray, y: np.ndarray, period_s: float,
                            harmonics: Sequence[int] = HARMONICS) -> Dict[str, float]:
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


# =============================================================================
# fn extraction from fundamental transmissibility (hardening probe)
# =============================================================================

def H_fund(fn: float, f0: float, zeta: float) -> float:
    """SDOF base-relative transmissibility H(r) = r^2 / sqrt((1-r^2)^2 + (2*zeta*r)^2)."""
    r = f0 / fn
    return r ** 2 / np.sqrt((1 - r ** 2) ** 2 + (2 * zeta * r) ** 2)


def infer_fn_from_transmissibility(target_H: float,
                                   f0: float = FORCING_FREQ_HZ,
                                   zeta: float = ZETA_LOADED_REF,
                                   zeta_scaling: bool = True) -> float:
    """Solve H(f0/fn, zeta_eff(fn)) = target_H for fn (sub-resonance, fn > f0).

    With zeta_scaling=True we let zeta_eff(fn) = zeta_ref * fn_ref / fn, which
    holds when the total damping coefficient c_total = 2 m omega_n zeta is
    approximately amplitude-independent (true to first order for the EM and
    mechanical damping identified from decay).
    """
    if not np.isfinite(target_H) or target_H <= 0 or not HAS_SCIPY:
        return np.nan
    fn_ref = FN_HZ_DECAY_OPEN
    def err(fn):
        zeta_eff = (zeta * fn_ref / fn) if zeta_scaling else zeta
        return H_fund(fn, f0, zeta_eff) - target_H
    try:
        return float(brentq(err, f0 * 1.01, 5.0))
    except Exception:
        return np.nan


# =============================================================================
# Per-run analysis
# =============================================================================

def analyze_pair(pair: RunPair) -> Dict[str, float | str]:
    gen = safe_read_csv(pair.gen_path)
    sim = safe_read_csv(pair.sim_path)

    period_s = median_col(gen, ["period_cmd_s"], fallback=pair.folder_period_s)
    if not np.isfinite(period_s):
        period_s = median_col(sim, ["wave_period_s"], fallback=FORCING_PERIOD_S)

    amp_cmd_m = median_col(gen, ["amplitude_cmd_m"], fallback=pair.folder_amplitude_cmd_m)
    if not np.isfinite(amp_cmd_m):
        amp_cmd_m = median_col(sim, ["wave_amplitude_m"], fallback=pair.folder_amplitude_cmd_m)

    rload = median_col(gen, ["rload_ohm"], fallback=np.nan)
    rshunt = median_col(gen, ["rshunt_ohm"], fallback=0.2)
    rtot_load = rload + rshunt if np.isfinite(rload) and np.isfinite(rshunt) else np.nan
    rcircuit = RCOIL_EFF_OHM + rtot_load if np.isfinite(rtot_load) else np.nan

    t_sim = time_seconds(sim, "sim")
    t_gen = time_seconds(gen, "gen")

    # Reference (commanded) and actual base motion
    y_ref = numeric_array(sim, "wave_reference_m") if "wave_reference_m" in sim.columns \
            else np.full(len(sim), np.nan)
    y_base = numeric_array(sim, "displayed_position_m")
    y_car = numeric_array(gen, "translation_cm") / 100.0 if "translation_cm" in gen.columns \
            else np.full(len(gen), np.nan)
    vgen = numeric_array(gen, "vgen_inst") if "vgen_inst" in gen.columns \
           else np.full(len(gen), np.nan)

    tr, ref_trim = trim_window(t_sim, y_ref, period_s)
    tb, base_trim = trim_window(t_sim, y_base, period_s)
    tc, car_trim = trim_window(t_gen, y_car, period_s)
    tv, vgen_trim = trim_window(t_gen, vgen, period_s)

    ref_amp, _, _ = cycle_half_peak_to_peak(tr, ref_trim, period_s)
    base_amp, base_amp_sd, base_cycles = cycle_half_peak_to_peak(tb, base_trim, period_s)
    car_amp, car_amp_sd, car_cycles = cycle_half_peak_to_peak(tc, car_trim, period_s)

    base_fft = fft_harmonic_amplitudes(tb, base_trim, period_s)
    car_fft = fft_harmonic_amplitudes(tc, car_trim, period_s)
    volt_fft = fft_harmonic_amplitudes(tv, vgen_trim, period_s)

    # Mean useful power
    p_col = first_existing_col(gen, ["p_bypass", "p_rect"])
    if p_col is not None:
        p_raw = numeric_array(gen, p_col)
        _, p_trim = trim_window(time_seconds(gen, "gen"), p_raw, period_s)
        p_mean_w = float(np.nanmean(p_trim)) if len(p_trim) else np.nan
    else:
        p_mean_w = np.nan

    vgen_rms_from_inst = rms_value(tv, vgen_trim, detrend=True)
    if not np.isfinite(p_mean_w) and np.isfinite(vgen_rms_from_inst) and \
       np.isfinite(rtot_load) and rtot_load > 0:
        p_mean_w = vgen_rms_from_inst ** 2 / rtot_load

    f0 = 1.0 / period_s if period_s > 0 else np.nan

    # Reconstructed RMS velocity from harmonic content of carriage motion
    v_rms2_sum = 0.0
    for k in HARMONICS:
        xc = car_fft.get(f"h{k}_amp", np.nan)
        freq = k * f0 if np.isfinite(f0) else np.nan
        if np.isfinite(xc) and np.isfinite(freq):
            # Sinusoidal displacement amplitude X => v_rms = 2*pi*f*X/sqrt(2)
            v_rms_k = 2.0 * math.pi * freq * xc / math.sqrt(2.0)
            v_rms2_sum += v_rms_k ** 2
    v_rms_sum = math.sqrt(v_rms2_sum) if v_rms2_sum > 0 else np.nan

    # Fundamental transmissibility (the cleanest hardening probe)
    A1 = base_fft.get("h1_amp", np.nan)
    X1 = car_fft.get("h1_amp", np.nan)
    H_meas = (X1 / A1) if (np.isfinite(A1) and A1 > 0 and np.isfinite(X1)) else np.nan
    fn_inferred = infer_fn_from_transmissibility(H_meas, f0=f0, zeta_scaling=True)

    out: Dict[str, float | str] = {
        "folder": pair.folder.name,
        "timestamp": pair.timestamp,
        "period_s": period_s,
        "forcing_frequency_hz": f0,
        "amplitude_cmd_m": amp_cmd_m,
        "rload_ohm": rload,
        "rshunt_ohm": rshunt,
        "rtot_load_ohm": rtot_load,
        "rcircuit_ohm": rcircuit,
        "ref_amp_p2p_m": ref_amp,
        "base_amp_p2p_m": base_amp,
        "base_amp_p2p_sd_m": base_amp_sd,
        "delivery_ratio": base_amp / amp_cmd_m if np.isfinite(amp_cmd_m) and amp_cmd_m > 0 else np.nan,
        "carriage_amp_p2p_m": car_amp,
        "carriage_amp_p2p_sd_m": car_amp_sd,
        "transmissibility_p2p": car_amp / base_amp if np.isfinite(base_amp) and base_amp > 0 else np.nan,
        "h1_measured_transmissibility": H_meas,
        "fn_inferred_hz": fn_inferred,
        "power_mean_w": p_mean_w,
        "vgen_rms_from_inst_v": vgen_rms_from_inst,
        "harmonic_velocity_rms_sum_mps": v_rms_sum,
    }

    for prefix, fft in [("base", base_fft), ("carriage", car_fft), ("vgen", volt_fft)]:
        out[f"{prefix}_thd"] = fft.get("thd", np.nan)
        for k in HARMONICS:
            out[f"{prefix}_h{k}_amp"] = fft.get(f"h{k}_amp", np.nan)
    return out


def summarize_by_amplitude(df: pd.DataFrame) -> pd.DataFrame:
    if df.empty:
        return pd.DataFrame()
    numeric_cols = [
        "ref_amp_p2p_m", "base_amp_p2p_m", "delivery_ratio",
        "carriage_amp_p2p_m", "transmissibility_p2p",
        "h1_measured_transmissibility", "fn_inferred_hz",
        "power_mean_w", "vgen_rms_from_inst_v",
        "harmonic_velocity_rms_sum_mps", "base_thd", "carriage_thd",
    ] + [f"base_h{k}_amp" for k in HARMONICS] \
      + [f"carriage_h{k}_amp" for k in HARMONICS]
    rows = []
    for amp_cmd, g in df.groupby("amplitude_cmd_m", sort=True):
        row = {"amplitude_cmd_m": amp_cmd, "n_runs": len(g)}
        for col in numeric_cols:
            if col in g.columns:
                vals = pd.to_numeric(g[col], errors="coerce")
                row[f"{col}_mean"] = float(vals.mean())
                row[f"{col}_sd"] = float(vals.std(ddof=1)) if len(g) > 1 else 0.0
        rows.append(row)
    return pd.DataFrame(rows)


# =============================================================================
# Power-law fits
# =============================================================================

def loglog_slope(x: np.ndarray, y: np.ndarray) -> Optional[Dict[str, float]]:
    x = np.asarray(x, dtype=float); y = np.asarray(y, dtype=float)
    m = np.isfinite(x) & np.isfinite(y) & (x > 0) & (y > 0)
    if m.sum() < 3:
        return None
    lx, ly = np.log(x[m]), np.log(y[m])
    try:
        slope, intercept = np.polyfit(lx, ly, 1)
    except Exception:
        return None
    pred = slope * lx + intercept
    ss_res = float(np.sum((ly - pred) ** 2))
    ss_tot = float(np.sum((ly - ly.mean()) ** 2))
    r2 = 1.0 - ss_res / ss_tot if ss_tot > 0 else np.nan
    return {"slope": float(slope), "prefactor": float(np.exp(intercept)),
            "r2": float(r2), "n": int(m.sum())}


def power_velocity_slope_fit(v_rms_sq: np.ndarray, p_mean: np.ndarray) -> Optional[Dict[str, float]]:
    x = np.asarray(v_rms_sq, dtype=float); y = np.asarray(p_mean, dtype=float)
    m = np.isfinite(x) & np.isfinite(y) & (x > 0)
    if m.sum() < 3:
        return None
    if HAS_SCIPY:
        try:
            popt, pcov = curve_fit(lambda x, k: k * x, x[m], y[m], p0=[10.0])
            return {"slope_w_per_m2s2": float(popt[0]),
                    "slope_sd": float(np.sqrt(np.diag(pcov))[0]), "n_points": int(m.sum())}
        except Exception:
            pass
    slope = float(np.sum(x[m] * y[m]) / np.sum(x[m] * x[m]))
    return {"slope_w_per_m2s2": slope, "slope_sd": float("nan"), "n_points": int(m.sum())}


# =============================================================================
# Plotting helpers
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


# =============================================================================
# fig_01: carriage waveform shapes vs amplitude (regime transition visual)
# =============================================================================

def plot_carriage_waveforms(pairs: List[RunPair], metrics: pd.DataFrame,
                            out_dir: Path) -> None:
    """One representative reconstructed carriage waveform per commanded amplitude,
    overlaid on a single phase axis."""
    by_cmd: Dict[float, RunPair] = {}
    for p in sorted(pairs, key=lambda x: (x.folder_amplitude_cmd_m, x.timestamp)):
        if p.folder_amplitude_cmd_m not in by_cmd:
            by_cmd[p.folder_amplitude_cmd_m] = p
    if not by_cmd:
        return

    thd_lookup = {(r["folder"], r["timestamp"]): r["carriage_thd"]
                  for _, r in metrics.iterrows()}

    fig, ax = plt.subplots(figsize=(11.4, 6.0))
    cmap = plt.get_cmap("plasma")
    n = len(by_cmd)
    for i, (a_cmd, pair) in enumerate(sorted(by_cmd.items())):
        phase, y_rec, _amps, _T = harmonic_reconstruction_one_cycle(pair)
        if not len(phase):
            continue
        thd = thd_lookup.get((pair.folder.name, pair.timestamp), float("nan"))
        run = metrics[(metrics["folder"] == pair.folder.name) &
                      (metrics["timestamp"] == pair.timestamp)]
        a_act = run["base_amp_p2p_m"].iloc[0] if not run.empty else float("nan")
        col = cmap(0.15 + 0.7 * i / max(1, n - 1))
        label = (f"$A_{{cmd}}$={a_cmd:g} m  "
                 f"($A$={a_act:.2f} m, THD={thd*100:.0f}%)")
        ax.plot(phase, 100.0 * y_rec, lw=2.0, color=col, label=label)

    ax.axhline(0, color="0.7", lw=0.8, zorder=0)
    ax.set_xlim(0, 1)
    ax.set_xlabel("Phase within one forcing cycle [-]")
    ax.set_ylabel("Reconstructed carriage motion [cm]")
    ax.set_title(
        f"Carriage motion shape vs commanded amplitude  "
        f"($T={FORCING_PERIOD_S:g}$ s, 1f–5f reconstruction)\n"
        "Small $A$: 3rd-harmonic-resonance-dominated.   Large $A$: forced-fundamental-dominated."
    )
    ax.grid(True, alpha=0.25)
    # Keep the legend inside the plotting area, but shift it toward the
    # right-hand side. The anchor is in axes coordinates, so x=0.62 places
    # the legend around the 0.4--0.8 phase region rather than over the left
    # side of the waveform bundle, slightly lower to avoid the upper line traces.
    ax.legend(
        loc="upper center",
        bbox_to_anchor=(0.62, 0.86),
        borderaxespad=0.0,
        fontsize=8.5,
        frameon=True,
        framealpha=0.88,
        facecolor="white",
        edgecolor="0.75",
        labelspacing=0.35,
        handlelength=2.2,
    )
    savefig(fig, out_dir / "fig_01_carriage_waveform_vs_amplitude.png")


# =============================================================================
# fig_02: useful power vs amplitude with sub-quadratic fit
# =============================================================================

def plot_power_vs_amplitude(s: pd.DataFrame, out_dir: Path,
                            fit_P: Optional[Dict[str, float]]) -> None:
    if s.empty:
        return
    a_meas = s["base_amp_p2p_m_mean"].to_numpy()
    delivered = s["delivery_ratio_mean"].to_numpy()

    fig, ax = plt.subplots(figsize=(8.6, 5.6))

    add_errorbar(ax, a_meas, s["power_mean_w_mean"],
                 s.get("power_mean_w_sd", None),
                 marker="o", linestyle="-", color=C_POWER, ms=8,
                 label="measured useful power")

    if fit_P is not None:
        a_grid = np.linspace(0.02, a_meas.max() * 1.06, 200)
        P_fit = fit_P["prefactor"] * a_grid ** fit_P["slope"]
        ax.plot(a_grid, P_fit, ls=":", color="0.3", lw=1.5,
                label=f"fit: $P\\propto A^{{{fit_P['slope']:.2f}}}$  "
                      f"($R^2$={fit_P['r2']:.3f})")
        # Linear-system reference anchored to the smallest trusted data point
        trusted_idx = np.where(delivered >= SIM_DELIVERY_THRESHOLD)[0]
        anchor_i = trusted_idx[0] if len(trusted_idx) else 0
        a_ref, P_ref = a_meas[anchor_i], s["power_mean_w_mean"].to_numpy()[anchor_i]
        ax.plot(a_grid, P_ref * (a_grid / a_ref) ** 2,
                ls="-.", color="0.6", lw=1.2,
                label=f"linear-system reference $P\\propto A^2$\n"
                      f"(anchored at $A$={a_ref:.2f} m)")

    # Mark simulator-limited region
    sim_lim_mask = delivered < SIM_DELIVERY_THRESHOLD
    if sim_lim_mask.any():
        a_lim = a_meas[sim_lim_mask].max()
        ax.axvspan(0, a_lim * 1.05, color=C_WARN, alpha=0.10, zorder=0,
                   label=f"simulator-tracking-limited region")

    ax.set_xlabel("Achieved base amplitude $A$ [m]")
    ax.set_ylabel("Mean useful power [W]")
    ax.set_title(f"Useful power vs amplitude (forcing $T={FORCING_PERIOD_S:g}$ s, "
                 f"$R_{{ext}}=9.8\\,\\Omega$)")
    ax.set_xlim(0, a_meas.max() * 1.06)
    ax.set_ylim(bottom=0)
    ax.legend(loc="upper left", fontsize=9)
    savefig(fig, out_dir / "fig_02_power_vs_amplitude.png")


# =============================================================================
# fig_03: P vs v_rms^2 linearity (cross-check across amplitude)
# =============================================================================

def plot_power_vs_velocity(df: pd.DataFrame, out_dir: Path,
                           pv_fit: Optional[Dict[str, float]]) -> None:
    if df.empty or "harmonic_velocity_rms_sum_mps" not in df.columns:
        return
    x = (df["harmonic_velocity_rms_sum_mps"] ** 2).to_numpy()
    y = df["power_mean_w"].to_numpy()
    a_cmd = df["amplitude_cmd_m"].to_numpy()

    fig, ax = plt.subplots(figsize=(9.4, 6.2))

    cmap = plt.get_cmap("plasma")
    a_unique = sorted(set(a_cmd))
    for i, a in enumerate(a_unique):
        m = a_cmd == a
        col = cmap(0.15 + 0.7 * i / max(1, len(a_unique) - 1))
        ax.scatter(x[m], y[m], color=col, s=60, edgecolors="white", linewidth=0.8,
                   label=f"$A_{{cmd}}$ = {a:g} m")

    if pv_fit is not None:
        x_line = np.linspace(0, np.nanmax(x) * 1.05, 200)
        ax.plot(x_line, pv_fit["slope_w_per_m2s2"] * x_line,
                "k-", lw=1.4, alpha=0.9,
                label=f"linear fit: $k$={pv_fit['slope_w_per_m2s2']:.2f} W/(m/s)$^2$")

        Rload = 10.0
        Rcircuit = RCOIL_EFF_OHM + Rload
        kemf_implied = math.sqrt(pv_fit["slope_w_per_m2s2"] * Rcircuit ** 2 / Rload)
        title = (f"Useful power versus reconstructed carriage velocity\n"
                 f"Implied $K_{{emf}}\\approx${kemf_implied:.2f} V·s/m   "
                 f"(decay: {KEMF_REF_VS_PER_M:.2f} V·s/m)")
    else:
        title = "Useful power versus reconstructed carriage velocity"

    ax.set_xlabel(r"Reconstructed carriage velocity $v_{rms,1\text{--}5f}^2$ [(m/s)$^2$]")
    ax.set_ylabel("Measured mean useful power [W]")
    ax.set_title(title)
    ax.legend(loc="upper left", fontsize=9)
    ax.grid(True, alpha=0.25)
    ax.set_xlim(left=0)
    ax.set_ylim(bottom=0)
    savefig(fig, out_dir / "fig_03_power_vs_reconstructed_velocity.png")


# =============================================================================
# Reporting
# =============================================================================

def write_latex_table(s: pd.DataFrame, path: Path) -> None:
    if s.empty:
        return
    cols = [
        ("amplitude_cmd_m", "$A_{cmd}$ [m]"),
        ("base_amp_p2p_m_mean", "$A$ [m]"),
        ("delivery_ratio_mean", "$A/A_{cmd}$"),
        ("carriage_amp_p2p_m_mean", "$X$ [m]"),
        ("h1_measured_transmissibility_mean", "$X_1/A_1$"),
        ("fn_inferred_hz_mean", "$f_{n,\\mathrm{eff}}$ [Hz]"),
        ("carriage_thd_mean", "Carriage THD [\\%]"),
        ("power_mean_w_mean", "$P$ [W]"),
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
        raise FileNotFoundError("No paired wave_genmon/wave_sim CSV files found in "
                                "experimental_data/amplitude_sweep.")

    print(f"Found {len(pairs)} paired runs across "
          f"{len(set(p.folder_amplitude_cmd_m for p in pairs))} commanded amplitudes.")

    rows = []
    for i, pair in enumerate(pairs, start=1):
        print(f"[{i:02d}/{len(pairs)}] A_cmd={pair.folder_amplitude_cmd_m:g}m  "
              f"T={pair.folder_period_s:g}s  {pair.timestamp}")
        try:
            rows.append(analyze_pair(pair))
        except Exception as exc:
            warnings.warn(f"Failed to analyze {pair.gen_path}: {exc}")

    metrics = pd.DataFrame(rows).sort_values(["amplitude_cmd_m", "timestamp"])
    metrics.to_csv(out_dir / "run_metrics.csv", index=False)

    summary = summarize_by_amplitude(metrics)
    summary.to_csv(out_dir / "summary_by_amplitude.csv", index=False)

    # Power-law fits across achieved A
    fits: Dict[str, Optional[Dict[str, float]]] = {
        "X_vs_A":  loglog_slope(summary["base_amp_p2p_m_mean"], summary["carriage_amp_p2p_m_mean"]),
        "X1_vs_A": loglog_slope(summary["base_amp_p2p_m_mean"], summary["carriage_h1_amp_mean"]),
        "P_vs_A":  loglog_slope(summary["base_amp_p2p_m_mean"], summary["power_mean_w_mean"]),
    }
    pv_fit = power_velocity_slope_fit(
        (metrics["harmonic_velocity_rms_sum_mps"] ** 2).to_numpy(),
        metrics["power_mean_w"].to_numpy(),
    )

    plot_carriage_waveforms(pairs, metrics, out_dir)
    plot_power_vs_amplitude(summary, out_dir, fits.get("P_vs_A"))
    plot_power_vs_velocity(metrics, out_dir, pv_fit)

    write_latex_table(summary, out_dir / "table_amplitude_sweep_summary.tex")

    print(f"\nDone. Results written to:\n{out_dir}")


if __name__ == "__main__":
    main()