#!/usr/bin/env python3
"""
Steady-state resonance / benchmark wave-driven load-sweep analysis.

Place this file here:
    experiments/analysis/03_steady_state_resonance/analyze_steady_state_resonance.py

Expected data location:
    <repository-root>/experimental_data/steady_state_resonance/<load-folder>/*.csv

The script pairs wave_sim_resonance_*.csv and wave_genmon_resonance_*.csv files
by timestamp, trims each run to its steady-state window, computes run-level and
load-level metrics, and writes plots/tables to:
    experiments/analysis/03_steady_state_resonance/output
"""

from __future__ import annotations

import argparse
import math
import re
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Iterable

import numpy as np
import pandas as pd

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt



# Shared repository-relative path discovery.
_ANALYSIS_DIR_FOR_IMPORT = Path(__file__).resolve().parents[1]
if str(_ANALYSIS_DIR_FOR_IMPORT) not in sys.path:
    sys.path.insert(0, str(_ANALYSIS_DIR_FOR_IMPORT))
from path_helpers import experimental_data_dir, find_repository_root

# ----------------------------- user-adjustable settings -----------------------------

START_TRIM_CYCLES = 2.0       # discard first cycles of the imposed wave motion
END_TRIM_CYCLES = 1.0         # discard last cycles of the imposed wave motion
MIN_STEADY_POINTS_SIM = 30
MIN_STEADY_POINTS_GEN = 30
DEFAULT_SHUNT_OHM = 0.2

FIG_DPI = 300

# The command was 0.17 m and 1.2 s for these runs, but the analysis deliberately
# uses measured simulator logs rather than assuming the command was achieved.
NOMINAL_COMMAND_AMPLITUDE_M = 0.17
NOMINAL_COMMAND_PERIOD_S = 1.20


# ----------------------------- data containers -----------------------------

@dataclass
class FitResult:
    amplitude: float
    offset: float
    drift_slope: float
    sin_coeff: float
    cos_coeff: float
    rmse: float
    r2: float
    fitted: np.ndarray
    baseline: np.ndarray
    detrended: np.ndarray


@dataclass
class PairedRun:
    load_folder: str
    r_ext_ohm: float
    timestamp: str
    sim_file: Path
    gen_file: Path


# ----------------------------- path and parsing helpers -----------------------------

def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Analyse steady-state resonance load-sweep data."
    )
    parser.add_argument(
        "--data",
        type=Path,
        default=None,
        help="Optional path to experimental_data/steady_state_resonance.",
    )
    parser.add_argument(
        "--output",
        type=Path,
        default=None,
        help="Optional output folder. Default: ./output next to this script.",
    )
    parser.add_argument(
        "--start-trim-cycles",
        type=float,
        default=START_TRIM_CYCLES,
        help=f"Cycles to trim from the start. Default: {START_TRIM_CYCLES}",
    )
    parser.add_argument(
        "--end-trim-cycles",
        type=float,
        default=END_TRIM_CYCLES,
        help=f"Cycles to trim from the end. Default: {END_TRIM_CYCLES}",
    )
    return parser.parse_args()


def script_dir() -> Path:
    try:
        return Path(__file__).resolve().parent
    except NameError:
        return Path.cwd().resolve()


def find_data_root(explicit: Path | None, here: Path) -> Path:
    if explicit is not None:
        candidate = explicit.expanduser().resolve()
        if candidate.exists():
            return candidate
        raise FileNotFoundError(f"Explicit --data path does not exist: {candidate}")

    candidate = experimental_data_dir(here, "steady_state_resonance")
    if candidate.exists() and any(candidate.glob("*/*.csv")):
        return candidate

    raise FileNotFoundError(
        "Could not find steady-state resonance CSV files.\n"
        "Expected layout:\n"
        "  <repository-root>/experimental_data/steady_state_resonance/<load-folder>/*.csv\n"
        "Run with --data PATH if your folder is somewhere else."
    )


def parse_load_from_folder(folder_name: str) -> float:
    m = re.search(r"([0-9]+(?:\.[0-9]+)?)\s*ohm", folder_name.lower())
    if not m:
        raise ValueError(f"Could not parse load resistance from folder name: {folder_name}")
    return float(m.group(1))


def parse_timestamp(filename: str) -> str:
    m = re.search(r"(\d{4}-\d{2}-\d{2}T\d{2}-\d{2}-\d{2})", filename)
    if not m:
        raise ValueError(f"Could not parse timestamp from file name: {filename}")
    return m.group(1)


def discover_runs(data_root: Path) -> list[PairedRun]:
    runs: list[PairedRun] = []
    warnings: list[str] = []

    load_dirs = [p for p in data_root.iterdir() if p.is_dir()]
    load_dirs.sort(key=lambda p: parse_load_from_folder(p.name))

    for load_dir in load_dirs:
        r_ext = parse_load_from_folder(load_dir.name)

        sim_by_ts: dict[str, Path] = {}
        gen_by_ts: dict[str, Path] = {}

        for path in load_dir.glob("*.csv"):
            name = path.name.lower()
            try:
                ts = parse_timestamp(path.name)
            except ValueError:
                warnings.append(f"Skipping file with no timestamp: {path}")
                continue

            if name.startswith("wave_sim"):
                sim_by_ts[ts] = path
            elif name.startswith("wave_genmon"):
                gen_by_ts[ts] = path

        for ts in sorted(set(sim_by_ts) | set(gen_by_ts)):
            if ts not in sim_by_ts:
                warnings.append(f"Missing simulator file for {load_dir.name}, {ts}")
                continue
            if ts not in gen_by_ts:
                warnings.append(f"Missing generator-monitor file for {load_dir.name}, {ts}")
                continue
            runs.append(
                PairedRun(
                    load_folder=load_dir.name,
                    r_ext_ohm=r_ext,
                    timestamp=ts,
                    sim_file=sim_by_ts[ts],
                    gen_file=gen_by_ts[ts],
                )
            )

    if warnings:
        print("\n".join("WARNING: " + w for w in warnings), file=sys.stderr)

    if not runs:
        raise RuntimeError(f"No paired wave_sim/wave_genmon runs found in {data_root}")

    return runs


# ----------------------------- numeric helpers -----------------------------

def read_numeric_csv(path: Path) -> pd.DataFrame:
    df = pd.read_csv(path)
    non_numeric = {"recv_iso", "run_id", "mode", "wave_leg", "fetch_error"}
    for col in df.columns:
        if col not in non_numeric:
            df[col] = pd.to_numeric(df[col], errors="coerce")
    return df


def require_columns(df: pd.DataFrame, cols: Iterable[str], file: Path) -> None:
    missing = [c for c in cols if c not in df.columns]
    if missing:
        raise KeyError(f"{file.name} is missing required columns: {missing}")


def finite_array(x: Iterable[float]) -> np.ndarray:
    arr = np.asarray(x, dtype=float)
    return arr[np.isfinite(arr)]


def safe_mean(x: Iterable[float]) -> float:
    arr = finite_array(x)
    return float(np.mean(arr)) if arr.size else np.nan


def safe_std(x: Iterable[float]) -> float:
    arr = finite_array(x)
    return float(np.std(arr, ddof=1)) if arr.size > 1 else 0.0


def safe_rms(x: Iterable[float]) -> float:
    arr = finite_array(x)
    return float(np.sqrt(np.mean(arr**2))) if arr.size else np.nan


def fit_period_from_cycle(t_s: np.ndarray, cycle: np.ndarray) -> float:
    t = np.asarray(t_s, dtype=float)
    c = np.asarray(cycle, dtype=float)
    m = np.isfinite(t) & np.isfinite(c)
    if np.count_nonzero(m) < 5:
        return np.nan
    slope, _ = np.polyfit(t[m], c[m], 1)
    if not np.isfinite(slope) or slope <= 0:
        return np.nan
    return float(1.0 / slope)


def robust_half_peak_to_peak(y: np.ndarray) -> float:
    arr = finite_array(y)
    if arr.size < 5:
        return np.nan
    return float(0.5 * (np.nanpercentile(arr, 95) - np.nanpercentile(arr, 5)))


def sine_fit_with_linear_drift(t_s: Iterable[float], y: Iterable[float], period_s: float) -> FitResult:
    t = np.asarray(t_s, dtype=float)
    y = np.asarray(y, dtype=float)
    m = np.isfinite(t) & np.isfinite(y)

    if np.count_nonzero(m) < 5 or not np.isfinite(period_s) or period_s <= 0:
        y_nan = np.full_like(t, np.nan, dtype=float)
        return FitResult(
            amplitude=robust_half_peak_to_peak(y),
            offset=np.nan,
            drift_slope=np.nan,
            sin_coeff=np.nan,
            cos_coeff=np.nan,
            rmse=np.nan,
            r2=np.nan,
            fitted=y_nan,
            baseline=y_nan,
            detrended=y_nan,
        )

    t_valid = t[m]
    y_valid = y[m]
    t_center = safe_mean(t_valid)
    tau = t_valid - t_center
    omega = 2.0 * math.pi / period_s

    X = np.column_stack(
        [
            np.ones_like(tau),
            tau,
            np.sin(omega * tau),
            np.cos(omega * tau),
        ]
    )
    beta, *_ = np.linalg.lstsq(X, y_valid, rcond=None)

    y_fit_valid = X @ beta
    baseline_valid = beta[0] + beta[1] * tau
    detrended_valid = y_valid - baseline_valid

    residual = y_valid - y_fit_valid
    rmse = float(np.sqrt(np.mean(residual**2)))
    ss_tot = float(np.sum((y_valid - np.mean(y_valid)) ** 2))
    ss_res = float(np.sum(residual**2))
    r2 = float(1.0 - ss_res / ss_tot) if ss_tot > 0 else np.nan

    amplitude = float(math.hypot(beta[2], beta[3]))

    y_fit = np.full_like(t, np.nan, dtype=float)
    baseline = np.full_like(t, np.nan, dtype=float)
    detrended = np.full_like(t, np.nan, dtype=float)
    y_fit[m] = y_fit_valid
    baseline[m] = baseline_valid
    detrended[m] = detrended_valid

    return FitResult(
        amplitude=amplitude,
        offset=float(beta[0]),
        drift_slope=float(beta[1]),
        sin_coeff=float(beta[2]),
        cos_coeff=float(beta[3]),
        rmse=rmse,
        r2=r2,
        fitted=y_fit,
        baseline=baseline,
        detrended=detrended,
    )


def select_steady_window(
    sim: pd.DataFrame,
    start_trim_cycles: float,
    end_trim_cycles: float,
) -> tuple[pd.DataFrame, float, float, str]:
    if "experiment_cycle" in sim.columns and sim["experiment_cycle"].notna().sum() >= 10:
        cycle = sim["experiment_cycle"]
        cmax = float(np.nanmax(cycle))
        cmin = float(np.nanmin(cycle))
        low = cmin + start_trim_cycles
        high = cmax - end_trim_cycles
        mask = (cycle >= low) & (cycle <= high)
        steady = sim.loc[mask].copy()

        if len(steady) >= MIN_STEADY_POINTS_SIM:
            return (
                steady,
                float(steady["recv_unix_ms"].min()),
                float(steady["recv_unix_ms"].max()),
                f"experiment_cycle between {low:.2f} and {high:.2f}",
            )

    # Fallback: time-based trimming using the commanded period when cycle is absent.
    period = safe_mean(sim.get("wave_period_s", pd.Series([NOMINAL_COMMAND_PERIOD_S])))
    if not np.isfinite(period) or period <= 0:
        period = NOMINAL_COMMAND_PERIOD_S

    t_ms = sim["recv_unix_ms"]
    start_ms = float(np.nanmin(t_ms) + start_trim_cycles * period * 1000.0)
    end_ms = float(np.nanmax(t_ms) - end_trim_cycles * period * 1000.0)
    steady = sim.loc[(t_ms >= start_ms) & (t_ms <= end_ms)].copy()

    return (
        steady,
        start_ms,
        end_ms,
        f"time trim: first {start_trim_cycles:.1f} cycles and last {end_trim_cycles:.1f} cycles",
    )


def add_relative_time(sim: pd.DataFrame, gen: pd.DataFrame) -> tuple[pd.DataFrame, pd.DataFrame, float]:
    t0 = float(
        np.nanmin(
            [
                np.nanmin(sim["recv_unix_ms"]),
                np.nanmin(gen["pc_recv_unix_ms"]),
            ]
        )
    )
    sim = sim.copy()
    gen = gen.copy()
    sim["t_rel_s"] = (sim["recv_unix_ms"] - t0) / 1000.0
    gen["t_rel_s"] = (gen["pc_recv_unix_ms"] - t0) / 1000.0
    return sim, gen, t0


# ----------------------------- analysis per run -----------------------------

def analyse_run(run: PairedRun, start_trim_cycles: float, end_trim_cycles: float) -> tuple[dict, dict]:
    sim = read_numeric_csv(run.sim_file)
    gen = read_numeric_csv(run.gen_file)

    require_columns(
        sim,
        [
            "recv_unix_ms",
            "displayed_position_m",
            "wave_reference_m",
            "wave_amplitude_m",
            "wave_period_s",
            "experiment_cycle",
        ],
        run.sim_file,
    )
    require_columns(
        gen,
        [
            "pc_recv_unix_ms",
            "rload_ohm",
            "rshunt_ohm",
            "vgen_inst",
            "vgen_rms",
            "iest",
            "p_bypass",
            "translation_cm",
        ],
        run.gen_file,
    )

    sim, gen, t0_ms = add_relative_time(sim, gen)

    sim_steady, steady_start_ms, steady_end_ms, window_note = select_steady_window(
        sim, start_trim_cycles, end_trim_cycles
    )
    gen_steady = gen.loc[
        (gen["pc_recv_unix_ms"] >= steady_start_ms)
        & (gen["pc_recv_unix_ms"] <= steady_end_ms)
    ].copy()

    if len(sim_steady) < MIN_STEADY_POINTS_SIM:
        raise RuntimeError(f"Too few simulator steady-state samples in {run.sim_file.name}")
    if len(gen_steady) < MIN_STEADY_POINTS_GEN:
        raise RuntimeError(f"Too few generator steady-state samples in {run.gen_file.name}")

    period_s = fit_period_from_cycle(
        sim_steady["t_rel_s"].to_numpy(),
        sim_steady["experiment_cycle"].to_numpy(),
    )
    if not np.isfinite(period_s):
        period_s = safe_mean(sim_steady["wave_period_s"])
    if not np.isfinite(period_s):
        period_s = NOMINAL_COMMAND_PERIOD_S

    sim_fit = sine_fit_with_linear_drift(
        sim_steady["t_rel_s"], sim_steady["displayed_position_m"], period_s
    )
    ref_fit = sine_fit_with_linear_drift(
        sim_steady["t_rel_s"], sim_steady["wave_reference_m"], period_s
    )
    gen_fit = sine_fit_with_linear_drift(
        gen_steady["t_rel_s"], gen_steady["translation_cm"] / 100.0, period_s
    )

    rload_logged = safe_mean(gen_steady["rload_ohm"])
    rshunt_logged = safe_mean(gen_steady["rshunt_ohm"])
    if not np.isfinite(rload_logged):
        rload_logged = run.r_ext_ohm
    if not np.isfinite(rshunt_logged):
        rshunt_logged = DEFAULT_SHUNT_OHM
    r_tot = rload_logged + rshunt_logged

    vgen_inst_rms = safe_rms(gen_steady["vgen_inst"])
    vgen_rms_mean = safe_mean(gen_steady["vgen_rms"])
    i_rms_mean = safe_mean(gen_steady["iest"])
    if not np.isfinite(i_rms_mean) and np.isfinite(vgen_rms_mean) and r_tot > 0:
        i_rms_mean = vgen_rms_mean / r_tot

    p_bypass_mean = safe_mean(gen_steady["p_bypass"])
    p_bypass_std = safe_std(gen_steady["p_bypass"])
    p_from_inst_mean = float(np.nanmean((gen_steady["vgen_inst"].to_numpy(dtype=float) ** 2) / r_tot))
    if not np.isfinite(p_bypass_mean):
        p_bypass_mean = p_from_inst_mean

    omega = 2.0 * math.pi / period_s
    carriage_velocity_amp = omega * gen_fit.amplitude
    carriage_velocity_rms = carriage_velocity_amp / math.sqrt(2.0)
    damping_proxy = (
        p_bypass_mean / (carriage_velocity_rms**2)
        if np.isfinite(p_bypass_mean) and carriage_velocity_rms > 0
        else np.nan
    )

    sim_tracking_error = sim_steady["displayed_position_m"].to_numpy(dtype=float) - sim_steady[
        "wave_reference_m"
    ].to_numpy(dtype=float)

    # Use a quadratic scaling only as a diagnostic normalization. It is not a substitute for
    # the measured-power result, but helps identify whether load differences are just caused by
    # small differences in achieved simulator amplitude.
    p_norm_to_command_amp = (
        p_bypass_mean * (NOMINAL_COMMAND_AMPLITUDE_M / sim_fit.amplitude) ** 2
        if sim_fit.amplitude > 0
        else np.nan
    )

    metrics = {
        "load_folder": run.load_folder,
        "run_timestamp": run.timestamp,
        "gen_file": run.gen_file.name,
        "sim_file": run.sim_file.name,
        "R_ext_ohm": run.r_ext_ohm,
        "R_load_logged_ohm": rload_logged,
        "R_shunt_ohm": rshunt_logged,
        "R_tot_ohm": r_tot,
        "n_sim_steady": int(len(sim_steady)),
        "n_gen_steady": int(len(gen_steady)),
        "steady_start_s": (steady_start_ms - t0_ms) / 1000.0,
        "steady_end_s": (steady_end_ms - t0_ms) / 1000.0,
        "steady_duration_s": (steady_end_ms - steady_start_ms) / 1000.0,
        "window_note": window_note,
        "period_s": period_s,
        "freq_hz": 1.0 / period_s if period_s > 0 else np.nan,
        "cmd_amplitude_m_mean": safe_mean(sim_steady["wave_amplitude_m"]),
        "reference_amplitude_m": ref_fit.amplitude,
        "simulator_amplitude_m": sim_fit.amplitude,
        "simulator_amp_ratio_to_reference": sim_fit.amplitude / ref_fit.amplitude
        if ref_fit.amplitude > 0
        else np.nan,
        "simulator_fit_rmse_m": sim_fit.rmse,
        "simulator_fit_r2": sim_fit.r2,
        "tracking_rmse_m_absolute": safe_rms(sim_tracking_error),
        "carriage_translation_amplitude_m": gen_fit.amplitude,
        "carriage_translation_fit_rmse_m": gen_fit.rmse,
        "carriage_translation_fit_r2": gen_fit.r2,
        "carriage_drift_slope_mps": gen_fit.drift_slope,
        "carriage_velocity_amp_mps": carriage_velocity_amp,
        "carriage_velocity_rms_mps": carriage_velocity_rms,
        "vgen_rms_mean_V": vgen_rms_mean,
        "vgen_inst_rms_V": vgen_inst_rms,
        "current_rms_est_A": i_rms_mean,
        "p_bypass_mean_W": p_bypass_mean,
        "p_bypass_std_W": p_bypass_std,
        "p_from_vgen_inst_mean_W": p_from_inst_mean,
        "power_normalized_to_command_amp_W": p_norm_to_command_amp,
        "useful_electrical_damping_proxy_Ns_per_m": damping_proxy,
    }

    # Store data required for representative plots without keeping the whole raw files elsewhere.
    plot_data = {
        "run_key": f"{run.r_ext_ohm:g}ohm_{run.timestamp}",
        "R_ext_ohm": run.r_ext_ohm,
        "R_tot_ohm": r_tot,
        "timestamp": run.timestamp,
        "p_bypass_mean_W": p_bypass_mean,
        "sim_t": sim_steady["t_rel_s"].to_numpy(dtype=float),
        "sim_measured_detrended": sim_fit.detrended,
        "sim_reference_detrended": ref_fit.detrended,
        "gen_t": gen_steady["t_rel_s"].to_numpy(dtype=float),
        "gen_translation_detrended_m": gen_fit.detrended,
        "vgen_inst": gen_steady["vgen_inst"].to_numpy(dtype=float),
        "p_bypass": gen_steady["p_bypass"].to_numpy(dtype=float),
    }

    return metrics, plot_data


# ----------------------------- summary tables -----------------------------

def build_summary(run_metrics: pd.DataFrame) -> pd.DataFrame:
    fields = [
        "R_tot_ohm",
        "period_s",
        "reference_amplitude_m",
        "simulator_amplitude_m",
        "simulator_amp_ratio_to_reference",
        "tracking_rmse_m_absolute",
        "carriage_translation_amplitude_m",
        "carriage_velocity_rms_mps",
        "vgen_rms_mean_V",
        "current_rms_est_A",
        "p_bypass_mean_W",
        "p_from_vgen_inst_mean_W",
        "power_normalized_to_command_amp_W",
        "useful_electrical_damping_proxy_Ns_per_m",
    ]

    grouped = run_metrics.groupby("R_ext_ohm", sort=True)
    rows: list[dict] = []
    for r_ext, g in grouped:
        row = {"R_ext_ohm": r_ext, "n_runs": int(len(g))}
        for field in fields:
            row[f"{field}_mean"] = safe_mean(g[field])
            row[f"{field}_sd"] = safe_std(g[field])
            row[f"{field}_sem"] = row[f"{field}_sd"] / math.sqrt(len(g)) if len(g) > 0 else np.nan
        rows.append(row)

    summary = pd.DataFrame(rows)
    if not summary.empty:
        best_idx = summary["p_bypass_mean_W_mean"].idxmax()
        summary["is_best_measured_power"] = False
        summary.loc[best_idx, "is_best_measured_power"] = True
    return summary


def pm(mean: float, sd: float, digits: int = 3) -> str:
    if not np.isfinite(mean):
        return "--"
    if not np.isfinite(sd):
        return f"{mean:.{digits}f}"
    return f"{mean:.{digits}f} $\\pm$ {sd:.{digits}f}"


def write_latex_table(summary: pd.DataFrame, path: Path) -> None:
    lines: list[str] = []
    lines.append(r"\begin{table}[H]")
    lines.append(r"\centering")
    lines.append(r"\caption{Steady-state benchmark load-sweep summary. Values are mean $\pm$ standard deviation across repeated runs.}")
    lines.append(r"\label{tab:steady_state_resonance_summary}")
    lines.append(r"\begin{tabular}{rrrrrr}")
    lines.append(r"\toprule")
    lines.append(
        r"$R_\mathrm{ext}$ [\si{\ohm}] & $R_\mathrm{tot}$ [\si{\ohm}] & "
        r"$A_\mathrm{sim}$ [m] & $A_\mathrm{carriage}$ [m] & "
        r"$V_\mathrm{rms}$ [V] & $\overline{P}_\mathrm{bypass}$ [W] \\"
    )
    lines.append(r"\midrule")

    for _, row in summary.sort_values("R_ext_ohm").iterrows():
        lines.append(
            f"{row['R_ext_ohm']:.1f} & "
            f"{row['R_tot_ohm_mean']:.1f} & "
            f"{pm(row['simulator_amplitude_m_mean'], row['simulator_amplitude_m_sd'], 3)} & "
            f"{pm(row['carriage_translation_amplitude_m_mean'], row['carriage_translation_amplitude_m_sd'], 3)} & "
            f"{pm(row['vgen_rms_mean_V_mean'], row['vgen_rms_mean_V_sd'], 2)} & "
            f"{pm(row['p_bypass_mean_W_mean'], row['p_bypass_mean_W_sd'], 2)} \\\\"
        )

    lines.append(r"\bottomrule")
    lines.append(r"\end{tabular}")
    lines.append(r"\end{table}")
    path.write_text("\n".join(lines), encoding="utf-8")



# ----------------------------- plotting helpers -----------------------------

def apply_plot_defaults() -> None:
    plt.rcParams.update(
        {
            "figure.dpi": 120,
            "savefig.dpi": FIG_DPI,
            "font.size": 10,
            "axes.titlesize": 11,
            "axes.labelsize": 10,
            "legend.fontsize": 9,
            "xtick.labelsize": 9,
            "ytick.labelsize": 9,
            "axes.grid": True,
            "grid.alpha": 0.3,
            "lines.linewidth": 1.8,
            "errorbar.capsize": 4,
        }
    )


def save_figure(fig: plt.Figure, path: Path) -> None:
    fig.savefig(path, bbox_inches="tight")
    plt.close(fig)


def sorted_summary(summary: pd.DataFrame) -> pd.DataFrame:
    return summary.sort_values("R_ext_ohm").reset_index(drop=True)


def x_jitter(x: float, n: int, width: float = 0.10) -> np.ndarray:
    if n <= 1:
        return np.array([x])
    return x + np.linspace(-width, width, n)


def plot_with_runs(
    ax: plt.Axes,
    run_metrics: pd.DataFrame,
    summary: pd.DataFrame,
    y_field: str,
    y_label: str,
    title: str,
    y_summary_mean_field: str | None = None,
    y_summary_sd_field: str | None = None,
) -> None:
    summary = sorted_summary(summary)
    if y_summary_mean_field is None:
        y_summary_mean_field = f"{y_field}_mean"
    if y_summary_sd_field is None:
        y_summary_sd_field = f"{y_field}_sd"

    x = summary["R_tot_ohm_mean"].to_numpy(dtype=float)
    y = summary[y_summary_mean_field].to_numpy(dtype=float)
    yerr = summary[y_summary_sd_field].to_numpy(dtype=float)

    ax.errorbar(x, y, yerr=yerr, marker="o", linestyle="-", label="Mean ± SD")

    for _, row in summary.iterrows():
        r_ext = row["R_ext_ohm"]
        r_tot = row["R_tot_ohm_mean"]
        vals = run_metrics.loc[run_metrics["R_ext_ohm"] == r_ext, y_field].to_numpy(dtype=float)
        ax.scatter(x_jitter(r_tot, len(vals), width=0.12), vals, s=28, alpha=0.75, label="_nolegend_")
        ax.annotate(f"{r_ext:g} Ω", (r_tot, row[y_summary_mean_field]), xytext=(0, 8), textcoords="offset points", ha="center", fontsize=8)

    ax.set_xlabel(r"Effective total resistance $R_\mathrm{tot}=R_\mathrm{ext}+R_\mathrm{shunt}$ [$\Omega$]")
    ax.set_ylabel(y_label)
    ax.set_title(title)
    ax.legend(loc="best")


def plot_combined_power_and_motion(run_metrics: pd.DataFrame, summary: pd.DataFrame, output_dir: Path) -> None:
    s = sorted_summary(summary)
    x = s["R_tot_ohm_mean"].to_numpy(dtype=float)

    fig, axes = plt.subplots(nrows=1, ncols=2, figsize=(11.8, 4.8), constrained_layout=True)

    # Panel (a): mean measured power versus load, with individual runs.
    ax = axes[0]
    ax.errorbar(
        x,
        s["p_bypass_mean_W_mean"],
        yerr=s["p_bypass_mean_W_sd"],
        marker="o",
        linestyle="-",
        label="Mean ± SD",
    )
    for _, row in s.iterrows():
        r_ext = row["R_ext_ohm"]
        r_tot = row["R_tot_ohm_mean"]
        vals = run_metrics.loc[run_metrics["R_ext_ohm"] == r_ext, "p_bypass_mean_W"].to_numpy(dtype=float)
        ax.scatter(x_jitter(r_tot, len(vals), width=0.12), vals, s=28, alpha=0.75, label="_nolegend_")
        ax.annotate(f"{r_ext:g} Ω", (r_tot, row["p_bypass_mean_W_mean"]), xytext=(0, 8), textcoords="offset points", ha="center", fontsize=8)
    ax.set_xlabel(r"Effective total resistance $R_\mathrm{tot}=R_\mathrm{ext}+R_\mathrm{shunt}$ [$\Omega$]")
    ax.set_ylabel("Average bypass-path power [W]")
    ax.set_title("(a) Electrical power versus load")
    ax.legend(loc="best")

    # Panel (b): simulator and carriage amplitudes versus load.
    ax = axes[1]
    ax.errorbar(
        x,
        s["simulator_amplitude_m_mean"],
        yerr=s["simulator_amplitude_m_sd"],
        marker="o",
        linestyle="-",
        label="Measured simulator amplitude",
    )
    ax.errorbar(
        x,
        s["carriage_translation_amplitude_m_mean"],
        yerr=s["carriage_translation_amplitude_m_sd"],
        marker="s",
        linestyle="-",
        label="Carriage translation amplitude",
    )
    for _, row in s.iterrows():
        ax.annotate(
            f"{row['R_ext_ohm']:g} Ω",
            (row["R_tot_ohm_mean"], row["carriage_translation_amplitude_m_mean"]),
            xytext=(0, 8),
            textcoords="offset points",
            ha="center",
            fontsize=8,
        )
    ax.set_xlabel(r"Effective total resistance $R_\mathrm{tot}=R_\mathrm{ext}+R_\mathrm{shunt}$ [$\Omega$]")
    ax.set_ylabel("Fitted amplitude [m]")
    ax.set_title("(b) Mechanical response versus load")
    ax.legend(loc="best")

    save_figure(fig, output_dir / "fig_02_benchmark_power_and_motion_vs_load.png")


def choose_representative_runs(run_metrics: pd.DataFrame, plot_data: dict[str, dict]) -> list[dict]:
    representatives: list[dict] = []
    for r_ext, group in run_metrics.groupby("R_ext_ohm", sort=True):
        mean_power = safe_mean(group["p_bypass_mean_W"])
        idx = (group["p_bypass_mean_W"] - mean_power).abs().idxmin()
        row = run_metrics.loc[idx]
        key = f"{row['R_ext_ohm']:g}ohm_{row['run_timestamp']}"
        representatives.append(plot_data[key])
    return representatives


def plot_representative_timeseries(
    run_metrics: pd.DataFrame,
    plot_data: dict[str, dict],
    output_dir: Path,
) -> None:
    reps = choose_representative_runs(run_metrics, plot_data)
    n = len(reps)

    fig, axes = plt.subplots(
        nrows=n,
        ncols=2,
        figsize=(13.5, max(8.5, 2.35 * n)),
        constrained_layout=True,
    )
    if n == 1:
        axes = np.array([axes])

    for row_idx, data in enumerate(reps):
        ax_motion = axes[row_idx, 0]
        ax_voltage = axes[row_idx, 1]

        t0 = min(np.nanmin(data["sim_t"]), np.nanmin(data["gen_t"]))

        ax_motion.plot(
            data["sim_t"] - t0,
            data["sim_reference_detrended"],
            label="Simulator reference",
        )
        ax_motion.plot(
            data["sim_t"] - t0,
            data["sim_measured_detrended"],
            label="Measured simulator",
        )
        ax_motion.plot(
            data["gen_t"] - t0,
            data["gen_translation_detrended_m"],
            label="Carriage translation",
        )
        ax_motion.set_ylabel("Detrended motion [m]")
        ax_motion.set_title(
            f"{data['R_ext_ohm']:g} Ω external load (Rtot≈{data['R_tot_ohm']:.1f} Ω)"
        )
        if row_idx == n - 1:
            ax_motion.set_xlabel("Time in steady window [s]")
        ax_motion.legend(loc="upper right")

        ax_voltage.plot(data["gen_t"] - t0, data["vgen_inst"], label="Instantaneous generator voltage")
        ax_voltage.set_ylabel("Voltage [V]")
        ax_voltage.set_title(f"Generator voltage, mean P={data['p_bypass_mean_W']:.2f} W")
        if row_idx == n - 1:
            ax_voltage.set_xlabel("Time in steady window [s]")
        ax_voltage.legend(loc="upper right")

    fig.suptitle("Representative steady-state windows from each tested load", fontsize=13)
    save_figure(fig, output_dir / "fig_01_steady_state_time_series.png")


def make_plots(run_metrics: pd.DataFrame, summary: pd.DataFrame, plot_data: dict[str, dict], output_dir: Path) -> None:
    apply_plot_defaults()

    plot_representative_timeseries(run_metrics, plot_data, output_dir)

    # Combined two-panel figure: power and motion versus load.
    plot_combined_power_and_motion(run_metrics, summary, output_dir)

    # Main power result.
    fig, ax = plt.subplots(figsize=(7.4, 4.8), constrained_layout=True)
    plot_with_runs(
        ax,
        run_metrics,
        summary,
        "p_bypass_mean_W",
        "Average bypass-path power [W]",
        "Measured steady-state power versus load",
        "p_bypass_mean_W_mean",
        "p_bypass_mean_W_sd",
    )
    save_figure(fig, output_dir / "fig_02_power_vs_load.png")

    # Motion response.
    s = sorted_summary(summary)
    fig, ax = plt.subplots(figsize=(7.6, 5.0), constrained_layout=True)
    x = s["R_tot_ohm_mean"].to_numpy(dtype=float)
    ax.errorbar(
        x,
        s["simulator_amplitude_m_mean"],
        yerr=s["simulator_amplitude_m_sd"],
        marker="o",
        linestyle="-",
        label="Measured simulator amplitude",
    )
    ax.errorbar(
        x,
        s["carriage_translation_amplitude_m_mean"],
        yerr=s["carriage_translation_amplitude_m_sd"],
        marker="s",
        linestyle="-",
        label="Carriage translation amplitude",
    )
    ax.axhline(NOMINAL_COMMAND_AMPLITUDE_M, linestyle="--", linewidth=1.2, label="Command/reference amplitude")
    for _, row in s.iterrows():
        ax.annotate(f"{row['R_ext_ohm']:g} Ω", (row["R_tot_ohm_mean"], row["carriage_translation_amplitude_m_mean"]), xytext=(0, 8), textcoords="offset points", ha="center", fontsize=8)
    ax.set_xlabel(r"Effective total resistance $R_\mathrm{tot}$ [$\Omega$]")
    ax.set_ylabel("Fitted amplitude [m]")
    ax.set_title("Mechanical response versus electrical load")
    ax.legend(loc="best")
    save_figure(fig, output_dir / "fig_03_motion_amplitude_vs_load.png")

    # Voltage and current, separated into two panels for readability.
    fig, axes = plt.subplots(nrows=2, ncols=1, figsize=(7.4, 7.0), sharex=True, constrained_layout=True)
    axes[0].errorbar(
        x,
        s["vgen_rms_mean_V_mean"],
        yerr=s["vgen_rms_mean_V_sd"],
        marker="o",
        linestyle="-",
        label=r"$V_\mathrm{gen,rms}$",
    )
    axes[0].set_ylabel("RMS voltage [V]")
    axes[0].set_title("Electrical RMS response versus load")
    axes[0].legend(loc="best")

    axes[1].errorbar(
        x,
        s["current_rms_est_A_mean"],
        yerr=s["current_rms_est_A_sd"],
        marker="s",
        linestyle="-",
        label=r"$I_\mathrm{rms}$ estimate",
    )
    axes[1].set_xlabel(r"Effective total resistance $R_\mathrm{tot}$ [$\Omega$]")
    axes[1].set_ylabel("RMS current [A]")
    axes[1].legend(loc="best")
    save_figure(fig, output_dir / "fig_04_voltage_current_vs_load.png")

    # Power-motion trade-off.
    fig, ax = plt.subplots(figsize=(7.4, 5.0), constrained_layout=True)
    for r_ext, group in run_metrics.groupby("R_ext_ohm", sort=True):
        ax.scatter(
            group["carriage_translation_amplitude_m"],
            group["p_bypass_mean_W"],
            s=48,
            label=f"{r_ext:g} Ω ext.",
        )

    ax.plot(
        s["carriage_translation_amplitude_m_mean"],
        s["p_bypass_mean_W_mean"],
        marker="o",
        linestyle="-",
        label="Load means",
    )
    ax.set_xlabel("Fitted carriage translation amplitude [m]")
    ax.set_ylabel("Average bypass-path power [W]")
    ax.set_title("Power versus carriage motion amplitude")
    ax.legend(loc="best")
    save_figure(fig, output_dir / "fig_05_power_vs_carriage_amplitude.png")

    # Simulator achieved amplitude and period-tracking accuracy.
    #
    # The lower panel uses period error in milliseconds rather than absolute
    # period in seconds. The measured values are all close to 1.2 s, so this
    # scale shows the small tracking error without relying on axis offset
    # notation.
    fig, axes = plt.subplots(nrows=2, ncols=1, figsize=(7.5, 7.0), sharex=True, constrained_layout=True)

    axes[0].errorbar(
        x,
        s["simulator_amplitude_m_mean"],
        yerr=s["simulator_amplitude_m_sd"],
        marker="o",
        linestyle="-",
        label="Measured simulator amplitude",
    )
    axes[0].axhline(
        NOMINAL_COMMAND_AMPLITUDE_M,
        linestyle="--",
        linewidth=1.2,
        label="Nominal command",
    )
    axes[0].set_ylabel("Amplitude [m]")
    axes[0].set_title("Achieved simulator displacement amplitude")
    axes[0].legend(loc="best")

    period_error_ms = (s["period_s_mean"].to_numpy(dtype=float) - NOMINAL_COMMAND_PERIOD_S) * 1000.0
    period_error_sd_ms = s["period_s_sd"].to_numpy(dtype=float) * 1000.0

    axes[1].errorbar(
        x,
        period_error_ms,
        yerr=period_error_sd_ms,
        marker="s",
        linestyle="none",
        label="Mean period error",
    )
    axes[1].axhline(0.0, linestyle="--", linewidth=1.2, label="Nominal command")

    finite_err = np.asarray(period_error_ms[np.isfinite(period_error_ms)], dtype=float)
    finite_sd = np.asarray(period_error_sd_ms[np.isfinite(period_error_sd_ms)], dtype=float)
    if finite_err.size:
        max_abs = float(np.nanmax(np.abs(finite_err)))
        max_sd = float(np.nanmax(finite_sd)) if finite_sd.size else 0.0
        ylim = max(0.05, 1.25 * (max_abs + max_sd))
        axes[1].set_ylim(-ylim, ylim)

        axes[1].text(
            0.02,
            0.95,
            f"Mean period within ±{max_abs:.3f} ms of 1.2 s",
            transform=axes[1].transAxes,
            va="top",
            ha="left",
            fontsize=9,
            bbox=dict(boxstyle="round,pad=0.3", facecolor="white", alpha=0.8, edgecolor="0.8"),
        )

    axes[1].set_xlabel(r"Effective total resistance $R_\mathrm{tot}$ [$\Omega$]")
    axes[1].set_ylabel("Period error from 1.2 s [ms]")
    axes[1].set_title("Period tracking accuracy")
    axes[1].legend(loc="best")
    save_figure(fig, output_dir / "fig_06_simulator_actual_vs_reference.png")

    # Useful damping proxy.
    fig, ax = plt.subplots(figsize=(7.4, 4.8), constrained_layout=True)
    plot_with_runs(
        ax,
        run_metrics,
        summary,
        "useful_electrical_damping_proxy_Ns_per_m",
        r"Useful damping proxy [N s m$^{-1}$]",
        "Load-side electrical damping proxy",
        "useful_electrical_damping_proxy_Ns_per_m_mean",
        "useful_electrical_damping_proxy_Ns_per_m_sd",
    )
    save_figure(fig, output_dir / "fig_07_damping_proxy_vs_load.png")

    # Diagnostic normalized power.
    fig, ax = plt.subplots(figsize=(7.4, 4.8), constrained_layout=True)
    plot_with_runs(
        ax,
        run_metrics,
        summary,
        "power_normalized_to_command_amp_W",
        "Amplitude-normalized power [W]",
        "Diagnostic power normalized to 0.17 m simulator amplitude",
        "power_normalized_to_command_amp_W_mean",
        "power_normalized_to_command_amp_W_sd",
    )
    save_figure(fig, output_dir / "fig_08_power_normalized_to_command_amp.png")


# ----------------------------- main -----------------------------

def main() -> None:
    args = parse_args()
    here = script_dir()
    data_root = find_data_root(args.data, here)

    output_dir = args.output.expanduser().resolve() if args.output is not None else here / "output"
    output_dir.mkdir(parents=True, exist_ok=True)

    runs = discover_runs(data_root)

    metrics_rows: list[dict] = []
    plot_data: dict[str, dict] = {}

    for run in runs:
        print(f"Analysing {run.load_folder} / {run.timestamp}")
        metrics, pdata = analyse_run(run, args.start_trim_cycles, args.end_trim_cycles)
        metrics_rows.append(metrics)
        plot_data[pdata["run_key"]] = pdata

    run_metrics = pd.DataFrame(metrics_rows).sort_values(["R_ext_ohm", "run_timestamp"]).reset_index(drop=True)
    summary = build_summary(run_metrics)

    run_metrics.to_csv(output_dir / "run_metrics.csv", index=False)
    summary.to_csv(output_dir / "summary_by_load.csv", index=False)
    write_latex_table(summary, output_dir / "table_steady_state_summary.tex")
    make_plots(run_metrics, summary, plot_data, output_dir)

    best = summary.loc[summary["p_bypass_mean_W_mean"].idxmax()]
    print("")
    print("Done.")
    print(f"Output written to: {output_dir}")
    print(
        f"Best measured mean power: {best['p_bypass_mean_W_mean']:.3f} W "
        f"at Rext={best['R_ext_ohm']:.1f} ohm (Rtot≈{best['R_tot_ohm_mean']:.1f} ohm)."
    )


if __name__ == "__main__":
    main()
