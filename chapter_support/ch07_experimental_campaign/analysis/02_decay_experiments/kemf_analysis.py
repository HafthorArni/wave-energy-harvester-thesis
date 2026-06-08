"""
Supplementary Decay Analysis: K_emf Cross-Validation
=====================================================
Extracts the electromechanical coupling constant K_emf from the
voltage–speed relationship during free-decay tests and compares it
with the value inferred from the damping decomposition.

Physics:
  Open circuit:  V_gen = K_emf × v             (no current, terminal V = EMF)
  Loaded bypass: V_gen = K_emf × v × R_path / R_circuit
      where R_path = R_ext + R_shunt, R_circuit = R_coil + R_ext + R_shunt

The script also computes per-decay energy partition to show what
fraction of the initial stored energy is captured electrically.

Usage:
  Place this script in:
    analysis/02_decay_experiments/kemf_analysis.py

  Then run:
    python kemf_analysis.py

Default folder layout:
  experiments/
    analysis/
      02_decay_experiments/
        kemf_analysis.py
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
  python kemf_analysis.py --base-dir PATH --output-dir PATH
"""

from __future__ import annotations
import math
import sys
from pathlib import Path
from typing import Dict, List, Tuple
import argparse

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np
import pandas as pd
from scipy.signal import savgol_filter
from scipy.stats import linregress


# Shared repository-relative path discovery.
_ANALYSIS_DIR_FOR_IMPORT = Path(__file__).resolve().parents[1]
if str(_ANALYSIS_DIR_FOR_IMPORT) not in sys.path:
    sys.path.insert(0, str(_ANALYSIS_DIR_FOR_IMPORT))
from path_helpers import experimental_data_dir, find_repository_root

# ============================================================
# Logger Setup
# ============================================================
class Logger:
    """Duplicates sys.stdout to both the terminal and a log file."""
    def __init__(self, filepath: Path):
        self.terminal = sys.stdout
        self.log = open(filepath, "w", encoding="utf-8")

    def write(self, message):
        self.terminal.write(message)
        self.log.write(message)

    def flush(self):
        self.terminal.flush()
        self.log.flush()

# ============================================================
plt.rcParams.update({
    "font.family": "serif", "font.size": 11,
    "axes.labelsize": 12, "axes.titlesize": 13,
    "legend.fontsize": 9, "figure.dpi": 150,
    "savefig.dpi": 300, "savefig.bbox": "tight",
    "axes.grid": True, "grid.alpha": 0.3,
})

# ============================================================
# Setup (must match main decay script)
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
    "Open circuit": "#1b9e77", "19.7 Ω": "#d95f02", "9.8 Ω": "#7570b3",
    "5.0 Ω": "#e7298a", "3.2 Ω": "#66a61e", "2.0 Ω": "#e6ab02",
}

R_COIL_PARALLEL = 9.1 / 3   # 3 coils in parallel ≈ 3.03 Ω
R_COIL = R_COIL_PARALLEL


def list_csvs_by_load(base_dir: Path) -> Dict[str, List[Path]]:
    out = {k: [] for k in LOAD_ORDER}
    for label, info in LOAD_INFO.items():
        folder_path = base_dir / info["folder"]
        if folder_path.exists():
            out[label] = sorted(folder_path.glob("*.csv"))
    return out


def compute_velocity_from_translation(t_s, x_cm):
    """Differentiate smoothed translation to get velocity in m/s."""
    dt = np.median(np.diff(t_s))
    if dt <= 0 or len(x_cm) < 7:
        return np.zeros_like(x_cm)
    n = max(7, int(round(0.10 / dt)))
    if n % 2 == 0:
        n += 1
    n = min(n, len(x_cm) - 1)
    if n < 5:
        return np.gradient(x_cm / 100.0, t_s)
    if n % 2 == 0:
        n -= 1
    x_smooth = savgol_filter(x_cm / 100.0, n, polyorder=2, mode="interp")
    return np.gradient(x_smooth, t_s)


def detect_fast_phase(t, v, x_cm):
    """
    Find the time window where the carriage is moving fast (the main decay).
    Returns a boolean mask for samples where |v| is significant.
    """
    v_abs = np.abs(v)
    v_peak = np.nanmax(v_abs)
    if v_peak < 0.01:
        return np.zeros(len(t), dtype=bool)
    # Use samples where speed exceeds 8% of peak speed
    threshold = 0.08 * v_peak
    return v_abs > threshold

def fit_voltage_speed(v, vgen, force_zero_intercept=True):
    """
    Fit |V_gen| = slope*|v| (+ intercept).

    The physical EMF relation passes through the origin. The default therefore
    uses a through-origin fit. An ordinary-intercept fit can be enabled with
    --allow-intercept as a diagnostic.
    """
    v = np.asarray(v, dtype=float)
    y = np.asarray(vgen, dtype=float)
    good = np.isfinite(v) & np.isfinite(y) & (v > 0.02) & (y > 0)
    if good.sum() < 5:
        return np.nan, np.nan, np.nan, np.nan, 0

    x = v[good]
    yy = y[good]

    if force_zero_intercept:
        slope = float(np.sum(x * yy) / np.sum(x * x))
        intercept = 0.0
        yhat = slope * x
        # Through-origin R²: compares residual energy against energy around zero.
        r2 = float(1.0 - np.sum((yy - yhat) ** 2) / max(np.sum(yy ** 2), 1e-12))
        dof = max(1, len(x) - 1)
        sigma2 = float(np.sum((yy - yhat) ** 2) / dof)
        std_err = float(math.sqrt(sigma2 / np.sum(x * x)))
        return slope, intercept, r2, std_err, int(good.sum())

    slope, intercept, r_value, _, std_err = linregress(x, yy)
    return float(slope), float(intercept), float(r_value**2), float(std_err), int(good.sum())


def load_damping_kemf(output_dir: Path):
    """
    Read the K_emf estimate generated by decay_analysis.py, if available.
    This lets the voltage-speed estimate be compared directly against the
    damping-decomposition estimate in the same output folder.
    """
    fit_path = output_dir / "damping_fit_summary.csv"
    if not fit_path.exists():
        return None
    try:
        fit = pd.read_csv(fit_path)
        if fit.empty:
            return None
        return {
            "K_emf": float(fit["K_emf_from_damping_Vs_per_m"].iloc[0]),
            "K_emf_std": float(fit["K_emf_from_damping_std_err"].iloc[0]),
            "R2_origin": float(fit["r_squared_through_origin"].iloc[0]),
            "slope_K2": float(fit["slope_Kemf_squared"].iloc[0]),
            "source_file": str(fit_path),
        }
    except Exception:
        return None


def estimate_open_circuit_fn(output_dir: Path, fallback_hz=0.837):
    """
    Use the open-circuit natural frequency identified by decay_analysis.py
    for the energy-partition estimate. Falls back to the previous hard-coded
    value if run_metrics.csv is not available.
    """
    metrics_path = output_dir / "run_metrics.csv"
    if not metrics_path.exists():
        return fallback_hz, "fallback"
    try:
        df = pd.read_csv(metrics_path)
        vals = df.loc[df["load_label"] == "Open circuit", "omega_n_hz"].dropna()
        vals = vals[np.isfinite(vals)]
        if len(vals):
            return float(np.median(vals)), "run_metrics.csv"
    except Exception:
        pass
    return fallback_hz, "fallback"


def save_kemf_tables(kemf_per_load, damping_k, output_dir: Path):
    """Save per-load K_emf estimates and the cross-validation comparison."""
    rows = []
    for label in LOAD_ORDER:
        if label not in kemf_per_load:
            continue
        d = kemf_per_load[label]
        rows.append({
            "load_label": label,
            "method": d.get("method", ""),
            "fit_type": d.get("fit_type", ""),
            "n_points": d.get("n_points", np.nan),
            "slope_terminal_Vs_per_m": d.get("slope", np.nan),
            "intercept_V": d.get("intercept", np.nan),
            "fit_R_squared": d.get("R²", np.nan),
            "slope_std_err": d.get("std_err", np.nan),
            "R_path_ohm": d.get("R_path", np.nan),
            "R_circuit_ohm": d.get("R_circuit", np.nan),
            "K_emf_Vs_per_m": d.get("K_emf", np.nan),
        })
    kdf = pd.DataFrame(rows)
    kdf.to_csv(output_dir / "kemf_by_load.csv", index=False)

    comp_rows = []
    if "Open circuit" in kemf_per_load:
        d = kemf_per_load["Open circuit"]
        comp_rows.append({
            "estimate": "Voltage-speed, open circuit",
            "K_emf_Vs_per_m": d.get("K_emf", np.nan),
            "std_err": d.get("std_err", np.nan)        })
    if not kdf.empty:
        vals = kdf["K_emf_Vs_per_m"].dropna()
        comp_rows.append({
            "estimate": "Voltage-speed, mean across usable loads",
            "K_emf_Vs_per_m": float(vals.mean()) if len(vals) else np.nan,
            "std_err": float(vals.std(ddof=1)) if len(vals) > 1 else 0.0        })
    if damping_k is not None:
        comp_rows.append({
            "estimate": "Damping decomposition",
            "K_emf_Vs_per_m": damping_k["K_emf"],
            "std_err": damping_k["K_emf_std"]        })
    cdf = pd.DataFrame(comp_rows)
    cdf.to_csv(output_dir / "kemf_cross_validation.csv", index=False)

    try:
        kdf.to_latex(output_dir / "kemf_by_load.tex", index=False, escape=False)
        cdf.to_latex(output_dir / "kemf_cross_validation.tex", index=False, escape=False)
    except Exception:
        pass

    print("  → kemf_by_load.csv")
    print("  → kemf_cross_validation.csv")
    print("  → kemf_by_load.tex")
    print("  → kemf_cross_validation.tex")
    return kdf, cdf




# ============================================================
# Main analysis
# ============================================================
def main():
    parser = argparse.ArgumentParser(description="K_emf cross-validation analysis")

    # This script is intended to live in:
    #   experiments/analysis/02_decay_experiments/kemf_analysis.py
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
    parser.add_argument("--r-coil", type=float, default=R_COIL,
                        help="Total coil resistance (parallel or series) [Ω]")
    parser.add_argument("--allow-intercept", action="store_true",
                        help="Use an ordinary linear fit with an intercept. Default is the physical through-origin fit.")
    args = parser.parse_args()

    REPOSITORY_ROOT = None if args.base_dir else find_repository_root(SCRIPT_DIR)
    BASE_DIR = Path(args.base_dir).expanduser() if args.base_dir else experimental_data_dir(SCRIPT_DIR, "decay_experiments")
    OUT_DIR = Path(args.output_dir).expanduser() if args.output_dir else DEFAULT_OUT_DIR
    BASE_DIR = BASE_DIR.resolve()
    OUT_DIR = OUT_DIR.resolve()
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    
    # Initialize the logger to save printed output
    log_path = OUT_DIR / "console_output_log.txt"
    sys.stdout = Logger(log_path)
    
    R_coil = args.r_coil
    force_zero_intercept = not args.allow_intercept

    print(f"Script directory : {SCRIPT_DIR}")
    print(f"Repository root : {REPOSITORY_ROOT if REPOSITORY_ROOT is not None else 'not used (--base-dir provided)'}")
    print(f"Data directory   : {BASE_DIR}")
    print(f"Output directory : {OUT_DIR}")
    print(f"Assumed total coil resistance (parallel): {R_coil:.2f} Ω")
    print(f"Voltage-speed fit: {'through-origin physical fit' if force_zero_intercept else 'ordinary intercept fit'}\n")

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
    # Collect (|v|, |V_gen|) pairs and infer K_emf per load
    # ================================================================
    all_v_vgen: Dict[str, List[Tuple[np.ndarray, np.ndarray]]] = {}
    kemf_per_load = {}

    for label in LOAD_ORDER:
        info = LOAD_INFO[label]
        r_ext = info["r_ext"]
        r_total_path = info["r_total"]  # R_ext + R_shunt

        all_speeds = []
        all_voltages = []

        for fpath in csvs_by_load[label]:
            df = pd.read_csv(fpath)
            if "vgen_inst" not in df.columns or "translation_cm" not in df.columns:
                continue

            t = (df["pc_recv_unix_ms"].to_numpy(float) - df["pc_recv_unix_ms"].iloc[0]) / 1000.0
            x_cm = df["translation_cm"].to_numpy(float)
            vgen = df["vgen_inst"].to_numpy(float)

            # Compute velocity from translation derivative
            v = compute_velocity_from_translation(t, x_cm)

            # Select the fast-moving phase only
            fast = detect_fast_phase(t, v, x_cm)
            if fast.sum() < 5:
                continue

            v_fast = np.abs(v[fast])
            vgen_fast = np.abs(vgen[fast])

            all_speeds.append(v_fast)
            all_voltages.append(vgen_fast)

        if not all_speeds:
            continue

        v_all = np.concatenate(all_speeds)
        vgen_all = np.concatenate(all_voltages)
        all_v_vgen[label] = (v_all, vgen_all)

        # Fit V_gen = slope × |v|. By default this is constrained through
        # the origin because the physical EMF relation has V=0 at v=0.
        slope, intercept, r2, std_err, n_points = fit_voltage_speed(
            v_all, vgen_all, force_zero_intercept=force_zero_intercept
        )
        if not np.isfinite(slope):
            continue

        fit_type = "through-origin" if force_zero_intercept else "ordinary intercept"

        if label == "Open circuit":
            # V_gen = EMF = K_emf × v  (no load, no current)
            K_emf_direct = slope
            kemf_per_load[label] = {
                "slope": slope, "intercept": intercept, "R²": r2,
                "K_emf": K_emf_direct, "std_err": std_err,
                "method": "direct (open circuit)", "fit_type": fit_type,
                "n_points": n_points,
            }
        else:
            # V_gen = EMF × R_path / (R_coil + R_path)
            # So slope = K_emf × R_path / (R_coil + R_path)
            # Therefore K_emf = slope × (R_coil + R_path) / R_path
            if np.isnan(r_total_path) or r_total_path <= 0:
                continue
            R_circuit = R_coil + r_total_path
            K_emf_loaded = slope * R_circuit / r_total_path
            kemf_per_load[label] = {
                "slope": slope, "intercept": intercept, "R²": r2,
                "K_emf": K_emf_loaded, "std_err": std_err,
                "R_path": r_total_path, "R_circuit": R_circuit,
                "method": "loaded bypass", "fit_type": fit_type,
                "n_points": n_points,
            }

    # ================================================================
    # Print K_emf results
    # ================================================================
    print("=" * 80)
    print("K_emf EXTRACTION FROM VOLTAGE–SPEED RELATIONSHIP")
    print("=" * 80)
    kemf_values = []
    for label in LOAD_ORDER:
        if label not in kemf_per_load:
            continue
        d = kemf_per_load[label]
        print(f"  {label:15s}: slope = {d['slope']:.3f} V·s/m,  "
              f"K_emf = {d['K_emf']:.3f} V·s/m,  R² = {d['R²']:.3f}  ({d['method']})")
        kemf_values.append(d["K_emf"])

    if kemf_values:
        K_mean = np.mean(kemf_values)
        K_std = np.std(kemf_values, ddof=1) if len(kemf_values) > 1 else 0
        K_oc = kemf_per_load.get("Open circuit", {}).get("K_emf", np.nan)
        print(f"\n  Open-circuit K_emf (cleanest):  {K_oc:.3f} V·s/m  →  K² = {K_oc**2:.1f}")
        print(f"  Mean K_emf across all loads:    {K_mean:.3f} ± {K_std:.3f} V·s/m")
        print(f"  (Compare K² with damping decomposition from decay_analysis)")
    damping_k = load_damping_kemf(OUT_DIR)
    if damping_k is not None:
        print(f"  Damping-decomposition K_emf: {damping_k['K_emf']:.3f} ± {damping_k['K_emf_std']:.3f} V·s/m "
              f"(through-origin R² = {damping_k['R2_origin']:.3f})")
    else:
        print("  Damping-decomposition K_emf not found. Run decay_analysis.py first to create damping_fit_summary.csv.")

    kdf, cross_df = save_kemf_tables(kemf_per_load, damping_k, OUT_DIR)
    print("=" * 80 + "\n")

    # ================================================================
    # PLOT 1: V_gen vs speed scatter + fits for each load
    # ================================================================
    fig, axes = plt.subplots(2, 3, figsize=(14, 8), constrained_layout=True)
    fig.suptitle("|V_gen| vs |v| during free decay — K_emf extraction",
                 fontweight="bold", fontsize=14)

    for idx, label in enumerate(LOAD_ORDER):
        ax = axes.flat[idx]
        color = LOAD_COLORS[label]

        if label not in all_v_vgen:
            ax.set_title(f"{label}\n(no data)")
            continue

        v_all, vgen_all = all_v_vgen[label]
        ax.scatter(v_all, vgen_all, s=3, alpha=0.3, color=color, rasterized=True)

        if label in kemf_per_load:
            d = kemf_per_load[label]
            v_line = np.linspace(0, v_all.max() * 1.05, 100)
            ax.plot(v_line, d["slope"] * v_line + d["intercept"],
                    "k--", lw=1.5,
                    label=f"K_emf = {d['K_emf']:.2f} V·s/m\nR² = {d['R²']:.3f}")
            ax.legend(fontsize=8)

        ax.set_xlabel("|v| [m/s]")
        ax.set_ylabel("|V_gen| [V]")
        ax.set_xlim(left=0)
        ax.set_ylim(bottom=0)
        ax.set_title(label, fontsize=11)

    fig.savefig(OUT_DIR / "fig_kemf_voltage_speed.png")
    plt.close(fig)
    print(f"  → fig_kemf_voltage_speed.png")

    # ================================================================
    # PLOT 2: K_emf comparison bar chart
    # ================================================================
    if kemf_values:
        fig, ax = plt.subplots(figsize=(8, 5), constrained_layout=True)
        labels_k = [l for l in LOAD_ORDER if l in kemf_per_load]
        x = np.arange(len(labels_k))
        k_vals = [kemf_per_load[l]["K_emf"] for l in labels_k]
        colors_k = [LOAD_COLORS[l] for l in labels_k]

        ax.bar(x, k_vals, color=colors_k, edgecolor="0.3", lw=0.5)

        # Open-circuit value as horizontal reference (cleanest estimate)
        if "Open circuit" in kemf_per_load:
            K_oc = kemf_per_load["Open circuit"]["K_emf"]
            ax.axhline(K_oc, color="k", ls="--", lw=1.5,
                        label=f"Open-circuit K_emf = {K_oc:.2f} V·s/m")
            ax.fill_between([-0.5, len(x)-0.5], K_oc * 0.85, K_oc * 1.15,
                             color="0.5", alpha=0.12, label="± 15% around open-circuit")

        if damping_k is not None:
            Kd = damping_k["K_emf"]
            Kd_std = damping_k["K_emf_std"]
            ax.axhline(Kd, color="C3", ls=":", lw=2.0,
                       label=f"Damping-fit K_emf = {Kd:.2f}±{Kd_std:.2f}")

        ax.set_xticks(x, labels_k, rotation=30, ha="right")
        ax.set_ylabel("K_emf [V·s/m]")
        ax.set_title(f"K_emf per load condition (R_coil = {R_coil:.2f} Ω, parallel)",
                      fontweight="bold")
        ax.legend(loc="best", fontsize=9)
        ax.set_ylim(bottom=0)

        fig.savefig(OUT_DIR / "fig_kemf_comparison.png")
        plt.close(fig)
        print(f"  → fig_kemf_comparison.png")

    if not cross_df.empty:
        fig, ax = plt.subplots(figsize=(8.5, 4.8), constrained_layout=True)
        labels_cv = cross_df["estimate"].tolist()
        xcv = np.arange(len(labels_cv))
        kvals = cross_df["K_emf_Vs_per_m"].to_numpy(dtype=float)
        kerr = cross_df["std_err"].to_numpy(dtype=float)
        ax.bar(xcv, kvals, yerr=kerr, capsize=4, edgecolor="0.3", lw=0.5)
        ax.set_xticks(xcv, labels_cv, rotation=20, ha="right")
        ax.set_ylabel("K_emf [V s m$^{-1}$]")
        ax.set_title("K_emf cross-validation: voltage-speed vs damping", fontweight="bold")
        ax.set_ylim(bottom=0)
        fig.savefig(OUT_DIR / "fig_kemf_cross_validation.png")
        plt.close(fig)
        print(f"  → fig_kemf_cross_validation.png")

    # ================================================================
    # PLOT 3: Energy partition across loads
    # ================================================================
    # Estimate initial PE from measured open-circuit ω_n and x0.
    # Prefer the value generated by decay_analysis.py instead of hard-coding.
    omega_n_hz, omega_source = estimate_open_circuit_fn(OUT_DIR, fallback_hz=0.837)
    omega_n_rad = 2 * math.pi * omega_n_hz
    m = 6.5
    k_eff = m * omega_n_rad**2

    print(f"\nEstimated k_eff from measured ω_n: {k_eff:.1f} N/m "
          f"(ω_n source: {omega_source}, f_n = {omega_n_hz:.3f} Hz)")

    energy_rows = []
    for label in LOAD_ORDER:
        if label == "Open circuit":
            continue   # p_bypass is ADC noise for OC — no real extraction
        info = LOAD_INFO[label]
        for fpath in csvs_by_load[label]:
            df = pd.read_csv(fpath)
            t = (df["pc_recv_unix_ms"].to_numpy(float) - df["pc_recv_unix_ms"].iloc[0]) / 1000.0
            x_cm = df["translation_cm"].to_numpy(float)

            # Estimate x0 from the peak displacement
            dt = np.median(np.diff(t))
            n = max(5, int(round(0.15 / dt)))
            if n % 2 == 0:
                n += 1
            n = min(n, len(x_cm) - 1 if len(x_cm) % 2 == 0 else len(x_cm))
            if n < 5:
                continue
            if n % 2 == 0:
                n -= 1
            x_s = savgol_filter(x_cm, n, 2, mode="interp")
            settled = float(np.median(x_s[-max(8, int(0.12*len(x_s))):]))
            x0_m = float(np.max(x_s) - settled) / 100.0  # convert to meters

            E_initial = 0.5 * k_eff * x0_m**2

            # Electrical energy from p_bypass
            p = df["p_bypass"].to_numpy(float) if "p_bypass" in df.columns else np.zeros_like(t)
            # Only integrate during the actual decay (after release)
            peak_idx = int(np.argmax(x_s))
            p_decay = p[peak_idx:]
            t_decay = t[peak_idx:]
            E_elec = float(np.trapezoid(p_decay, t_decay)) if len(t_decay) > 1 else 0

            energy_rows.append({
                "label": label, "file": fpath.name,
                "x0_cm": x0_m * 100, "E_initial_J": E_initial,
                "E_elec_J": min(E_elec, E_initial),  # cap at E_init (physical limit)
                "eta_pct": min(100.0, 100 * E_elec / E_initial) if E_initial > 0 else np.nan,
            })

    edf = pd.DataFrame(energy_rows)

    fig, axes = plt.subplots(1, 2, figsize=(12, 5), constrained_layout=True)
    fig.suptitle("Energy partition per free-decay event", fontweight="bold", fontsize=14)

    # Panel (a): Stacked bar — electrical vs mechanical dissipation
    ax = axes[0]
    summary_rows = []
    for label in LOAD_ORDER:
        if label == "Open circuit":
            continue
        sub = edf[edf["label"] == label]
        if sub.empty:
            continue
        summary_rows.append({
            "label": label,
            "E_init": sub["E_initial_J"].mean(),
            "E_elec": sub["E_elec_J"].mean(),
            "E_elec_std": sub["E_elec_J"].std(ddof=1) if len(sub) > 1 else 0,
            "eta": sub["eta_pct"].mean(),
            "eta_std": sub["eta_pct"].std(ddof=1) if len(sub) > 1 else 0,
        })
    esum = pd.DataFrame(summary_rows)
    x = np.arange(len(esum))
    colors_e = [LOAD_COLORS[l] for l in esum["label"]]

    # Mechanical dissipation = E_initial - E_electrical
    E_mech = (esum["E_init"] - esum["E_elec"]).clip(lower=0)

    ax.bar(x, E_mech, color="0.75", edgecolor="0.3", lw=0.5, label="Mech. dissipation")
    ax.bar(x, esum["E_elec"], bottom=E_mech,
           color=colors_e, edgecolor="0.3", lw=0.5, label="Electrical extraction")
    ax.set_xticks(x, esum["label"].tolist(), rotation=30, ha="right")
    ax.set_ylabel("Energy [J]")
    ax.set_title("(a) Energy partition per decay")
    ax.legend(fontsize=8)

    # Panel (b): Extraction efficiency
    ax = axes[1]
    ax.bar(x, esum["eta"], yerr=esum["eta_std"],
           color=colors_e, capsize=4, edgecolor="0.3", lw=0.5)
    ax.set_xticks(x, esum["label"].tolist(), rotation=30, ha="right")
    ax.set_ylabel("η_elec [%]")
    ax.set_title("(b) Electrical extraction efficiency")
    ax.set_ylim(bottom=0)

    fig.savefig(OUT_DIR / "fig_energy_partition.png")
    plt.close(fig)
    print(f"  → fig_energy_partition.png")

    # Print energy summary
    print("\n" + "=" * 80)
    print("ENERGY PARTITION SUMMARY (loaded cases only)")
    print("=" * 80)
    print(f"  Estimated k_eff = {k_eff:.1f} N/m  (from ω_n = {omega_n_hz:.3f} Hz, m = {m} kg)")
    for _, row in esum.iterrows():
        print(f"  {row['label']:15s}: E_init = {row['E_init']:.2f} J,  "
              f"E_elec = {row['E_elec']:.3f} J,  "
              f"η = {row['eta']:.1f} ± {row['eta_std']:.1f}%")
    print("=" * 80)

    print(f"\nAll supplementary outputs saved to: {OUT_DIR}")
    print(f"Console log saved to: {log_path}")

if __name__ == "__main__":
    main()