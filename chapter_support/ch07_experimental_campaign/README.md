# Chapter 7 — Experimental Campaign

This folder contains the Chapter 7 analysis scripts and generated outputs used for the thesis, *Experimental Setup and Results*. The cleaned experimental input data are stored once at the repository root in `experimental_data/`.

The campaign identifies the main prototype parameters and checks the wave-driven response of the internal electromagnetic harvester. The included analyses cover PTFE/friction diagnostics, load-dependent free decay, electromechanical voltage-speed extraction, steady-state wave-driven load sweeps, frequency-response tests, amplitude-response tests, and multi-amplitude open-circuit decay.

## Folder layout

```text
<repository-root>/
├── experimental_data/      cleaned CSV logs and measured constants used as script inputs
└── chapter_support/
    └── ch07_experimental_campaign/
        ├── analysis/       Python analysis workflows and generated output folders
        ├── requirements.txt
        └── README.md
```

## Main analysis workflows

| Folder | Script | Thesis role |
|---|---|---|
| `analysis/01_ptfe_decay_experiments/` | `analyse_ptfe_decay.py` | Diagnostic comparison before/after PTFE-related friction changes. |
| `analysis/02_decay_experiments/` | `decay_analysis.py`, `kemf_analysis.py` | Load-dependent free-decay response, damping decomposition, bypass-path energy, and voltage-speed `K_emf` extraction. |
| `analysis/03_steady_state_resonance/` | `analyze_steady_state_resonance.py` | Resonance-region load sweep used to identify the strongest tested load. |
| `analysis/04_frequency_sweep/` | `analyze_frequency_response.py` | Variable-amplitude and constant-amplitude frequency response. |
| `analysis/05_amplitude_sweep/` | `analyze_amplitude_sweep.py` | Fixed-period amplitude sweep and simulator delivery assessment. |
| `analysis/07_multi_amplitude_decay/` | `analyze_multi_amplitude_decay.py` | Open-circuit amplitude-dependent natural frequency and Coulomb-plus-viscous loss decomposition. |

The motor thermal drift logs are kept under `experimental_data/motor_thermal_drift_diagnostic/` as diagnostic data. They are not a separate thesis figure workflow in this folder.

## Reproduction workflow

Install the Python dependencies from `ch07_experimental_campaign/requirements.txt`, then run each script from its own folder:

```bash
cd analysis/02_decay_experiments
python decay_analysis.py
python kemf_analysis.py
```

Each workflow discovers `<repository-root>/experimental_data/` by walking upward from the script location and writes to its local `output/` folder. This means the repository can be moved or renamed without editing script paths, as long as `experimental_data/` remains at the repository root.

Suggested order:

1. `analysis/01_ptfe_decay_experiments/analyse_ptfe_decay.py`
2. `analysis/02_decay_experiments/decay_analysis.py`
3. `analysis/02_decay_experiments/kemf_analysis.py`
4. `analysis/03_steady_state_resonance/analyze_steady_state_resonance.py`
5. `analysis/04_frequency_sweep/analyze_frequency_response.py`
6. `analysis/05_amplitude_sweep/analyze_amplitude_sweep.py`
7. `analysis/07_multi_amplitude_decay/analyze_multi_amplitude_decay.py`

The included output folders contain the generated figures and tables used for the thesis chapter.

## Main thesis figures and tables

| Thesis result | Output file |
|---|---|
| Load-dependent free-decay core validation | `analysis/02_decay_experiments/output/fig_free_decay_core_validation.png` |
| Free-decay damping decomposition | `analysis/02_decay_experiments/output/fig_damping_decomposition.png` |
| Free-decay summary table | `analysis/02_decay_experiments/output/free_decay_summary_table.tex` |
| Damping decomposition table | `analysis/02_decay_experiments/output/damping_decomposition_table.csv` |
| Key `K_emf` voltage-speed outputs | `analysis/02_decay_experiments/output/kemf_by_load.csv`, `analysis/02_decay_experiments/output/fig_kemf_voltage_speed.png` |
| Multi-amplitude summary | `analysis/07_multi_amplitude_decay/output/summary_by_amplitude.csv`, `analysis/07_multi_amplitude_decay/output/table_multi_amplitude_decay_summary.tex` |
| Multi-amplitude damping/loss figures | `analysis/07_multi_amplitude_decay/output/fig_02_summary_vs_amplitude.png`, `fig_06_coulomb_viscous_decomposition.png`, `fig_07_cycle_resolved_coulomb_fit.png` |
| Resonance-region load sweep | `analysis/03_steady_state_resonance/output/fig_02_benchmark_power_and_motion_vs_load.png`, `table_steady_state_summary.tex` |
| Frequency response | `analysis/04_frequency_sweep/output/fig_02_frequency_response_main.png` |
| Constant-amplitude frequency sweep | `analysis/04_frequency_sweep/output/fig_03_constant_amplitude_summary.png` |
| Harmonic-resonance diagnostic | `analysis/04_frequency_sweep/output/fig_05_harmonic_resonance_mechanism.png` |
| Frequency-sweep power/velocity relation | `analysis/04_frequency_sweep/output/fig_04_power_vs_reconstructed_velocity.png` |
| Amplitude-response waveform and power figures | `analysis/05_amplitude_sweep/output/fig_01_carriage_waveform_vs_amplitude.png`, `fig_02_power_vs_amplitude.png` |

## Important interpretation notes

- `p_bypass` is bypass-path dissipated power. It should not be described as stored battery power.
- The load-dependent free-decay tests support the electrical-loading and damping trends, but the heavily damped low-resistance cases have limited visible oscillations.
- The multi-amplitude decay data are treated as open-circuit data even if some CSV metadata fields still contain load or bypass-mode values from the logger state.
