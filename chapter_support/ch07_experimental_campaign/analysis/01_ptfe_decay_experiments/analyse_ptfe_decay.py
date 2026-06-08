from __future__ import annotations

import re
from pathlib import Path
import sys

import matplotlib.pyplot as plt
import numpy as np
import pandas as pd
from scipy.signal import find_peaks, savgol_filter



# Shared repository-relative path discovery.
_ANALYSIS_DIR_FOR_IMPORT = Path(__file__).resolve().parents[1]
if str(_ANALYSIS_DIR_FOR_IMPORT) not in sys.path:
    sys.path.insert(0, str(_ANALYSIS_DIR_FOR_IMPORT))
from path_helpers import experimental_data_dir, find_repository_root

# ============================================================
# User settings
# ============================================================
# Expected project layout:
#
# experiments/
# ├── analysis/
# │   └── 01_ptfe_decay_experiments/
# │       └── analyse_ptfe_decay.py   <-- this script
# ├── experimental_data/
# │   └── ptfe_decay_experiments/
#         ├── decay_after_ptfe_15cm_drop.csv
#         ├── decay_after_ptfe_20cm_drop.csv
#         ├── decay_after_ptfe_25cm_drop.csv
#         ├── decay_before_ptfe_15cm_drop.csv
#         ├── decay_before_ptfe_20cm_drop.csv
#         └── decay_before_ptfe_25cm_drop.csv

SCRIPT_DIR = Path(__file__).resolve().parent
ANALYSIS_DIR = SCRIPT_DIR.parent
PROJECT_DIR = find_repository_root(SCRIPT_DIR)

DATA_DIR = experimental_data_dir(SCRIPT_DIR, "ptfe_decay_experiments")
OUT_DIR = SCRIPT_DIR / "output"
OUT_DIR.mkdir(parents=True, exist_ok=True)

CSV_FILES = sorted(DATA_DIR.glob("decay_*_ptfe_*cm_drop.csv"))

# Smoothing / detection settings
SMOOTH_WINDOW_S = 0.45          # Approx smoothing window in seconds
RELEASE_SEARCH_BACK_S = 1.5     # Search this far back from steepest drop to find held peak
MIN_PROMINENCE_CM = 0.6         # Minimum oscillation prominence for peak finding
PEAK_DISTANCE_S = 0.35          # Minimum spacing between extrema
SETTLE_BAND_1_CM = 1.0
SETTLE_BAND_2_CM = 2.0
PLOT_PRE_RELEASE_S = 0.5        # Seconds to show before the release peak in plots

# Output filenames
COMPARISON_PLOT = OUT_DIR / "ptfe_decay_comparison.png"
BAR_PLOT = OUT_DIR / "ptfe_damping_ratio_summary.png"
SUMMARY_CSV = OUT_DIR / "ptfe_decay_summary.csv"
SUMMARY_TXT = OUT_DIR / "ptfe_decay_summary.txt"


# ============================================================
# Helpers
# ============================================================
def parse_filename(path: Path) -> tuple[str, int]:
    """
    Parse condition and nominal drop height from filenames like:
    decay_before_ptfe_15cm_drop.csv
    decay_after_ptfe_20cm_drop.csv
    """
    name = path.name.lower()

    cond_match = re.search(r"decay_(before|after)_ptfe", name)
    drop_match = re.search(r"_(\d+)cm_drop\.csv$", name)

    if cond_match is None or drop_match is None:
        raise ValueError(f"Could not parse filename: {path.name}")

    condition = cond_match.group(1)
    drop_cm = int(drop_match.group(1))
    return condition, drop_cm


def settling_time(t: np.ndarray, xs: np.ndarray, xeq: float, start_idx: int, band_cm: float) -> float:
    """
    Time after start_idx until the signal stays within +/- band_cm of equilibrium.
    Returns NaN if that never happens.
    """
    abs_err = np.abs(xs - xeq)

    for i in range(start_idx, len(xs)):
        if np.all(abs_err[i:] <= band_cm):
            return float(t[i] - t[start_idx])

    return float("nan")


def require_columns(df: pd.DataFrame, path: Path) -> None:
    required = {"pc_recv_unix_ms", "translation_cm"}
    missing = required.difference(df.columns)
    if missing:
        raise ValueError(
            f"{path.name} is missing required column(s): {', '.join(sorted(missing))}\n"
            f"Available columns: {', '.join(df.columns)}"
        )


def analyze_decay_file(path: Path) -> dict:
    """
    Extract decay metrics for one PTFE comparison run.
    """
    df = pd.read_csv(path)
    require_columns(df, path)

    # Time in seconds relative to first sample
    t = (df["pc_recv_unix_ms"].to_numpy(dtype=float) - float(df["pc_recv_unix_ms"].iloc[0])) / 1000.0
    x = df["translation_cm"].to_numpy(dtype=float)

    valid = np.isfinite(t) & np.isfinite(x)
    t = t[valid]
    x = x[valid]

    if len(t) < 7:
        raise ValueError(f"File too short for analysis: {path.name}")

    # Make sure samples are ordered in time
    order = np.argsort(t)
    t = t[order]
    x = x[order]

    dt_arr = np.diff(t)
    dt_arr = dt_arr[dt_arr > 0]
    if len(dt_arr) == 0:
        raise ValueError(f"Could not determine sample interval for: {path.name}")

    dt = float(np.median(dt_arr))

    # Savitzky-Golay smoothing window in samples, forced odd
    win = int(round(SMOOTH_WINDOW_S / dt))
    if win % 2 == 0:
        win += 1
    win = max(7, win)
    if win >= len(x):
        win = len(x) - 1 if (len(x) - 1) % 2 == 1 else len(x) - 2
    if win < 5:
        raise ValueError(f"Not enough samples after cleaning for smoothing: {path.name}")

    xs = savgol_filter(x, window_length=win, polyorder=3, mode="interp")

    # Final settled position from tail median
    tail_n = max(20, len(xs) // 6)
    tail_n = min(tail_n, len(xs))
    xeq = float(np.median(xs[-tail_n:]))

    # Find steepest negative drop after the signal has risen near its peak
    dxdt = np.gradient(xs, t)
    maxx = float(np.max(xs))
    thresh = xeq + 0.75 * (maxx - xeq)

    valid_high = np.where(xs > thresh)[0]
    search_start = int(valid_high[0]) if len(valid_high) else 0
    idrop = search_start + int(np.argmin(dxdt[search_start:]))

    # Backtrack to find the local held maximum before release
    back_candidates = np.where(t >= t[idrop] - RELEASE_SEARCH_BACK_S)[0]
    back_idx = int(back_candidates[0]) if len(back_candidates) else 0
    rel_idx = back_idx + int(np.argmax(xs[back_idx:idrop + 1]))

    # Extrema around equilibrium
    xa = xs - xeq
    post_release_abs = np.abs(xa[rel_idx:])
    max_post_release_abs = float(np.max(post_release_abs)) if len(post_release_abs) else 0.0
    prominence = max(MIN_PROMINENCE_CM, 0.1 * max_post_release_abs)
    peak_distance = max(3, int(round(PEAK_DISTANCE_S / dt)))

    pos_peaks, _ = find_peaks(xa[rel_idx:], prominence=prominence, distance=peak_distance)
    neg_peaks, _ = find_peaks(-xa[rel_idx:], prominence=prominence, distance=peak_distance)

    ext = np.sort(np.concatenate([pos_peaks + rel_idx, neg_peaks + rel_idx]))
    ext = np.concatenate([[rel_idx], ext])
    ext = [int(i) for i in ext if abs(xa[i]) > MIN_PROMINENCE_CM][:6]

    te = t[ext]
    se = xa[ext]
    Ae = np.abs(se)

    # Damped period from extrema spacing
    if len(te) >= 3:
        Td = float(2.0 * np.median(np.diff(te[: min(len(te), 6)])))
    elif len(te) >= 2:
        Td = float(2.0 * (te[1] - te[0]))
    else:
        Td = float("nan")

    # Exponential envelope fit ln(A) = c - sigma*t
    sigma = float("nan")
    if len(te) >= 2 and np.all(Ae > 0):
        coeffs = np.polyfit(te - te[0], np.log(Ae), 1)
        sigma = float(-coeffs[0])

    # Damping ratio and frequency
    zeta = float("nan")
    fn = float("nan")
    if np.isfinite(Td) and Td > 0:
        wd = 2.0 * np.pi / Td
        wn = np.sqrt(wd**2 + (sigma if np.isfinite(sigma) else 0.0)**2)
        if np.isfinite(sigma):
            zeta = float(sigma / wn)
        fn = float(wn / (2.0 * np.pi))

    # Simple rebound ratios
    rebound_ratio = float(abs(se[2] / se[1])) if len(se) > 2 and se[1] != 0 else float("nan")
    first_trough_ratio = float(abs(se[3] / se[1])) if len(se) > 3 and se[1] != 0 else float("nan")

    condition, drop_cm = parse_filename(path)

    return {
        "file": path.name,
        "condition": condition,
        "drop_cm": drop_cm,
        "peak_abs_cm": float(xs[rel_idx]),
        "eq_cm": xeq,
        "release_amp_about_eq_cm": float(xa[rel_idx]),
        "damped_period_s": Td,
        "freq_hz": fn,
        "zeta": zeta,
        "settle_1cm_s": settling_time(t, xs, xeq, idrop, SETTLE_BAND_1_CM),
        "settle_2cm_s": settling_time(t, xs, xeq, idrop, SETTLE_BAND_2_CM),
        "rebound_ratio": rebound_ratio,
        "first_trough_ratio": first_trough_ratio,
        "t": t,
        "x": x,
        "xs": xs,
        "xeq_trace": xeq,
        "idrop": idrop,
        "rel_idx": rel_idx,
        "path": path,
    }



# ============================================================
# Main analysis
# ============================================================
def main() -> None:
    print(f"Script directory: {SCRIPT_DIR}")
    print(f"Looking for PTFE decay CSV files in: {DATA_DIR}")
    print(f"Writing outputs to: {OUT_DIR}")

    if not DATA_DIR.exists():
        raise FileNotFoundError(
            f"PTFE data folder does not exist:\n{DATA_DIR}\n\n"
            "Expected layout:\n"
            "experiments/\n"
            "  analysis/01_ptfe_decay_experiments/analyse_ptfe_decay.py\n"
            "  experimental_data/ptfe_decay_experiments/*.csv"
        )

    if not CSV_FILES:
        raise FileNotFoundError(
            f"No PTFE decay CSV files found in:\n{DATA_DIR}\n\n"
            "Expected files like:\n"
            "  decay_before_ptfe_15cm_drop.csv\n"
            "  decay_after_ptfe_15cm_drop.csv"
        )

    print(f"Found {len(CSV_FILES)} CSV files:")
    for path in CSV_FILES:
        print(f"  - {path.name}")

    results = [analyze_decay_file(path) for path in CSV_FILES]

    summary = pd.DataFrame(
        [
            {
                k: v
                for k, v in r.items()
                if k not in {"t", "x", "xs", "xeq_trace", "idrop", "rel_idx", "path"}
            }
            for r in results
        ]
    ).sort_values(["drop_cm", "condition"])

    summary.to_csv(SUMMARY_CSV, index=False)
    print(f"\nSaved summary CSV: {SUMMARY_CSV}")

    # --------------------------------------------------------
    # Plot 1: stacked decay comparison
    # --------------------------------------------------------
    unique_drops = sorted(summary["drop_cm"].unique())

    fig, axes = plt.subplots(len(unique_drops), 1, figsize=(9, 10), sharex=False)
    if len(unique_drops) == 1:
        axes = [axes]

    for ax, drop_cm in zip(axes, unique_drops):
        for condition in ["before", "after"]:
            matches = [rr for rr in results if rr["drop_cm"] == drop_cm and rr["condition"] == condition]
            if not matches:
                continue

            r = matches[0]

            # Trim plot to start just before the release peak.
            dt = np.median(np.diff(r["t"]))
            pad_idx = int(PLOT_PRE_RELEASE_S / dt)
            start_idx = max(0, r["rel_idx"] - pad_idx)

            # Plot raw translation against time relative to steepest release/drop.
            t_rel = r["t"][start_idx:] - r["t"][r["idrop"]]
            x_plot = r["x"][start_idx:]

            ax.plot(t_rel, x_plot, label=f"{condition} PTFE", linewidth=2)
            ax.axhline(r["eq_cm"], linestyle="--", linewidth=0.8)

        ax.set_title(f"{drop_cm} cm nominal drop")
        ax.set_ylabel("Translation (cm)")
        ax.grid(True, alpha=0.3)
        ax.legend()

    axes[-1].set_xlabel("Time relative to release (s)")
    fig.tight_layout()
    fig.savefig(COMPARISON_PLOT, dpi=180, bbox_inches="tight")
    plt.close(fig)
    print(f"Saved comparison plot: {COMPARISON_PLOT}")

    # --------------------------------------------------------
    # Plot 2: damping-ratio bar chart
    # --------------------------------------------------------
    pivot = summary.pivot(index="drop_cm", columns="condition", values="zeta").sort_index()

    fig2, ax2 = plt.subplots(figsize=(7, 4.5))
    plot_cols = [col for col in ["before", "after"] if col in pivot.columns]
    pivot[plot_cols].plot(kind="bar", ax=ax2)
    ax2.set_xlabel("Nominal manual release height (cm)")
    ax2.set_ylabel("Estimated damping ratio")
    ax2.set_title("Estimated damping ratio before and after PTFE spray")
    ax2.legend(title="")
    ax2.grid(True, axis="y", alpha=0.3)
    fig2.tight_layout()
    fig2.savefig(BAR_PLOT, dpi=200, bbox_inches="tight")
    plt.close(fig2)
    print(f"Saved damping-ratio plot: {BAR_PLOT}")

    # --------------------------------------------------------
    # Print and export quick summary
    # --------------------------------------------------------
    summary_str = summary.round(4).to_string(index=False)

    print("\nSummary:")
    print(summary_str)

    SUMMARY_TXT.write_text("Summary:\n" + summary_str + "\n", encoding="utf-8")
    print(f"\nSaved printed output to text file: {SUMMARY_TXT}")



if __name__ == "__main__":
    main()
