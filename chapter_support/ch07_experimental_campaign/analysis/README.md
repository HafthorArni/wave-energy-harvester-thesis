# Analysis Scripts

Each numbered subfolder contains one reproducible analysis workflow. The scripts discover the root-level `experimental_data/` folder from their own file location, so the repository can be moved or renamed without editing paths.

## Python dependencies

Use `../requirements.txt` from the analysis folder for the Python environment:

```bash
pip install -r ../requirements.txt
```

The scripts use `numpy`, `pandas`, `matplotlib`, and `scipy`.

## Authoritative scripts

| Workflow | Script(s) | Input folder | Output folder |
|---|---|---|---|
| PTFE decay diagnostic | `01_ptfe_decay_experiments/analyse_ptfe_decay.py` | `<repository-root>/experimental_data/ptfe_decay_experiments/` | `01_ptfe_decay_experiments/output/` |
| Load-dependent free decay | `02_decay_experiments/decay_analysis.py` | `<repository-root>/experimental_data/decay_experiments/` | `02_decay_experiments/output/` |
| Voltage-speed and energy checks | `02_decay_experiments/kemf_analysis.py` | `<repository-root>/experimental_data/decay_experiments/` | `02_decay_experiments/output/` |
| Steady-state resonance/load sweep | `03_steady_state_resonance/analyze_steady_state_resonance.py` | `<repository-root>/experimental_data/steady_state_resonance/` | `03_steady_state_resonance/output/` |
| Frequency sweep | `04_frequency_sweep/analyze_frequency_response.py` | `<repository-root>/experimental_data/frequency_sweep/`, `<repository-root>/experimental_data/frequency_sweep_same_amplitude/` | `04_frequency_sweep/output/` |
| Amplitude sweep | `05_amplitude_sweep/analyze_amplitude_sweep.py` | `<repository-root>/experimental_data/amplitude_sweep/` | `05_amplitude_sweep/output/` |
| Multi-amplitude open-circuit decay | `07_multi_amplitude_decay/analyze_multi_amplitude_decay.py` | `<repository-root>/experimental_data/multi_amplitude_free_decay/` | `07_multi_amplitude_decay/output/` |

## Notes

- The `output/` folders are included to make the exported figures and tables inspectable without rerunning the scripts.
- Console logs inside output folders preserve the exact run context from the most recent generation.
- The scripts auto-discover the repository root by locating the root-level `experimental_data/` folder. There is no alternate data-folder fallback.
