# Chapter 9 candidate parameter views

This folder contains supplementary plots and tables for the 251 unique candidate rows used to build `fig09_11_combined_pareto.png`.

## Files

- `fig09_11_candidate_design_parameters_251.csv`: canonical table with one row per unique candidate plotted in Fig. 9.11.
- `fig09_11_candidate_parameter_frequency_summary.csv`: count summary for each plotted parameter.
- `fig09_12_candidate_parameter_distributions.png`: small-multiple count plots for the main configured parameters.
- `fig09_13_candidate_parameter_matrix.png`: row-by-row categorical map of each candidate. This is useful for seeing stage-wise patterns; use the CSV for exact values.
- `fig09_14m_explored_design_space.html`: interactive parallel-categories view. Open in a browser and drag across categories to inspect combinations.
- `explored_design_space.png`: static exported view of the explored design space.

## Candidate count by stage

```text
S2           14
S3_6s        20
S3_8s        20
O1           45
O2           13
B2           25
L1           96
L1_strict    18
```

Fig. 9.11 overlays extra controlled markers for some L1 rows, but this table counts unique candidate rows only. That is why the table has 251 rows rather than counting overlay markers as additional designs.
