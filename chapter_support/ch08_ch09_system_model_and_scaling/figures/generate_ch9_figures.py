#!/usr/bin/env python3
r"""
generate_ch9_figures.py

Combined Chapter 9 figure generator.

Place this file in:
    ch08_ch09_system_model_and_scaling/figures

Run from that folder with:
    python generate_ch9_figures.py

It writes all figures as PNG files into:
    ./output

Optional:
    python generate_ch9_figures.py --root ../results --out output
"""

from __future__ import annotations

import argparse
import traceback
from pathlib import Path

import pandas as pd
import numpy as np
import matplotlib as mpl
import matplotlib.pyplot as plt
from matplotlib.colors import LogNorm


# -----------------------------------------------------------------------------
# Shared plot style from the original scripts_for_ch9_figures/plot_style.py
# -----------------------------------------------------------------------------
mpl.rcParams.update({
    'figure.dpi': 130,
    'savefig.dpi': 200,
    'savefig.bbox': 'tight',
    'font.family': 'serif',
    'font.size': 9.5,
    'axes.titlesize': 10,
    'axes.labelsize': 9.5,
    'legend.fontsize': 8.5,
    'xtick.labelsize': 8.5,
    'ytick.labelsize': 8.5,
    'axes.grid': True,
    'grid.alpha': 0.3,
    'grid.linewidth': 0.5,
    'axes.spines.top': False,
    'axes.spines.right': False,
    'lines.linewidth': 1.4,
    'patch.linewidth': 0.6,
})


class ps:
    """Namespace matching the original plot_style.py constants."""
    C_TARGET   = '#c81d2c'   # 10 W target line
    C_ENV      = '#2b5b8a'   # 1.8 m envelope line
    C_OK       = '#2c7a3d'   # feasible / pass
    C_WARN     = '#b8860b'   # marginal
    C_BAD      = '#a03a3a'   # infeasible / bottomed
    C_NEUTRAL  = '#555555'
    C_SCATTER  = '#1f77b4'
    C_SS_OP    = '#3a78b8'   # operational sea state
    C_SS_ST    = '#a03a3a'   # stress sea state

    STAGE_COLORS = {
        'S1':  '#7f7f7f',
        'S2':  '#1f77b4',
        'S3':  '#9467bd',
        'O1':  '#ff7f0e',
        'O2':  '#2ca02c',
        'B1':  '#d62728',
        'B2':  '#e377c2',
        'L1':  '#17becf',
    }


ROOT: str = str(Path(__file__).resolve().parents[1] / 'results')
FIG_DIR: Path = Path(__file__).resolve().parent / 'output'


def savefig(filename: str, *args, **kwargs) -> None:
    """Save the current Matplotlib figure into the configured output folder."""
    FIG_DIR.mkdir(parents=True, exist_ok=True)
    plt.savefig(FIG_DIR / filename, *args, **kwargs)


def _require(path) -> Path:
    """Return a path or raise a clearer error message if a required input is missing."""
    p = Path(path)
    if not p.exists():
        raise FileNotFoundError(f"Required input file not found: {p}")
    return p



# -----------------------------------------------------------------------------
# Dynamic-load helpers
# -----------------------------------------------------------------------------
def get_dynamic_v2_run() -> Path:
    """Return the newest dynamic-load run folder under ROOT."""
    base_root = Path(ROOT) / '08_L1_dynamic_load_top_candidates'
    if not base_root.exists():
        raise FileNotFoundError(
            f"Expected dynamic-load output folder not found: {base_root}\n"
            "This script uses the corrected dynamic-load result format, not the old files."
        )

    run_dirs = sorted(
        [p for p in base_root.glob('run_*') if p.is_dir() and (p / 'final_summary.csv').exists()],
        key=lambda p: p.name,
    )
    if not run_dirs:
        raise FileNotFoundError(
            f"No run_* folder containing final_summary.csv found under: {base_root}"
        )
    return run_dirs[-1]


def get_strict_1p8_run(required: bool = False) -> Path | None:
    """Return the newest targeted strict-1.8 m confirmation run folder, if present."""
    base_root = Path(ROOT) / '09_L1b_strict_1p8_confirmation'
    if not base_root.exists():
        if required:
            raise FileNotFoundError(
                f"Expected strict-1.8 m confirmation output folder not found: {base_root}"
            )
        print(f"       Note: strict-1.8 m confirmation folder not found: {base_root}")
        return None

    run_dirs = sorted(
        [p for p in base_root.glob('run_*') if p.is_dir() and (p / 'final_summary.csv').exists()],
        key=lambda p: p.name,
    )
    if not run_dirs:
        if required:
            raise FileNotFoundError(
                f"No run_* folder containing final_summary.csv found under: {base_root}"
            )
        print(f"       Note: no strict-1.8 m final_summary.csv found under: {base_root}")
        return None
    return run_dirs[-1]


def read_strict_1p8_summary(required: bool = False) -> tuple[pd.DataFrame | None, Path | None]:
    """Read the targeted strict-1.8 m confirmation final summary, if available."""
    run_dir = get_strict_1p8_run(required=required)
    if run_dir is None:
        return None, None
    df = pd.read_csv(run_dir / 'final_summary.csv').copy()
    df['policy_class'] = df['policyName'].apply(dynamic_policy_label)
    df['source_run'] = 'L1 strict 1.8 m confirmation'
    return df, run_dir


def select_best_strict_1p8_row(required: bool = False) -> tuple[pd.Series | None, Path | None]:
    """Return the best confirmed all-state-controlled strict-1.8 m row, if available."""
    df, run_dir = read_strict_1p8_summary(required=required)
    if df is None or df.empty:
        return None, run_dir

    strict = df[df['max_required_package_m'] <= 1.8 + 1e-9].copy()
    controlled = strict[strict['all_states_controlled'] == 1]
    if controlled.empty:
        if required:
            raise ValueError('Strict-1.8 m confirmation contains no all-state-controlled row inside 1.8 m.')
        return None, run_dir

    best = controlled.sort_values(['weighted_power_W', 'controlled_weighted_power_W'],
                                  ascending=[False, False]).iloc[0]
    return best, run_dir


def dynamic_policy_label(policy_name: str) -> str:
    """Human-readable labels for the dynamic-load policy names."""
    mapping = {
        'best_global_fixed': 'best fixed',
        'scheduled_fixed': 'scheduled fixed',
        'combined_hint': 'combined dynamic',
        'velocity_smooth_hint': 'velocity smooth',
        'soft_bangbang_hint': 'soft bang-bang',
        'baseline_hint_fixed': 'baseline hint fixed',
    }
    return mapping.get(str(policy_name), str(policy_name).replace('_', ' '))


def select_best_dynamic_rows(final_summary: pd.DataFrame) -> tuple[pd.Series, pd.Series]:
    """Return the best all-state-controlled row and the best baseline-EM controlled row."""
    controlled = final_summary[final_summary['all_states_controlled'] == 1].copy()
    if controlled.empty:
        raise ValueError('No all-state-controlled rows found in final_summary.csv.')

    best_overall = controlled.sort_values('weighted_power_W', ascending=False).iloc[0]

    baseline = controlled[np.isclose(controlled['emSensitivityMul'].astype(float), 1.0)]
    if baseline.empty:
        raise ValueError('No baseline EM x1.0 all-state-controlled rows found in final_summary.csv.')
    best_baseline = baseline.sort_values('weighted_power_W', ascending=False).iloc[0]

    return best_overall, best_baseline


def make_fig01_sea_states():
    """
    Figure 9.1: Surtseyjardufl wave climate and representative sea states.
    Shows the QC-filtered Hs-Tz distribution as a 2D histogram and overlays the
    ten operational/stress sea states used in the ocean-state screening (sweeps O1, O2, B2, L1).
    """

    # ROOT is set by main().

    qc = pd.read_csv(f'{ROOT}/06_B1_rao_bumper_diagnostic/sea_state_raw_qc_filtered.csv')
    ss = pd.read_csv(f'{ROOT}/07_B2_integrated_bumper_ocean/run_20260513_155852/sea_state_representatives.csv')

    fig, ax = plt.subplots(figsize=(6.5, 4.0))

    # 2D log-density histogram of QC-filtered data
    hist, xedges, yedges, img = ax.hist2d(
        qc['Tz_s'], qc['Hs_m'],
        bins=[np.arange(2, 16.1, 0.25), np.arange(0, 10.05, 0.2)],
        norm=LogNorm(vmin=1), cmap='Blues',
    )
    cb = plt.colorbar(img, ax=ax, shrink=0.8, pad=0.02)
    cb.set_label('observation count (3 h samples)')

    # Overlay representative states, sized by rep_weight, coloured by class
    for cls, c, lab in [('operational', ps.C_SS_OP, 'Operational (Hs ≤ 4 m)'),
                        ('stress',      ps.C_SS_ST, 'Stress (Hs > 4 m)')]:
        sub = ss[ss['class'] == cls]
        sizes = sub['rep_weight'].values * 1800
        ax.scatter(sub['Tz_s'], sub['Hs_m'], s=sizes, c=c,
                   edgecolors='white', linewidths=1.0, alpha=0.92,
                   zorder=5, label=lab)
        for _, r in sub.iterrows():
            ax.annotate(r['sea_state_id'], (r['Tz_s'], r['Hs_m']),
                        xytext=(5, 5), textcoords='offset points',
                        fontsize=7.5, color='black', zorder=6)

    # Tp-style guide lines for reference (peak period contours of Tp = sqrt(2)*Tz ~)
    ax.axhline(4.0, color='k', ls=':', lw=0.7, alpha=0.5)
    ax.text(15.0, 4.05, 'Hs = 4 m', fontsize=7, color='k', ha='right', va='bottom', alpha=0.7)

    ax.set_xlabel('zero-up-crossing period $T_z$ (s)')
    ax.set_ylabel('significant wave height $H_s$ (m)')
    ax.set_title(f'Surtseyjardufl wave climate (N = {len(qc):,} QC-filtered samples)\n'
                 'with ten representative states used in the ocean-state screening')
    ax.set_xlim(2, 16)
    ax.set_ylim(0, 10)
    leg = ax.legend(loc='upper left', framealpha=0.95)
    for h in getattr(leg, 'legend_handles', getattr(leg, 'legendHandles', [])):
        h.set_sizes([60])

    plt.tight_layout()
    savefig('fig09_01_sea_states.png')
    print('Wrote fig09_01_sea_states (png only)')


def make_fig02_sinusoidal():
    """
    Figure 9.2: Sinusoidal screening (S1 and S2).
    (a) S1 baseline-loss screen P_avail in the (nCoils, fn) plane at m linked to nCoils.
    (b) S2 stage-1 fixed-loss screen showing the strongest power lifted by larger mass.
    """

    # ROOT is set by main().

    s1 = pd.read_csv(f'{ROOT}/01_S1_linked_mass_sinusoid/scaled_sweep_results.csv')
    s2 = pd.read_csv(f'{ROOT}/02_S2_independent_mass_sinusoid/stage1_fixed_loss_results.csv')

    fig, axes = plt.subplots(1, 2, figsize=(7.2, 3.6))

    # --- (a) S1: nominal sweep ---
    ax = axes[0]
    pivot = s1.pivot_table(values='Pavail_mean_W', index='fn_target_Hz',
                           columns='nCoils', aggfunc='max')
    im = ax.imshow(pivot.values, origin='lower', aspect='auto', cmap='viridis',
                   extent=[pivot.columns.min()-1.5, pivot.columns.max()+1.5,
                           pivot.index.min()-0.025, pivot.index.max()+0.025])
    ax.set_xlabel('coil count $N$')
    ax.set_ylabel('target natural frequency $f_n$ (Hz)')
    ax.set_title('(a) S1 baseline screen\n$A = 0.25$ m, $T = 4$ s, $m$ tied to $N$')
    cb = plt.colorbar(im, ax=ax, shrink=0.85, pad=0.02)
    cb.set_label('$P_L$ (W)')

    # Mark S1 best feasible
    best1 = s1.loc[s1[(s1['feasible']==1) & (s1['Lrod_required_m']<=1.8)]['Pavail_mean_W'].idxmax()]
    ax.plot(best1['nCoils'], best1['fn_target_Hz'], marker='*',
            color='white', markersize=12, markeredgecolor='black',
            markeredgewidth=0.8, zorder=10)
    ax.annotate(f"S1 best feasible\n{best1['Pavail_mean_W']:.2f} W",
                (best1['nCoils'], best1['fn_target_Hz']),
                xytext=(-65, -25), textcoords='offset points',
                fontsize=7.5, color='white', ha='left',
                bbox=dict(boxstyle='round,pad=0.25', facecolor='black', alpha=0.7))

    # --- (b) S2 stage-1 fixed-loss: power vs nCoils, lines per mass at fn=0.25 ---
    ax = axes[1]
    s2_ok = s2[s2['status']=='ok'].copy()
    # Group by m, plot best P_avail vs nCoils at fn=0.25
    masses = sorted(s2_ok['m_kg'].unique())
    cmap = plt.get_cmap('plasma')
    for i, m in enumerate(masses):
        sub = s2_ok[(s2_ok['m_kg']==m) & (s2_ok['fn_target_Hz']==0.25)]
        sub = sub.groupby('nCoils')['Pavail_mean_W'].max().reset_index()
        ax.plot(sub['nCoils'], sub['Pavail_mean_W'],
                marker='o', markersize=4, lw=1.3,
                color=cmap(0.15 + 0.7*i/(len(masses)-1)),
                label=f'm = {m:.0f} kg')

    # Mark stage-1 overall best (Pavail ~ 6.80W at N=24, m=40, fn=0.25)
    best2 = s2_ok.loc[s2_ok['Pavail_mean_W'].idxmax()]
    ax.plot(best2['nCoils'], best2['Pavail_mean_W'], marker='*',
            color='black', markersize=11, zorder=10)
    ax.annotate(f"S2 stage-1 best\n{best2['Pavail_mean_W']:.2f} W\n(EM ×1.0)",
                (best2['nCoils'], best2['Pavail_mean_W']),
                xytext=(-90, 5), textcoords='offset points', fontsize=7.5,
                arrowprops=dict(arrowstyle='-', color='black', lw=0.5))

    ax.axhline(10, color=ps.C_TARGET, ls='--', lw=1.0, label='10 W target')
    ax.set_xlabel('coil count $N$')
    ax.set_ylabel('mean external-load power $P_L$ (W)')
    ax.set_title('(b) S2 stage-1 fixed-loss screen at $f_n = 0.25$ Hz\nmoving mass is an independent axis')
    ax.legend(ncol=2, fontsize=7.5, loc='upper left')
    ax.set_ylim(0, 12)

    plt.tight_layout()
    savefig('fig09_02_sinusoidal_screen.png')
    print('Wrote fig09_02_sinusoidal_screen (png only)')


def make_fig03_sinusoidal_long():
    """
    Figure 9.3: Sinusoidal long-rerun results (S2 stage-3b and S3) -
    showing how technology multipliers (em, Coulomb) and base-period choice
    shift power and required rod length around the 1.8 m / 10 W target.
    """

    # ROOT is set by main().

    s2 = pd.read_csv(f'{ROOT}/02_S2_independent_mass_sinusoid/final_candidates_long_reruns.csv')
    s3 = pd.read_csv(f'{ROOT}/03_S3_long_period_sinusoid/final_candidates_long_reruns.csv')

    # Standardise column names so we can merge
    s2 = s2.rename(columns={'qPeakToPeak_m': 'q_pp_m'})
    s2['A_base_m'] = 0.25
    s2['T_base_s'] = 4
    s2['m_kg'] = s2['m_kg']
    s3['m_kg'] = s3['mass_kg']

    cols = ['nCoils','m_kg','fn_target_Hz','emMul','FcMul','A_base_m','T_base_s',
            'Pavail_mean_W','Lrod_required_m','q_pp_m','R_load_Ohm','feasible']
    both = pd.concat([s2[cols].assign(sweep='S2 (T=4 s)'),
                      s3[cols].assign(sweep='S3 (T=6 s)' if False else 'S3')],
                     ignore_index=True)
    both.loc[both['T_base_s']==6,  'sweep'] = 'S3 (T=6 s)'
    both.loc[both['T_base_s']==8,  'sweep'] = 'S3 (T=8 s)'
    both = both.dropna(subset=['Pavail_mean_W']).sort_values('Pavail_mean_W', ascending=False).reset_index(drop=True)

    fig, ax = plt.subplots(figsize=(8.0, 5.0))

    # Power vs Lrod, colour by sweep, marker by emMul
    sweep_color = {'S2 (T=4 s)': '#1f77b4', 'S3 (T=6 s)': '#9467bd', 'S3 (T=8 s)': '#d62728'}
    em_markers  = {1.0: 'o', 1.5: 's', 1.75: '^', 2.0: 'D'}

    for sweep, sub in both.groupby('sweep'):
        for em, sub2 in sub.groupby('emMul'):
            marker = em_markers.get(em, 'x')
            ax.scatter(sub2['Lrod_required_m'], sub2['Pavail_mean_W'],
                       c=sweep_color[sweep], marker=marker, s=72,
                       edgecolors='white', linewidths=0.7, alpha=0.92,
                       label=f'{sweep}, EM ×{em}' if (sub2['emMul'].iloc[0]==em) else None)

    # Constraint lines
    ax.axhline(10, color=ps.C_TARGET, ls='--', lw=1.0, alpha=0.9)
    ax.text(2.1, 10.15, '10 W target', color=ps.C_TARGET, fontsize=8, va='bottom')
    ax.axvline(1.8, color=ps.C_ENV, ls=':', lw=1.0, alpha=0.9)
    ax.text(1.81, 0.35, '1.8 m envelope', color=ps.C_ENV, fontsize=8,
            rotation=90, va='bottom', ha='left')

    # Annotate the headline 10.24 W point
    top = both.loc[both['Pavail_mean_W'].idxmax()]
    ax.annotate(
        f"S2 long rerun best\n10.24 W, $L_\\mathrm{{rod}}$ = 1.76 m\n$N$=6, $m$=40 kg, $f_n$=0.25 Hz, EM ×1.5",
        (top['Lrod_required_m'], top['Pavail_mean_W']),
        xytext=(60, -10), textcoords='offset points', fontsize=8,
        arrowprops=dict(arrowstyle='->', color='black', lw=0.7),
        bbox=dict(boxstyle='round,pad=0.3', facecolor='white', edgecolor='0.5'),
    )

    # Deduplicate legend
    handles, labels = ax.get_legend_handles_labels()
    seen = set(); h2 = []; l2 = []
    for h, l in zip(handles, labels):
        if l not in seen and l is not None:
            seen.add(l); h2.append(h); l2.append(l)
    ax.legend(h2, l2, ncol=2, fontsize=7.5, loc='lower right', framealpha=0.95)

    ax.set_xlabel('worst-case required rod length $L_\\mathrm{rod,req}$ (m)')
    ax.set_ylabel('mean external-load power $P_L$ (W)')
    ax.set_title('Sinusoidal long-rerun candidates (S2 and S3)')
    ax.set_xlim(1.35, 2.05)
    ax.set_ylim(0, 12)

    plt.tight_layout()
    savefig('fig09_03_sinusoidal_long.png')
    print('Wrote fig09_03_sinusoidal_long')


def make_fig04_O1_screen():
    """
    Figure 9.4: O1 (v4) ocean wave-follower screen - illustrates that high-power
    spectral candidates require very long rods, identifying stroke length as the
    binding feasibility constraint.
    """

    # ROOT is set by main().
    df = pd.read_csv(f'{ROOT}/04_O1_power_first_ocean/nonlinear_screen_ocean_weighted_summary.csv')
    df['Lrod_required_m'] = 1.8 - df['min_rod_margin_m']

    fig, ax = plt.subplots(figsize=(7.4, 4.6))

    em_vals = sorted(df['emMul'].unique())
    cmap = plt.get_cmap('viridis')
    for i, em in enumerate(em_vals):
        sub = df[df['emMul']==em]
        ax.scatter(sub['Lrod_required_m'], sub['ocean_weighted_power_W'],
                   s=sub['mass_kg']*1.5, c=[cmap(0.15 + 0.7*i/max(1,len(em_vals)-1))],
                   edgecolors='white', linewidths=0.6,
                   label=f'EM ×{em}', alpha=0.9)

    top3 = df.sort_values('ocean_weighted_power_W', ascending=False).head(3)
    for _, r in top3.iterrows():
        ax.annotate(r['candidateID'], (r['Lrod_required_m'], r['ocean_weighted_power_W']),
                    xytext=(7, 3), textcoords='offset points', fontsize=7)

    short = df.sort_values('Lrod_required_m').iloc[0]
    ax.annotate(f"shortest-package candidate\n{short['candidateID']}: $L_\\mathrm{{rod}}$ = {short['Lrod_required_m']:.2f} m, {short['ocean_weighted_power_W']:.2f} W",
                (short['Lrod_required_m'], short['ocean_weighted_power_W']),
                xytext=(50, 25), textcoords='offset points', fontsize=8,
                arrowprops=dict(arrowstyle='->', color='black', lw=0.6),
                bbox=dict(boxstyle='round,pad=0.3', facecolor='white', edgecolor='0.5'))

    ax.set_xlim(4.5, 20)
    ax.set_ylim(1.5, 17)

    ax.axhline(10, color=ps.C_TARGET, ls='--', lw=1.0)
    ax.text(18.8, 10.15, '10 W target', color=ps.C_TARGET, fontsize=8, ha='right', va='bottom')
    ax.axvline(1.8, color=ps.C_ENV, ls=':', lw=1.0)
    # 1.8m line is off-screen at lower left; add a banner
    ax.text(4.7, 16, '1.8 m envelope is at $L_\\mathrm{rod,req} = 1.8$ m\n(off chart at left) – no O1 candidate satisfies it',
            color=ps.C_ENV, fontsize=8,
            bbox=dict(boxstyle='round,pad=0.3', facecolor='white', edgecolor=ps.C_ENV))

    ax.set_xlabel('worst-case required rod length $L_\\mathrm{rod,req}$ (m)')
    ax.set_ylabel('ocean-weighted external-load power $P_L$ (W)')
    ax.set_title('O1 wave-follower screen: stroke length is the binding constraint\n'
                 'no candidate fits inside 1.8 m; the strongest need 9–18 m')
    ax.legend(loc='upper right', fontsize=8, framealpha=0.95, title='moving mass shown by marker area')

    plt.tight_layout()
    savefig('fig09_04_O1_screen.png')
    print('Wrote fig09_04_O1_screen')


def make_fig05_O2_screen():
    """
    Figure 9.5: O2 (v5) restructured ocean screen with packaging constraint.
    """

    # ROOT is set by main().
    df = pd.read_csv(f'{ROOT}/05_O2_feasibility_first_ocean/run_20260512_015303/final_summary.csv')
    df_per = pd.read_csv(f'{ROOT}/05_O2_feasibility_first_ocean/run_20260512_015303/final_per_seastate_results.csv')
    lrod = df_per.groupby('candidateID')['Lrod_required_m'].max().rename('Lrod_required_max_m')
    df = df.merge(lrod, on='candidateID', how='left')
    df = df.sort_values('ocean_weighted_power_W', ascending=False).reset_index(drop=True)
    df['feasible_strict'] = (df['Lrod_required_max_m'] <= 1.8).astype(int)

    fig, axes = plt.subplots(1, 2, figsize=(9.0, 4.8),
                              gridspec_kw={'width_ratios': [3, 2]})

    # --- (a) Per-candidate bar ---
    ax = axes[0]
    y = np.arange(len(df))
    ax.barh(y + 0.18, df['ocean_weighted_power_W'], height=0.36,
            color='#1f77b4', label='raw ocean-weighted power $P_L$')
    ax.barh(y - 0.18, df['ocean_weighted_power_with_cutout_W'], height=0.36,
            color='#ff9933', alpha=0.95, label='after strict 1.8 m cutout')
    ax.axvline(10, color=ps.C_TARGET, ls='--', lw=1.0)
    ax.text(10.2, 0, '10 W target', color=ps.C_TARGET, fontsize=8, va='top',
            rotation=90)

    # Color background by feasibility class
    for i, r in df.iterrows():
        if r['feasible_strict']==1:
            ax.axhspan(i-0.5, i+0.5, facecolor=ps.C_OK, alpha=0.10, zorder=0)
        else:
            ax.axhspan(i-0.5, i+0.5, facecolor=ps.C_BAD, alpha=0.05, zorder=0)
        # Lrod text at right
        ax.text(ax.get_xlim()[1]*0.85 if ax.get_xlim()[1] else 9.5,
                i, f"$L_\\mathrm{{rod}}$={r['Lrod_required_max_m']:.2f} m",
                fontsize=7, va='center', color='black')

    ax.set_yticks(y)
    ax.set_yticklabels(df['candidateID'], fontsize=8)
    ax.invert_yaxis()
    ax.set_xlim(0, 11.5)
    ax.set_xlabel('weighted external-load power $P_L$ (W)')
    ax.set_title('(a) O2 final candidates (wave-follower)\n'
                 'green band: strict 1.8 m feasible; red band: package > 1.8 m')
    ax.legend(loc='lower right', fontsize=8, framealpha=0.95)

    # --- (b) Power vs required package ---
    ax = axes[1]
    strict = df[df['feasible_strict']==1]
    relax  = df[df['feasible_strict']==0]
    ax.scatter(strict['Lrod_required_max_m'], strict['ocean_weighted_power_W'],
               s=80, c=ps.C_OK, edgecolors='white', linewidths=0.7,
               label='strict 1.8 m feasible', zorder=4)
    ax.scatter(relax['Lrod_required_max_m'], relax['ocean_weighted_power_W'],
               s=80, c=ps.C_WARN, edgecolors='white', linewidths=0.7,
               label='raw (relaxed envelope)', zorder=3)
    ax.scatter(relax['Lrod_required_max_m'], relax['ocean_weighted_power_with_cutout_W'],
               s=80, marker='v', c=ps.C_BAD, edgecolors='white', linewidths=0.7,
               label='after strict cutout', zorder=3)

    for cid, off in [('OC0134', (10, 6)), ('OC0081', (-90, 5))]:
        r = df[df['candidateID']==cid].iloc[0]
        ax.annotate(cid, (r['Lrod_required_max_m'], r['ocean_weighted_power_W']),
                    xytext=off, textcoords='offset points', fontsize=8.5,
                    fontweight='bold', ha='left',
                    arrowprops=dict(arrowstyle='-', color='black', lw=0.4))

    ax.axvline(1.8, color=ps.C_ENV, ls=':', lw=1.0)
    ax.text(1.795, 5.5, '1.8 m envelope', color=ps.C_ENV, fontsize=8,
            rotation=90, va='center', ha='right')
    ax.axhline(10, color=ps.C_TARGET, ls='--', lw=1.0)
    ax.text(2.1, 10.15, '10 W target', color=ps.C_TARGET, fontsize=8,
            ha='right', va='bottom')

    ax.set_xlabel('required rod length $L_\\mathrm{rod,req}$ (m)')
    ax.set_ylabel('weighted power $P_L$ (W)')
    ax.set_title('(b) Trade between package and power')
    ax.legend(loc='upper left', fontsize=7.5, framealpha=0.95)
    ax.set_xlim(1.55, 2.8)
    ax.set_ylim(1.5, 11)

    plt.tight_layout()
    savefig('fig09_05_O2_screen.png')
    print('Wrote fig09_05_O2_screen')


def make_fig06_B1_sensitivity():
    """
    Figure 9.6: B1 (v6) stroke-management sensitivity diagnostic.
    Shows ocean-weighted power vs required rod length for the four cubic-hardening
    variants and the four soft-stop-bumper variants. Both panels use the same
    cylinder_2nd_order RAO and a different sea-state partition than O1/O2/B2/L1,
    so the absolute power level is a diagnostic, not a feasibility result.
    """

    # ROOT is set by main().
    df_k3 = pd.read_csv(f'{ROOT}/06_B1_rao_bumper_diagnostic/k3_sensitivity_summary.csv')
    df_bp = pd.read_csv(f'{ROOT}/06_B1_rao_bumper_diagnostic/bumper_sensitivity_summary.csv')

    fig, axes = plt.subplots(1, 2, figsize=(8.6, 4.6))

    # --- (a) Cubic hardening ---
    ax = axes[0]
    variants_k3 = [('k3_off', 'no hardening', '#7f7f7f'),
                   ('k3_soft', 'soft', '#1f77b4'),
                   ('k3_medium', 'medium', '#9467bd'),
                   ('k3_hard', 'hard', '#d62728')]

    for v, label, c in variants_k3:
        sub = df_k3[df_k3['variant_label']==v]
        ax.scatter(sub['Lrod_required_max_m'], sub['ocean_weighted_power_W'],
                   s=70, c=c, edgecolors='white', linewidths=0.6,
                   label=label, alpha=0.92, zorder=3)
        # Plot envelope: connect min-Lrod and max-power points
        if len(sub) > 1:
            sub_s = sub.sort_values('Lrod_required_max_m')
            ax.plot(sub_s['Lrod_required_max_m'], sub_s['ocean_weighted_power_W'],
                    color=c, alpha=0.35, lw=0.9, zorder=2)

    ax.axvline(1.8, color=ps.C_ENV, ls=':', lw=1.0)
    ax.text(1.83, 38, '1.8 m', color=ps.C_ENV, fontsize=8, rotation=90, va='top')
    ax.axhline(10, color=ps.C_TARGET, ls='--', lw=1.0)
    ax.text(11.5, 10.3, '10 W target', color=ps.C_TARGET, fontsize=8, va='bottom')

    # Annotate hard hardening trade-off
    sub_hard = df_k3[df_k3['variant_label']=='k3_hard']
    hp = sub_hard.loc[sub_hard['ocean_weighted_power_W'].idxmax()]
    hl = sub_hard.loc[sub_hard['Lrod_required_max_m'].idxmin()]
    ax.annotate(f"max P: {hp['ocean_weighted_power_W']:.1f} W @ {hp['Lrod_required_max_m']:.2f} m",
                (hp['Lrod_required_max_m'], hp['ocean_weighted_power_W']),
                xytext=(15, 5), textcoords='offset points', fontsize=7.5,
                arrowprops=dict(arrowstyle='-', color='#d62728', lw=0.5))
    ax.annotate(f"min $L_\\mathrm{{rod}}$: {hl['ocean_weighted_power_W']:.1f} W @ {hl['Lrod_required_max_m']:.2f} m",
                (hl['Lrod_required_max_m'], hl['ocean_weighted_power_W']),
                xytext=(15, -15), textcoords='offset points', fontsize=7.5,
                arrowprops=dict(arrowstyle='-', color='#d62728', lw=0.5))

    ax.set_xlabel('worst-case required rod length $L_\\mathrm{rod,req}$ (m)')
    ax.set_ylabel('ocean-weighted power $P_L$ (W)')
    ax.set_title('(a) Cubic-hardening sensitivity\nfree-stroke $\\to$ no hardening: 10–12 m, ~41 W')
    ax.legend(loc='upper left', fontsize=8, framealpha=0.95, title='cubic hardening')
    ax.set_xlim(2, 13)
    ax.set_ylim(0, 50)

    # --- (b) Soft-stop bumper ---
    ax = axes[1]
    variants_bp = [('bumper_off', 'no bumper', '#7f7f7f'),
                   ('bumper_soft', 'soft', '#1f77b4'),
                   ('bumper_medium', 'medium', '#9467bd'),
                   ('bumper_hard', 'hard', '#d62728')]
    for v, label, c in variants_bp:
        sub = df_bp[df_bp['variant_label']==v]
        ax.scatter(sub['Lrod_required_max_m'], sub['ocean_weighted_power_W'],
                   s=70, c=c, edgecolors='white', linewidths=0.6,
                   label=label, alpha=0.92, zorder=3)
        if len(sub) > 1:
            sub_s = sub.sort_values('Lrod_required_max_m')
            ax.plot(sub_s['Lrod_required_max_m'], sub_s['ocean_weighted_power_W'],
                    color=c, alpha=0.35, lw=0.9, zorder=2)

    ax.axvline(1.8, color=ps.C_ENV, ls=':', lw=1.0)
    ax.text(1.83, 38, '1.8 m', color=ps.C_ENV, fontsize=8, rotation=90, va='top')
    ax.axhline(10, color=ps.C_TARGET, ls='--', lw=1.0)
    ax.text(11.5, 10.3, '10 W target', color=ps.C_TARGET, fontsize=8, va='bottom')

    # Annotate hard bumper best
    sub_hard = df_bp[df_bp['variant_label']=='bumper_hard']
    hp = sub_hard.loc[sub_hard['ocean_weighted_power_W'].idxmax()]
    ax.annotate(f"hard bumper best:\n{hp['ocean_weighted_power_W']:.1f} W @ {hp['Lrod_required_max_m']:.2f} m",
                (hp['Lrod_required_max_m'], hp['ocean_weighted_power_W']),
                xytext=(20, 0), textcoords='offset points', fontsize=7.5,
                arrowprops=dict(arrowstyle='-', color='#d62728', lw=0.5),
                bbox=dict(boxstyle='round,pad=0.25', facecolor='white', edgecolor='0.7'))

    ax.set_xlabel('worst-case required rod length $L_\\mathrm{rod,req}$ (m)')
    ax.set_ylabel('ocean-weighted power $P_L$ (W)')
    ax.set_title('(b) Soft-stop bumper sensitivity\nidealised force–displacement law as a restoring term')
    ax.legend(loc='upper left', fontsize=8, framealpha=0.95, title='soft-stop bumper')
    ax.set_xlim(2, 13)
    ax.set_ylim(0, 50)

    fig.suptitle('B1 stroke-management diagnostic '
                 '(cylinder $2^\\mathrm{nd}$-order RAO forcing, different SS partition than O1/O2/B2/L1)',
                 y=1.02, fontsize=9.5)

    plt.tight_layout()
    savefig('fig09_06_B1_sensitivity.png')
    print('Wrote fig09_06_B1_sensitivity')


def make_fig07_B2_failure():
    """
    Figure 9.7: B2 (v7) integrated-bumper sweep - controlled-feasibility failure.
    """

    # ROOT is set by main().
    df = pd.read_csv(f'{ROOT}/07_B2_integrated_bumper_ocean/run_20260513_155852/final_summary.csv')
    df['max_a_g'] = df['max_a_carriage_peak_mps2'] / 9.81

    fig, axes = plt.subplots(1, 2, figsize=(9.4, 4.4),
                              gridspec_kw={'width_ratios': [1, 1]})

    pkg_classes = ['strict_1p8m','pkg_1p8_2p0','pkg_2p0_2p25','pkg_2p25_2p5','pkg_2p5_2p75']
    pkg_colors  = ['#1f77b4','#2ca02c','#ff7f0e','#9467bd','#d62728']
    pkg_labels  = {'strict_1p8m':'strict 1.8 m','pkg_1p8_2p0':'1.8–2.0 m',
                   'pkg_2p0_2p25':'2.0–2.25 m','pkg_2p25_2p5':'2.25–2.5 m',
                   'pkg_2p5_2p75':'2.5–2.75 m'}

    # --- (a) Power vs peak acceleration ---
    ax = axes[0]
    ax.axvspan(0, 6, facecolor=ps.C_OK, alpha=0.08, zorder=0)
    ax.axvline(6, color=ps.C_BAD, ls='--', lw=1.0)

    for pkg, c in zip(pkg_classes, pkg_colors):
        sub = df[df['package_class']==pkg]
        bo = sub[sub['bottomed_out_any']==1]
        no = sub[sub['bottomed_out_any']==0]
        if len(no):
            ax.scatter(no['max_a_g'], no['ocean_weighted_power_W'],
                       s=110, c=c, edgecolors='black', linewidths=0.6,
                       marker='o', label=pkg_labels[pkg], zorder=3)
        if len(bo):
            ax.scatter(bo['max_a_g'], bo['ocean_weighted_power_W'],
                       s=110, c=c, edgecolors='black', linewidths=0.6,
                       marker='X',
                       label=None if len(no) else pkg_labels[pkg],
                       zorder=3)

    ax.text(6.3, 4.5, '6 g feasibility limit', color=ps.C_BAD, fontsize=8.5,
            rotation=90, va='center')
    ax.text(2, 4.7, 'controlled-\nfeasible region', color=ps.C_OK,
            fontsize=8.5, ha='center', alpha=0.85,
            bbox=dict(boxstyle='round,pad=0.3', facecolor='white', edgecolor=ps.C_OK))

    ax.set_xlabel('peak carriage acceleration (g)')
    ax.set_ylabel('ocean-weighted power $P_L$ (W)')
    ax.set_title('(a) B2 power vs peak acceleration\n'
                 '$\\circ$ no bottom-out, X bottomed out in $\\geq$ 1 state')
    ax.set_xlim(0, 32)
    ax.set_ylim(1.5, 5.5)
    ax.legend(loc='lower right', fontsize=7.5, framealpha=0.95,
              title='package class', ncol=1)

    # --- (b) Best power by package class ---
    ax = axes[1]
    gb = df.groupby('package_class').agg(
        best_P=('ocean_weighted_power_W','max'),
        Lrod_max=('Lrod_required_max_m','max'),
        n_bottomed=('bottomed_out_any','sum'),
        n_total=('bottomed_out_any','count'),
    ).reset_index().set_index('package_class').reindex(pkg_classes).reset_index()

    x = np.arange(len(gb))
    ax.bar(x, gb['best_P'], color=pkg_colors, alpha=0.85,
           edgecolor='black', linewidth=0.6)

    for i, (_, r) in enumerate(gb.iterrows()):
        ax.text(i, r['best_P']+0.15,
                f"{r['best_P']:.2f} W",
                ha='center', va='bottom', fontsize=8.5, fontweight='bold')
        ax.text(i, r['best_P']-0.2,
                f"{r['Lrod_max']:.2f} m\n{r['n_bottomed']:.0f}/{r['n_total']:.0f} BO",
                ha='center', va='top', fontsize=7.5, color='black')

    ax.axhline(10, color=ps.C_TARGET, ls='--', lw=1.0)
    ax.text(0, 10.2, '10 W target', color=ps.C_TARGET, fontsize=8)
    ax.set_xticks(x)
    ax.set_xticklabels([pkg_labels[p] for p in gb['package_class']], rotation=15)
    ax.set_xlabel('package class')
    ax.set_ylabel('best ocean-weighted power $P_L$ (W)')
    ax.set_title('(b) Best B2 candidate per package class\n'
                 'no class meets controlled feasibility')
    ax.set_ylim(0, 11.5)

    plt.tight_layout()
    savefig('fig09_07_B2_failure.png')
    print('Wrote fig09_07_B2_failure')


def make_fig08_L1_recovery():
    """
    Figure 9.8: Load-tuning recovery relative to the B2 final screen.
    Includes the corrected main L1 v2 run and, when present, the targeted
    strict-1.8 m five-seed confirmation run. L1 bars use controlled-weighted
    power so invalid stress-state failures are not overstated.
    """

    b2 = pd.read_csv(f'{ROOT}/07_B2_integrated_bumper_ocean/run_20260513_155852/final_summary.csv')
    b2['max_a_g'] = b2['max_a_carriage_peak_mps2'] / 9.81

    dyn_base = get_dynamic_v2_run()
    l1_main = pd.read_csv(dyn_base / 'final_summary.csv').copy()
    l1_main['source_run'] = 'L1 main v2 final'

    strict_df, _strict_run = read_strict_1p8_summary(required=False)
    if strict_df is not None:
        l1_all = pd.concat([l1_main, strict_df], ignore_index=True, sort=False)
    else:
        l1_all = l1_main

    # B2: best raw row available for each retested candidate in the v7 final screen.
    b2_best = (b2.groupby('candidateID')
                 .agg(P_b2=('ocean_weighted_power_W', 'max'),
                      Lrod_b2=('Lrod_required_max_m', 'max'),
                      accel_b2=('max_a_g', 'max'),
                      bottomed_b2=('bottomed_out_any', 'max'),
                      controlled_b2=('controlled_feasible', 'max'))
                 .reset_index())

    # L1: best row by controlled-weighted power for each candidate across the
    # main v2 run and the targeted strict confirmation.
    l1_ranked = l1_all.sort_values(['candidateID', 'controlled_weighted_power_W', 'weighted_power_W'],
                                   ascending=[True, False, False])
    l1_best = (l1_ranked.groupby('candidateID', as_index=False).head(1)
                 .rename(columns={
                     'weighted_power_W': 'P_l1_raw',
                     'controlled_weighted_power_W': 'P_l1_controlled',
                     'all_states_controlled': 'controlled_l1_any',
                     'max_required_package_m': 'Lrod_l1',
                     'max_accel_g': 'accel_l1',
                 }))

    merged = b2_best.merge(l1_best, on='candidateID', how='inner')
    merged = merged.sort_values('P_l1_controlled', ascending=False).reset_index(drop=True)

    fig, axes = plt.subplots(1, 2, figsize=(10.2, 4.8))

    # --- (a) Paired bar of B2 vs L1 best controlled result for each candidate ---
    ax = axes[0]
    x = np.arange(len(merged))
    ax.bar(x - 0.18, merged['P_b2'], width=0.36, color='#d62728',
           label='B2 final screen', edgecolor='black', linewidth=0.5)
    ax.bar(x + 0.18, merged['P_l1_controlled'], width=0.36, color='#1f77b4',
           label='L1 load-tuned / confirmed result', edgecolor='black', linewidth=0.5)

    for i, r in merged.iterrows():
        marker = '+' if r['controlled_l1_any'] == 1 else 'X'
        color = ps.C_OK if r['controlled_l1_any'] == 1 else ps.C_BAD
        ax.text(i + 0.18, r['P_l1_controlled'] + 0.25, marker,
                ha='center', va='bottom', fontsize=12, color=color, fontweight='bold')
        if str(r.get('source_run', '')).startswith('L1 strict'):
            ax.text(i + 0.18, 0.25, '1.8 m\nconfirm', ha='center', va='bottom',
                    fontsize=6.8, color=ps.C_ENV)

    ax.axhline(10, color=ps.C_TARGET, ls='--', lw=1.0)
    ax.text(len(merged)-0.5, 10.2, '10 W target', color=ps.C_TARGET, fontsize=8,
            ha='right', va='bottom')
    ax.set_xticks(x)
    ax.set_xticklabels(merged['candidateID'], rotation=45, fontsize=8)
    ax.set_ylabel('ocean-weighted power $P_L$ (W)')
    ax.set_title('(a) Load-tuned retest relative to B2\n'
                 '+ all-state controlled, X fails at least one state')
    ax.legend(loc='upper right', fontsize=8.2, framealpha=0.95)
    ax.set_ylim(0, max(12, merged[['P_b2', 'P_l1_controlled']].max().max()*1.14))

    # --- (b) Controlled-power gain factor vs B2 baseline ---
    ax = axes[1]
    merged['gain'] = merged['P_l1_controlled'] / merged['P_b2']
    colors = [ps.C_OK if c == 1 else ps.C_BAD for c in merged['controlled_l1_any']]
    ax.bar(x, merged['gain'], color=colors, edgecolor='black', linewidth=0.5, alpha=0.9)
    for i, r in merged.iterrows():
        ax.text(i, r['gain'] + 0.04, f"×{r['gain']:.2f}",
                ha='center', va='bottom', fontsize=8)
    ax.axhline(1.0, color='black', ls=':', lw=0.8)
    ax.text(0.05, 1.05, 'B2 baseline', fontsize=8, color='black')
    ax.set_xticks(x)
    ax.set_xticklabels(merged['candidateID'], rotation=45, fontsize=8)
    ax.set_ylabel(r'$P_L^\mathrm{L1}$ / $P_L^\mathrm{B2}$')
    ax.set_title('(b) Load-retuning multiplier\nusing final controlled-weighted power')
    ax.set_ylim(0, max(3.9, merged['gain'].max()*1.18))

    plt.tight_layout()
    savefig('fig09_08_L1_recovery.png')
    print('Wrote fig09_08_L1_recovery')

    print('\nL1 load-tuned vs B2 recovery summary:')
    cols = ['candidateID', 'P_b2', 'P_l1_raw', 'P_l1_controlled', 'controlled_l1_any',
            'policyName', 'emSensitivityMul', 'Lrod_l1', 'accel_l1', 'gain', 'source_run']
    print(merged[cols].to_string(index=False))

def make_fig09_L1_operating_point():
    """
    Figure 9.9: L1 operating-point landscape.
    Shows the corrected main v2 final rows and overlays the targeted strict-1.8 m
    five-seed confirmation rows when that output folder is present.

    The three text callouts are placed from small candidate sets using a simple
    density score. This keeps the labels in low-density regions without requiring
    an extra dependency such as adjustText.
    """

    dyn_base = get_dynamic_v2_run()
    df = pd.read_csv(dyn_base / 'final_summary.csv').copy()
    df['policy_class'] = df['policyName'].apply(dynamic_policy_label)
    df['source_run'] = 'L1 main v2 final'
    best_overall, best_baseline = select_best_dynamic_rows(df)

    strict_df, _strict_run = read_strict_1p8_summary(required=False)
    best_strict, _ = select_best_strict_1p8_row(required=False)

    policy_markers = {
        'best fixed':           ('o', 1),
        'scheduled fixed':      ('s', 2),
        'combined dynamic':     ('^', 3),
        'velocity smooth':      ('D', 4),
        'soft bang-bang':       ('v', 5),
        'baseline hint fixed':  ('P', 6),
    }
    em_size = {1.0: 60, 1.2: 110, 1.4: 180}

    # Reserve a separate legend column inside the figure. This avoids both
    # data overlap and right-edge clipping when the figure is exported.
    fig = plt.figure(figsize=(11.8, 5.4))
    gs = fig.add_gridspec(1, 2, width_ratios=[5.4, 1.45], wspace=0.03)
    ax = fig.add_subplot(gs[0, 0])
    leg_ax = fig.add_subplot(gs[0, 1])
    leg_ax.axis('off')

    # Combined point cloud used for density-aware label placement.
    label_cloud = [df[['max_required_package_m', 'weighted_power_W']].copy()]
    if strict_df is not None and not strict_df.empty:
        label_cloud.append(strict_df[['max_required_package_m', 'weighted_power_W']].copy())
    label_cloud = pd.concat(label_cloud, ignore_index=True).dropna()
    label_xy = label_cloud.to_numpy(dtype=float)
    used_label_boxes: list[tuple[float, float, float, float]] = []

    def _label_score(center_xy, target_xy, box_wh):
        """Score a candidate label centre by local point density and overlap."""
        x, y = center_xy
        w, h = box_wh
        score = 0.0

        if len(label_xy):
            dx = (label_xy[:, 0] - x) / max(w, 1e-9)
            dy = (label_xy[:, 1] - y) / max(h, 1e-9)
            d2 = dx*dx + dy*dy
            inside = (np.abs(label_xy[:, 0] - x) < 0.55*w) & (np.abs(label_xy[:, 1] - y) < 0.60*h)
            score += 80.0 * inside.sum()
            score += float(np.sum(np.exp(-1.8*d2)))

        # Avoid overlap between annotation boxes.
        for ux, uy, uw, uh in used_label_boxes:
            overlap_x = max(0.0, min(x + w/2, ux + uw/2) - max(x - w/2, ux - uw/2))
            overlap_y = max(0.0, min(y + h/2, uy + uh/2) - max(y - h/2, uy - uh/2))
            score += 250.0 * overlap_x * overlap_y / max(w*h, 1e-9)

        # Prefer a short but not data-covering arrow.
        score += 0.18 * np.hypot((x - target_xy[0]) / 0.25, (y - target_xy[1]) / 0.55)
        return score

    def _place_callout(row, text, candidate_centres, box_wh, edgecolor,
                       facecolor='white', arrowcolor='black', fontsize=8.0):
        """Place an annotation at the lowest-density candidate location."""
        target_xy = (float(row['max_required_package_m']), float(row['weighted_power_W']))
        centre = min(candidate_centres, key=lambda c: _label_score(c, target_xy, box_wh))
        used_label_boxes.append((centre[0], centre[1], box_wh[0], box_wh[1]))
        ax.annotate(
            text,
            target_xy,
            xytext=centre,
            textcoords='data',
            ha='center',
            va='center',
            fontsize=fontsize,
            annotation_clip=False,
            arrowprops=dict(arrowstyle='->', color=arrowcolor, lw=0.8,
                            shrinkA=4, shrinkB=5, connectionstyle='arc3,rad=0.05'),
            bbox=dict(boxstyle='round,pad=0.32', facecolor=facecolor,
                      edgecolor=edgecolor, linewidth=1.15, alpha=0.98),
            zorder=30,
        )

    def plot_rows(plot_df: pd.DataFrame, strict_overlay: bool = False) -> None:
        for ctrl, c, alpha in [(1, ps.C_OK, 0.92), (0, ps.C_BAD, 0.55)]:
            sub = plot_df[plot_df['all_states_controlled'] == ctrl]
            for pol, (marker, _) in policy_markers.items():
                sub2 = sub[sub['policy_class'] == pol]
                for em, size in em_size.items():
                    sub3 = sub2[np.isclose(sub2['emSensitivityMul'].astype(float), em)]
                    if sub3.empty:
                        continue
                    edge = 'purple' if strict_overlay else 'black'
                    lw = 1.15 if strict_overlay else 0.45
                    ax.scatter(sub3['max_required_package_m'], sub3['weighted_power_W'],
                               s=size * (1.15 if strict_overlay else 1.0), c=c,
                               marker=marker, edgecolors=edge, linewidths=lw,
                               alpha=alpha, zorder=7 if strict_overlay else (4 if ctrl else 3))

    plot_rows(df, strict_overlay=False)
    if strict_df is not None and not strict_df.empty:
        plot_rows(strict_df, strict_overlay=True)

    # Highlight the best controlled row and the best baseline-EM point from the main v2 run.
    ax.scatter(best_overall['max_required_package_m'], best_overall['weighted_power_W'],
               s=430, facecolors='none', edgecolors='gold', linewidths=2.4, zorder=12)
    _place_callout(
        best_overall,
        f"main L1 best: {best_overall['candidateID']}\n"
        f"{best_overall['weighted_power_W']:.2f} W, {dynamic_policy_label(best_overall['policyName'])}\n"
        f"EM ×{best_overall['emSensitivityMul']:.1f}, req. pkg. {best_overall['max_required_package_m']:.2f} m",
        # Candidate locations chosen in relatively open parts of the plot.
        candidate_centres=[(1.98, 10.45), (2.06, 10.55), (2.12, 10.35),
                           (2.20, 10.55), (1.92, 10.20), (2.24, 10.22)],
        box_wh=(0.43, 0.55),
        edgecolor='gold',
        facecolor='lightyellow',
        arrowcolor='black',
        fontsize=8.1,
    )

    ax.scatter(best_baseline['max_required_package_m'], best_baseline['weighted_power_W'],
               s=260, facecolors='none', edgecolors='black', linewidths=1.8, zorder=11)
    _place_callout(
        best_baseline,
        f"best baseline EM: {best_baseline['candidateID']}\n"
        f"{best_baseline['weighted_power_W']:.2f} W, {dynamic_policy_label(best_baseline['policyName'])}",
        candidate_centres=[(2.64, 8.25), (2.58, 8.18), (2.74, 8.55),
                           (2.52, 8.45), (2.78, 7.95), (2.62, 7.82)],
        box_wh=(0.36, 0.38),
        edgecolor='0.35',
        facecolor='white',
        arrowcolor='black',
        fontsize=8.0,
    )

    if best_strict is not None:
        ax.scatter(best_strict['max_required_package_m'], best_strict['weighted_power_W'],
                   s=360, facecolors='none', edgecolors='purple', linewidths=2.1, zorder=13)
        _place_callout(
            best_strict,
            f"strict confirmation: {best_strict['candidateID']}\n"
            f"{best_strict['weighted_power_W']:.2f} W, {dynamic_policy_label(best_strict['policyName'])}\n"
            f"EM ×{best_strict['emSensitivityMul']:.1f}, req. pkg. {best_strict['max_required_package_m']:.3f} m",
            candidate_centres=[(1.90, 9.58), (1.96, 9.45), (1.84, 9.75),
                               (1.72, 9.45), (2.04, 9.72), (1.66, 9.15)],
            box_wh=(0.36, 0.52),
            edgecolor='purple',
            facecolor='white',
            arrowcolor='purple',
            fontsize=8.0,
        )

    # Reference lines.
    ax.axhline(10, color=ps.C_TARGET, ls='--', lw=1.0)
    ax.text(2.98, 10.10, '10 W target', color=ps.C_TARGET, fontsize=8.5,
            ha='right', va='bottom',
            bbox=dict(facecolor='white', edgecolor='none', alpha=0.75, pad=1.5))
    for xline, label in [(1.8, '1.8 m'), (2.0, '2.0 m'), (2.25, '2.25 m'),
                         (2.5, '2.5 m'), (2.75, '2.75 m')]:
        ax.axvline(xline, color=ps.C_ENV, ls=':', lw=0.8, alpha=0.55)
        ax.text(xline+0.006, 3.95, label, color=ps.C_ENV, fontsize=7.5,
                rotation=90, va='bottom', alpha=0.85)

    # Legends are placed on the dedicated right-hand legend axis, not over the data.
    from matplotlib.lines import Line2D
    policy_handles = [Line2D([0], [0], marker=m, color='none',
                             markerfacecolor='0.65', markeredgecolor='black',
                             markersize=7.2, label=pol)
                      for pol, (m, _) in sorted(policy_markers.items(), key=lambda kv: kv[1][1])]
    em_handles = [Line2D([0], [0], marker='o', color='none',
                         markerfacecolor='0.65', markeredgecolor='black',
                         markersize=np.sqrt(em_size[em])*0.62, label=f'EM ×{em}')
                  for em in [1.0, 1.2, 1.4]]
    ctrl_handles = [
        Line2D([0], [0], marker='o', color='none', markerfacecolor=ps.C_OK,
               markeredgecolor='black', markersize=8, label='all-state controlled'),
        Line2D([0], [0], marker='o', color='none', markerfacecolor=ps.C_BAD,
               markeredgecolor='black', markersize=8, alpha=0.55,
               label=r'fails $\geq$ 1 state'),
        Line2D([0], [0], marker='o', color='none', markerfacecolor='white',
               markeredgecolor='purple', markersize=8, label='strict 1.8 m confirmation'),
    ]

    leg1 = leg_ax.legend(handles=ctrl_handles, loc='upper left', bbox_to_anchor=(0.0, 0.99),
                         fontsize=7.7, framealpha=0.95, title='feasibility/source',
                         borderaxespad=0.0, handletextpad=0.6, labelspacing=0.45)
    leg2 = leg_ax.legend(handles=policy_handles, loc='upper left', bbox_to_anchor=(0.0, 0.60),
                         fontsize=7.7, framealpha=0.95, title='load policy',
                         borderaxespad=0.0, handletextpad=0.6, labelspacing=0.45)
    leg3 = leg_ax.legend(handles=em_handles, loc='upper left', bbox_to_anchor=(0.0, 0.18),
                         fontsize=7.7, framealpha=0.95, title='EM multiplier',
                         borderaxespad=0.0, handletextpad=0.6, labelspacing=0.45)
    leg_ax.add_artist(leg1)
    leg_ax.add_artist(leg2)


    ax.set_xlabel('maximum required package length in final run (m)')
    ax.set_ylabel('ocean-weighted external-load power $P_L$ (W)')
    ax.set_title('Corrected L1 landscape with targeted strict-package confirmation\n'
                 '10 W requires 2.45–2.69 m; confirmed 1.8 m operation reaches about 8.8 W')
    ax.set_xlim(1.48, 3.0)
    ax.set_ylim(3.7, 11.0)

    fig.tight_layout()
    savefig('fig09_09_L1_operating_point.png')
    print('Wrote fig09_09_L1_operating_point')

def make_fig10_per_state_breakdown():
    """
    Figure 9.10: Per-sea-state weighted contribution for the best main L1 row,
    the best baseline-EM row, and the targeted strict-1.8 m confirmation row
    when that output is available.
    """

    dyn_base = get_dynamic_v2_run()
    df = pd.read_csv(dyn_base / 'final_summary.csv')
    df_by = pd.read_csv(dyn_base / 'final_by_seastate.csv')
    ss = pd.read_csv(dyn_base / 'all_representative_sea_states.csv')

    best_overall, best_baseline = select_best_dynamic_rows(df)

    panel_specs = [
        ('(a) Best all-state-controlled main L1 row', best_overall, df_by, ss),
        ('(b) Best baseline-EM all-state-controlled main L1 row', best_baseline, df_by, ss),
    ]

    best_strict, strict_run = select_best_strict_1p8_row(required=False)
    if best_strict is not None and strict_run is not None:
        strict_by = pd.read_csv(strict_run / 'final_by_seastate.csv')
        strict_ss = pd.read_csv(strict_run / 'all_representative_sea_states.csv')
        panel_specs.append(('(c) Confirmed strict $1.8$ m row', best_strict, strict_by, strict_ss))

    def rows_for(summary_row: pd.Series, by_df: pd.DataFrame) -> pd.DataFrame:
        if 'final_combo_index' in by_df.columns:
            sub = by_df[
                (by_df['final_combo_index'] == summary_row['final_combo_index']) &
                np.isclose(by_df['emSensitivityMul'].astype(float), float(summary_row['emSensitivityMul'])) &
                (by_df['policyName'] == summary_row['policyName'])
            ].copy()
        else:
            mask = (
                (by_df['caseID'] == summary_row['caseID']) &
                np.isclose(by_df['package_limit_m'].astype(float), float(summary_row['package_limit_m'])) &
                np.isclose(by_df['emSensitivityMul'].astype(float), float(summary_row['emSensitivityMul'])) &
                (by_df['policyName'] == summary_row['policyName'])
            )
            sub = by_df[mask].copy()
        if sub.empty:
            raise ValueError(f"Could not find per-state rows for {summary_row.to_dict()}")
        return sub

    resolved = []
    all_contrib_values = []
    for title, row, by_df, ss_df in panel_specs:
        sub = rows_for(row, by_df)
        sub = (sub.merge(ss_df[['sea_state_id', 'class', 'Hs_m', 'Tz_s', 'rep_weight']],
                         on='sea_state_id', how='left', suffixes=('', '_ss'))
                 .sort_values('sea_state_id'))
        sub['_contrib'] = sub['power_mean_W'] * sub['rep_weight']
        resolved.append((title, row, sub))
        all_contrib_values.extend(sub['_contrib'].tolist())

    n_panels = len(resolved)
    fig_h = 3.1 * n_panels
    fig, axes = plt.subplots(n_panels, 1, figsize=(8.9, fig_h), sharex=True)
    if n_panels == 1:
        axes = [axes]

    ymax = max(2.2, max(all_contrib_values) * 1.28)

    def make_panel(ax, sub, summary_row, title_prefix):
        x = np.arange(len(sub))
        colors = [ps.C_SS_OP if c == 'operational' else ps.C_SS_ST for c in sub['class']]
        contrib = sub['_contrib']
        ax.bar(x, contrib.values, color=colors, edgecolor='black', linewidth=0.4)
        for i, (_, r) in enumerate(sub.iterrows()):
            ax.text(i, contrib.iloc[i] + ymax*0.015,
                    f"{r['power_mean_W']:.1f} W",
                    ha='center', va='bottom', fontsize=7.5)
        total = contrib.sum()
        op_total = contrib[sub['class'] == 'operational'].sum()
        st_total = contrib[sub['class'] == 'stress'].sum()
        policy = dynamic_policy_label(summary_row['policyName'])
        ax.set_title(
            f"{title_prefix}: {summary_row['candidateID']}, {policy}, EM ×{summary_row['emSensitivityMul']:.1f}\n"
            f"weighted total {total:.2f} W "
            f"(operational {op_total:.2f} W, stress {st_total:.2f} W)",
            fontsize=9.2,
        )
        labels = [f"{r['sea_state_id']}\n$H_s$={r['Hs_m']:.1f}\n$w$={r['rep_weight']:.3f}"
                  for _, r in sub.iterrows()]
        ax.set_xticks(x)
        ax.set_xticklabels(labels, fontsize=7.5)
        ax.set_ylim(0, ymax)
        ax.set_ylabel('weighted contribution\n$P_\\mathrm{mean}\\,w$ (W)')

    for ax, (title, row, sub) in zip(axes, resolved):
        make_panel(ax, sub, row, title)

    from matplotlib.patches import Patch
    handles = [Patch(color=ps.C_SS_OP, label='operational state'),
               Patch(color=ps.C_SS_ST, label='stress state (Hs > 4 m)')]
    axes[0].legend(handles=handles, loc='upper right', fontsize=8.2, framealpha=0.95)

    plt.tight_layout()
    savefig('fig09_10_per_state.png')
    print('Wrote fig09_10_per_state')

def make_fig11_pareto():
    """
    Figure 9.11: Combined feasibility map across all scaling stages.
    Includes the corrected main L1 v2 run and, when available, the targeted
    strict-1.8 m five-seed confirmation.
    """

    # --- S2 long reruns ---
    s2 = pd.read_csv(f'{ROOT}/02_S2_independent_mass_sinusoid/final_candidates_long_reruns.csv')
    s2_pts = pd.DataFrame({
        'P': s2['Pavail_mean_W'],
        'Lrod': s2['Lrod_required_m'],
        'stage': 'S2 sinusoid (T=4 s)',
    })

    # --- S3 long reruns ---
    s3 = pd.read_csv(f'{ROOT}/03_S3_long_period_sinusoid/final_candidates_long_reruns.csv')
    s3_pts = pd.DataFrame({
        'P': s3['Pavail_mean_W'],
        'Lrod': s3['Lrod_required_m'],
        'stage': s3['T_base_s'].map({6: 'S3 sinusoid (T=6 s)', 8: 'S3 sinusoid (T=8 s)'}),
    })

    # --- O1 wave-follower ---
    o1 = pd.read_csv(f'{ROOT}/04_O1_power_first_ocean/nonlinear_screen_ocean_weighted_summary.csv')
    o1_pts = pd.DataFrame({
        'P': o1['ocean_weighted_power_W'],
        'Lrod': 1.8 - o1['min_rod_margin_m'],
        'stage': 'O1 wave-follower (free stroke)',
    })

    # --- O2 final ---
    o2_sum = pd.read_csv(f'{ROOT}/05_O2_feasibility_first_ocean/run_20260512_015303/final_summary.csv')
    o2_per = pd.read_csv(f'{ROOT}/05_O2_feasibility_first_ocean/run_20260512_015303/final_per_seastate_results.csv')
    o2_lrod = o2_per.groupby('candidateID')['Lrod_required_m'].max()
    o2_pts = pd.DataFrame({
        'P': o2_sum['ocean_weighted_power_W'].values,
        'Lrod': o2_sum['candidateID'].map(o2_lrod).values,
        'stage': 'O2 wave-follower (final)',
    })

    # --- B2 ---
    b2 = pd.read_csv(f'{ROOT}/07_B2_integrated_bumper_ocean/run_20260513_155852/final_summary.csv')
    b2_pts = pd.DataFrame({
        'P': b2['ocean_weighted_power_W'],
        'Lrod': b2['Lrod_required_max_m'],
        'stage': 'B2 integrated bumpers',
    })

    # --- L1 main v2 ---
    dyn_base = get_dynamic_v2_run()
    l1 = pd.read_csv(dyn_base / 'final_summary.csv')
    l1_pts = pd.DataFrame({
        'P': l1['weighted_power_W'],
        'Lrod': l1['max_required_package_m'],
        'stage': 'L1 load-tuned',
    })
    l1_ctrl = l1[l1['all_states_controlled'] == 1]
    l1_ctrl_pts = pd.DataFrame({
        'P': l1_ctrl['weighted_power_W'],
        'Lrod': l1_ctrl['max_required_package_m'],
        'stage': 'L1 load-tuned, all-state controlled',
    })
    best_l1, _best_l1_baseline = select_best_dynamic_rows(l1)

    # --- Targeted strict-1.8 m confirmation ---
    strict_df, _strict_run = read_strict_1p8_summary(required=False)
    best_strict, _ = select_best_strict_1p8_row(required=False)
    extra_pts = []
    if strict_df is not None and not strict_df.empty:
        strict_pts = pd.DataFrame({
            'P': strict_df['weighted_power_W'],
            'Lrod': strict_df['max_required_package_m'],
            'stage': 'L1 strict 1.8 m confirmation',
        })
        strict_ctrl = strict_df[strict_df['all_states_controlled'] == 1]
        strict_ctrl_pts = pd.DataFrame({
            'P': strict_ctrl['weighted_power_W'],
            'Lrod': strict_ctrl['max_required_package_m'],
            'stage': 'L1 strict 1.8 m confirmation, controlled',
        })
        extra_pts = [strict_pts, strict_ctrl_pts]

    stages_order = [
        ('S2 sinusoid (T=4 s)',           '#1f77b4', 'o'),
        ('S3 sinusoid (T=6 s)',           '#9467bd', 'o'),
        ('S3 sinusoid (T=8 s)',           '#d62728', 'o'),
        ('O1 wave-follower (free stroke)','#ff7f0e', 's'),
        ('O2 wave-follower (final)',      '#2ca02c', 'D'),
        ('B2 integrated bumpers',         '#e377c2', 'X'),
        ('L1 load-tuned',                 '#17becf', '^'),
        ('L1 load-tuned, all-state controlled', 'gold', '*'),
        ('L1 strict 1.8 m confirmation',  'purple', 'v'),
        ('L1 strict 1.8 m confirmation, controlled', '#00aa55', 'P'),
    ]

    all_data = pd.concat([s2_pts, s3_pts, o1_pts, o2_pts, b2_pts,
                          l1_pts, l1_ctrl_pts, *extra_pts],
                         ignore_index=True).dropna(subset=['P','Lrod'])

    fig, ax = plt.subplots(figsize=(11.4, 6.1))

    # Target region (upper left)
    ax.fill_betweenx([10, 16], 0.5, 1.8, color=ps.C_OK, alpha=0.08, zorder=0)
    ax.text(1.0, 13.5, 'TARGET\nregion', fontsize=10, color=ps.C_OK,
            ha='center', va='center', alpha=0.9, fontweight='bold')

    # Plot each stage in order, controlled markers on top.
    for stg, c, m in stages_order:
        sub = all_data[all_data['stage']==stg]
        if not len(sub):
            continue
        controlled_stage = ('controlled' in stg)
        strict_stage = ('strict' in stg)
        size = 120 if controlled_stage else (85 if strict_stage else 55)
        z = 22 if controlled_stage else (12 if strict_stage else 5)
        ec = 'black' if controlled_stage or strict_stage else 'white'
        lw = 0.9 if controlled_stage or strict_stage else 0.4
        ax.scatter(sub['Lrod'], sub['P'], s=size, c=c, marker=m,
                   edgecolors=ec, linewidths=lw, alpha=0.92,
                   label=stg, zorder=z)

    # Mark the best L1 all-state-controlled row.
    ax.annotate(
        f"{best_l1['candidateID']}\n"
        f"{best_l1['weighted_power_W']:.2f} W @ {best_l1['max_required_package_m']:.2f} m\n"
        f"{dynamic_policy_label(best_l1['policyName'])}, EM ×{best_l1['emSensitivityMul']:.1f}",
        (best_l1['max_required_package_m'], best_l1['weighted_power_W']),
        xytext=(8.20, 11.20), textcoords='data', ha='center', va='center',
        fontsize=9, fontweight='bold', annotation_clip=False,
        arrowprops=dict(arrowstyle='->', color='black', lw=0.8,
                        shrinkA=5, shrinkB=5, connectionstyle='arc3,rad=0.03'),
        bbox=dict(boxstyle='round,pad=0.35', facecolor='lightyellow',
                  edgecolor='gold', linewidth=1.2))

    # Mark strict confirmation row if available.
    if best_strict is not None:
        ax.annotate(
            f"strict 1.8 m confirmed\n"
            f"{best_strict['weighted_power_W']:.2f} W @ {best_strict['max_required_package_m']:.3f} m\n"
            f"{dynamic_policy_label(best_strict['policyName'])}, EM ×{best_strict['emSensitivityMul']:.1f}",
            (best_strict['max_required_package_m'], best_strict['weighted_power_W']),
            xytext=(3.55, 12.55), textcoords='data', ha='center', va='center',
            fontsize=8.5, fontweight='bold', annotation_clip=False,
            arrowprops=dict(arrowstyle='->', color='purple', lw=0.8,
                            shrinkA=5, shrinkB=5, connectionstyle='arc3,rad=-0.08'),
            bbox=dict(boxstyle='round,pad=0.32', facecolor='white',
                      edgecolor='purple', linewidth=1.1))

    # Mark S2 long winner.
    ax.annotate('S2 long rerun\n10.24 W @ 1.76 m',
                (1.761, 10.244), xytext=(1.92, 14.10), textcoords='data',
                ha='center', va='center', fontsize=9, fontweight='bold',
                annotation_clip=False,
                arrowprops=dict(arrowstyle='->', color='black', lw=0.8,
                                shrinkA=5, shrinkB=5, connectionstyle='arc3,rad=0.02'),
                bbox=dict(boxstyle='round,pad=0.35', facecolor='lightyellow',
                          edgecolor='gold', linewidth=1.2))

    # Constraint lines.
    ax.axhline(10, color=ps.C_TARGET, ls='--', lw=1.2)
    ax.text(18, 10.2, '10 W target', color=ps.C_TARGET, fontsize=9, ha='right', va='bottom')
    ax.axvline(1.8, color=ps.C_ENV, ls=':', lw=1.2)
    ax.text(1.78, 1.0, '1.8 m envelope', color=ps.C_ENV, fontsize=9,
            rotation=90, va='bottom', ha='right')

    ax.set_xscale('log')
    ax.set_xlabel('worst-case required package length $L_\\mathrm{rod,req}$ (m, log scale)')
    ax.set_ylabel('mean external-load power $P_L$ (W)')
    ax.set_title('All scaling-stage candidates: power vs required package length\n'
                 'strict 1.8 m can be controlled below target; controlled 10 W needs about 2.45–2.69 m')
    ax.legend(loc='center left', bbox_to_anchor=(1.02, 0.5),
              fontsize=8.2, framealpha=0.95)
    ax.set_xlim(1.3, 20)
    ax.set_ylim(0, 16)

    ax.set_xticks([1.4, 1.6, 1.8, 2.0, 2.5, 3.0, 4, 5, 7, 10, 15, 20])
    ax.set_xticklabels(['1.4', '1.6', '1.8', '2.0', '2.5', '3.0', '4', '5', '7', '10', '15', '20'])

    plt.tight_layout()
    savefig('fig09_11_combined_pareto.png', bbox_inches='tight')
    print('Wrote fig09_11_combined_pareto')

FIGURE_BUILDERS = [
    ('fig09_01_sea_states', make_fig01_sea_states),
    ('fig09_02_sinusoidal_screen', make_fig02_sinusoidal),
    ('fig09_03_sinusoidal_long', make_fig03_sinusoidal_long),
    ('fig09_04_O1_screen', make_fig04_O1_screen),
    ('fig09_05_O2_screen', make_fig05_O2_screen),
    ('fig09_06_B1_sensitivity', make_fig06_B1_sensitivity),
    ('fig09_07_B2_failure', make_fig07_B2_failure),
    ('fig09_08_L1_recovery', make_fig08_L1_recovery),
    ('fig09_09_L1_operating_point', make_fig09_L1_operating_point),
    ('fig09_10_per_state', make_fig10_per_state_breakdown),
    ('fig09_11_combined_pareto', make_fig11_pareto),
]


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description='Generate all Chapter 9 figures from saved results.'
    )
    parser.add_argument(
        '--root',
        default=str(Path(__file__).resolve().parents[1] / 'results'),
        help='Path to the results folder. Default: ../results.',
    )
    parser.add_argument(
        '--out',
        default=str(Path(__file__).resolve().parent / 'output'),
        help='Output folder for figures. Default: ./output',
    )
    parser.add_argument(
        '--stop-on-error',
        action='store_true',
        help='Stop immediately if one figure fails instead of continuing to the next one.',
    )
    return parser.parse_args()


def main() -> int:
    global ROOT, FIG_DIR

    args = parse_args()
    ROOT = str(Path(args.root).resolve())
    FIG_DIR = Path(args.out)
    if not FIG_DIR.is_absolute():
        FIG_DIR = Path(ROOT) / FIG_DIR
    FIG_DIR.mkdir(parents=True, exist_ok=True)

    print('=' * 72)
    print('Chapter 9 figure generator')
    print(f'Input root : {ROOT}')
    print(f'Output dir : {FIG_DIR}')
    print('=' * 72)

    failures = []
    for i, (name, builder) in enumerate(FIGURE_BUILDERS, start=1):
        print(f'[{i:02d}/{len(FIGURE_BUILDERS):02d}] Generating {name} ...')
        try:
            builder()
            plt.close('all')
            print(f'       OK: {name}')
        except Exception as exc:
            plt.close('all')
            msg = ''.join(traceback.format_exception_only(type(exc), exc)).strip()
            failures.append((name, msg))
            print(f'       FAILED: {name}')
            print(f'       {msg}')
            if args.stop_on_error:
                traceback.print_exc()
                return 1

    print('=' * 72)
    if failures:
        print(f'Finished with {len(failures)} failed figure(s):')
        for name, msg in failures:
            print(f'  - {name}: {msg}')
        print(f'Figures successfully generated are in: {FIG_DIR}')
        return 1

    print(f'All figures generated successfully in: {FIG_DIR}')
    print('=' * 72)
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
