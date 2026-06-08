# Cleaned Experimental Data

This folder contains the cleaned input data used by the Chapter 7 analysis scripts.

The data are grouped by experiment type. Each analysis script reads from one or more of these folders and writes generated results to its corresponding `analysis/<workflow>/output/` folder.

## Data groups

| Folder | Contents | Used by |
|---|---|---|
| `ptfe_decay_experiments/` | Before/after PTFE free-decay diagnostic logs at 15, 20, and 25 cm nominal drops. | `analysis/01_ptfe_decay_experiments/` |
| `decay_experiments/` | Six-run free-decay sets for open circuit and each tested electrical load. | `analysis/02_decay_experiments/` |
| `steady_state_resonance/` | Paired simulator and generator-monitor logs for the resonance-region load sweep. | `analysis/03_steady_state_resonance/` |
| `frequency_sweep/` | Variable-amplitude frequency-sweep runs. | `analysis/04_frequency_sweep/` |
| `frequency_sweep_same_amplitude/` | Constant-amplitude frequency-sweep runs near `A = 0.4 m`. | `analysis/04_frequency_sweep/` |
| `amplitude_sweep/` | Fixed-period, variable-command-amplitude wave-driven runs. | `analysis/05_amplitude_sweep/` |
| `multi_amplitude_free_decay/` | Open-circuit free-decay logs at nominal 5, 10, 15, 20, and 25 cm releases. | `analysis/07_multi_amplitude_decay/` |
| `motor_thermal_drift_diagnostic/` | Diagnostic resonance logs retained for traceability. | Not a separate thesis figure workflow. |

## File naming conventions

- `wave_genmon_*.csv` files are generator-monitor logs from the prototype electronics.
- `wave_sim_*.csv` files are simulator-side logs recorded during paired wave-driven runs.
- Matching generator and simulator files share a timestamp in the filename.
- `feather_genmon_log_*.csv` files are manually recorded generator-monitor logs for free-decay tests.

## Typical columns

The exact column set varies slightly by experiment, but the analysis scripts expect combinations of the following logged quantities:

| Column type | Examples |
|---|---|
| Time | timestamp strings, monotonic milliseconds, elapsed time |
| Experiment metadata | mode, load resistance, shunt resistance, commanded amplitude, commanded period |
| Simulator motion | simulator/reference position, actual simulator displacement, experiment cycle |
| Generator motion | carriage/generator position or reconstructed displacement |
| Electrical measurements | generator voltage, current, bypass-path power, logged resistance values |
| Diagnostics | temperature, internal counters, logger state fields |

The scripts contain the definitive column-discovery and parsing logic for each dataset.
