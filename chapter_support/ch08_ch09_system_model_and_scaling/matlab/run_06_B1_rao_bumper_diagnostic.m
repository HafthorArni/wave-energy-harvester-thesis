function run_06_B1_rao_bumper_diagnostic()
%% run_06_B1_rao_bumper_diagnostic.m
% =====================================================================
% Ocean-weighted irregular-wave RAO and bumper diagnostic sweep.
%
% Purpose:
%   Extends the ocean screening workflow with a simple buoy heave RAO,
%   explicit moving-mass and total-buoy-mass tracking, package-length
%   classes, cutout-weighted power metrics, k3 Duffing sensitivity, and an
%   optional soft-stop bumper diagnostic.
%
% Main analysis components:
%   1) Free-floating vertical-cylinder RAO sensitivity using candidate-level
%      buoy mass and added mass.
%   2) Separate moving-carriage mass and total-buoy-mass columns.
%   3) Graded technology scenarios from baseline to aspirational cases.
%   4) Package-length classes from compact to relaxed practical limits.
%   5) Pareto and best-per-package-limit summaries.
%   6) Cutout-weighted power for package limits from 1.0 m to 3.0 m.
%   7) k3 Duffing sensitivity and optional bumper sensitivity.
%   8) Regression check comparing the bumper-capable simulator with the
%      earlier simulator when bumper terms are disabled.
%
% Required repository-relative files:
%   simulator/old_versions/simulate_scaled_harvester_v6.m
%   simulator/old_versions/simulate_scaled_harvester.m
%   simulator/helpers/
%   ../data/pde_fields/field_PDE_case_A_coil_window.csv/json
%   ../data/sea_state/AR_TS_MO_Surtseyjardufl.nc
%
% Output folder:
%   ../results/06_B1_rao_bumper_diagnostic/run_YYYYMMDD_HHMMSS/
% =====================================================================

close all; clc;
scriptStart = tic;
stageTimes = struct();

scriptDir = fileparts(mfilename('fullpath'));
addpath(scriptDir, '-begin');
simulatorDir = fullfile(scriptDir, 'simulator');
if exist(simulatorDir, 'dir')
    addpath(simulatorDir, '-begin');
end
oldSimulatorDir = fullfile(simulatorDir, 'old_versions');
if exist(oldSimulatorDir, 'dir')
    addpath(oldSimulatorDir, '-begin');
end
helpersDir = fullfile(scriptDir, 'simulator', 'helpers');
if exist(helpersDir, 'dir')
    addpath(helpersDir, '-begin');
end

cfg = default_config_v6(scriptDir);
if ~exist(cfg.paths.outputDir, 'dir'); mkdir(cfg.paths.outputDir); end

cfg.paths.runtimeLogPath   = fullfile(cfg.paths.outputDir, 'runtime_log.txt');
cfg.paths.spectralCsv      = fullfile(cfg.paths.outputDir, 'spectral_screen_all_loads.csv');
cfg.paths.operationalCsv   = fullfile(cfg.paths.outputDir, 'operational_screen_per_seastate.csv');
cfg.paths.finalCsv         = fullfile(cfg.paths.outputDir, 'final_per_seastate.csv');
cfg.paths.raoCsv           = fullfile(cfg.paths.outputDir, 'rao_sensitivity_per_seastate.csv');
cfg.paths.k3Csv            = fullfile(cfg.paths.outputDir, 'k3_sensitivity_per_seastate.csv');
cfg.paths.bumperCsv        = fullfile(cfg.paths.outputDir, 'bumper_sensitivity_per_seastate.csv');
cfg.paths.stressCsv        = fullfile(cfg.paths.outputDir, 'stress_check_per_seastate.csv');
cfg.paths.paretoCsv        = fullfile(cfg.paths.outputDir, 'pareto_frontier.csv');
cfg.paths.regressionCsv    = fullfile(cfg.paths.outputDir, 'regression_check_results.csv');

assert_file_exists(fullfile(scriptDir, 'simulator', 'old_versions', 'simulate_scaled_harvester_v6.m'), ...
    'simulate_scaled_harvester_v6.m not found at simulator/old_versions/simulate_scaled_harvester_v6.m.');
hasOrigSim = isfile(fullfile(scriptDir, 'simulator', 'old_versions', 'simulate_scaled_harvester.m'));
assert_file_exists(cfg.paths.waveNcPath, ...
    'Surtseyjardufl NetCDF file was not found. Update cfg.paths.waveNcPath.');
assert_file_exists(fullfile(cfg.paths.pdeFieldDir, 'field_PDE_case_A_coil_window.csv'), ...
    'PDE field CSV was not found. Update cfg.paths.pdeFieldDir.');
assert_file_exists(fullfile(cfg.paths.pdeFieldDir, 'field_PDE_case_A_coil_window.json'), ...
    'PDE field JSON was not found. Update cfg.paths.pdeFieldDir.');

emCalib = read_json_if_exists(cfg.paths.emCalibrationJson);
cvCalib = read_json_if_exists(cfg.paths.coupledSummaryJson);
cfg = inherit_validated_parameters(cfg, emCalib, cvCalib);

write_text_file(fullfile(cfg.paths.outputDir, 'sweep_v6_config.json'), ...
    jsonencode(cfg, 'PrettyPrint', true));

log_msg(cfg, '========== SCALED DESIGN OCEAN SWEEP v6 START ==========', true);
print_header(cfg);

%% ===== STAGE R: REGRESSION CHECK (early so failures are caught fast) =====
stTic = tic;
if cfg.regression.runCheck && hasOrigSim
    log_msg(cfg, '========== STAGE R: SIMULATOR REGRESSION CHECK ==========', true);
    Treg = run_simulator_regression_check(cfg);
    writetable(Treg, cfg.paths.regressionCsv);
    maxRelErr = max(Treg.rel_err_max, [], 'omitnan');
    log_msg(cfg, sprintf('Regression: max relative error across %d test cases = %.3e', ...
        height(Treg), maxRelErr), true);
    if maxRelErr > cfg.regression.tolerance
        warning('Regression check exceeded tolerance %.3e. Inspect %s.', ...
            cfg.regression.tolerance, cfg.paths.regressionCsv);
    else
        log_msg(cfg, 'Regression check PASSED.', true);
    end
elseif ~hasOrigSim
    log_msg(cfg, 'Regression check skipped: simulate_scaled_harvester.m not in folder.', true);
else
    log_msg(cfg, 'Regression check disabled by config.', true);
end
stageTimes.regression_s = toc(stTic);

%% ===== STAGE 0: SEA-STATE PROCESSING =====
stTic = tic;
log_msg(cfg, '========== STAGE 0: SEA-STATE PROCESSING ==========', true);
seaRaw = read_surtseyjardufl_nc(cfg);
writetable(seaRaw, fullfile(cfg.paths.outputDir, 'sea_state_raw_qc_filtered.csv'));
[seaBins, seaStates] = build_representative_sea_states(cfg, seaRaw);
writetable(seaBins,   fullfile(cfg.paths.outputDir, 'sea_state_occurrence_bins.csv'));
writetable(seaStates, fullfile(cfg.paths.outputDir, 'sea_state_representatives.csv'));
log_msg(cfg, sprintf('QC-filtered samples: %d, representative states: %d', ...
    height(seaRaw), height(seaStates)), true);

maskOper = seaStates.class == "operational";
seaStatesOper = seaStates(maskOper, :);
log_msg(cfg, sprintf('Operational reps: %d, stress reps: %d', ...
    nnz(maskOper), nnz(~maskOper)), true);
stageTimes.sea_states_s = toc(stTic);

%% ===== STAGE 1: SPECTRAL SCREEN =====
stTic = tic;
log_msg(cfg, '========== STAGE 1: SPECTRAL SCREEN ==========', true);
Tspec = run_spectral_screen_v6(cfg, seaStatesOper);
writetable(Tspec, cfg.paths.spectralCsv);
log_msg(cfg, sprintf('Spectral rows: %d', height(Tspec)), true);

TspecBest = select_best_spectral_loads(Tspec);
writetable(TspecBest, fullfile(cfg.paths.outputDir, 'spectral_best_load_per_design.csv'));

Tcand = build_candidates_by_package_class(cfg, TspecBest);
writetable(Tcand, fullfile(cfg.paths.outputDir, 'all_candidates.csv'));
TclassSummary = summarize_candidates_by_class(Tcand);
writetable(TclassSummary, fullfile(cfg.paths.outputDir, 'candidate_class_summary.csv'));
log_msg(cfg, sprintf('Candidate shortlist: %d (across %d package classes)', ...
    height(Tcand), height(TclassSummary)), true);
stageTimes.spectral_screen_s = toc(stTic);

if cfg.execution.prebuildPdeCaches
    log_msg(cfg, 'Prebuilding PDE caches for candidate coil counts...', true);
    prebuild_pde_caches_for_candidates(cfg, Tcand);
end

%% ===== STAGE 2: OPERATIONAL NONLINEAR SCREEN =====
stTic = tic;
log_msg(cfg, '========== STAGE 2: OPERATIONAL NONLINEAR SCREEN ==========', true);
Toper = run_nonlinear_stage(cfg, Tcand, seaStatesOper, "operational");
writetable(Toper, cfg.paths.operationalCsv);
ToperAgg = aggregate_with_pareto_cutoffs(cfg, Toper, "operational");
writetable(ToperAgg, fullfile(cfg.paths.outputDir, 'operational_screen_summary.csv'));
log_msg(cfg, sprintf('Operational rows: %d, candidates aggregated: %d', ...
    height(Toper), height(ToperAgg)), true);
stageTimes.operational_screen_s = toc(stTic);

%% ===== STAGE 3: FINAL ALL-SEA-STATE RERUN (Pareto-aware) =====
stTic = tic;
log_msg(cfg, '========== STAGE 3: FINAL ALL-SEA-STATE RERUN ==========', true);
TfinalCand = select_final_candidates_pareto(cfg, ToperAgg, Tcand);
writetable(TfinalCand, fullfile(cfg.paths.outputDir, 'final_candidates.csv'));
log_msg(cfg, sprintf('Final candidates selected: %d', height(TfinalCand)), true);

Tfinal = run_nonlinear_stage(cfg, TfinalCand, seaStates, "final");
writetable(Tfinal, cfg.paths.finalCsv);
TfinalAgg = aggregate_with_pareto_cutoffs(cfg, Tfinal, "final");
writetable(TfinalAgg, fullfile(cfg.paths.outputDir, 'final_summary.csv'));
log_msg(cfg, sprintf('Final rows: %d', height(Tfinal)), true);
stageTimes.final_rerun_s = toc(stTic);

% Identify top N candidates for sensitivity stages (by ocean_weighted_power_W).
TfinalTop = select_top_for_sensitivities(cfg, TfinalAgg, TfinalCand);

%% ===== STAGE 4: RAO SENSITIVITY =====
stTic = tic;
if cfg.rao.runSensitivity && ~isempty(TfinalTop)
    log_msg(cfg, '========== STAGE 4: RAO SENSITIVITY ==========', true);
    Trao = run_rao_sensitivity(cfg, TfinalTop, seaStates);
    writetable(Trao, cfg.paths.raoCsv);
    TraoAgg = aggregate_with_pareto_cutoffs(cfg, Trao, "rao_sens");
    writetable(TraoAgg, fullfile(cfg.paths.outputDir, 'rao_sensitivity_summary.csv'));
    log_msg(cfg, sprintf('RAO sensitivity rows: %d', height(Trao)), true);
else
    log_msg(cfg, 'RAO sensitivity skipped.', true);
end
stageTimes.rao_sensitivity_s = toc(stTic);

%% ===== STAGE 5: k3 DUFFING SENSITIVITY =====
stTic = tic;
if cfg.k3sens.runSensitivity && ~isempty(TfinalTop)
    log_msg(cfg, '========== STAGE 5: k3 DUFFING SENSITIVITY ==========', true);
    Tk3 = run_k3_sensitivity(cfg, TfinalTop, seaStates);
    writetable(Tk3, cfg.paths.k3Csv);
    Tk3Agg = aggregate_with_pareto_cutoffs(cfg, Tk3, "k3_sens");
    writetable(Tk3Agg, fullfile(cfg.paths.outputDir, 'k3_sensitivity_summary.csv'));
    log_msg(cfg, sprintf('k3 sensitivity rows: %d', height(Tk3)), true);
else
    log_msg(cfg, 'k3 sensitivity skipped.', true);
end
stageTimes.k3_sensitivity_s = toc(stTic);

%% ===== STAGE 6: SOFT-STOP BUMPER DIAGNOSTIC =====
stTic = tic;
if cfg.bumper.runDiagnostic && ~isempty(TfinalTop)
    log_msg(cfg, '========== STAGE 6: SOFT-STOP BUMPER DIAGNOSTIC ==========', true);
    Tbump = run_bumper_diagnostic(cfg, TfinalTop, seaStates);
    writetable(Tbump, cfg.paths.bumperCsv);
    TbumpAgg = aggregate_with_pareto_cutoffs(cfg, Tbump, "bumper");
    writetable(TbumpAgg, fullfile(cfg.paths.outputDir, 'bumper_sensitivity_summary.csv'));
    log_msg(cfg, sprintf('Bumper diagnostic rows: %d', height(Tbump)), true);
else
    log_msg(cfg, 'Bumper diagnostic skipped.', true);
end
stageTimes.bumper_sensitivity_s = toc(stTic);

%% ===== STAGE 7: STRESS CHECK =====
stTic = tic;
if cfg.stress.runCheck && ~isempty(TfinalTop)
    log_msg(cfg, '========== STAGE 7: STRESS CHECK ==========', true);
    Tstress = run_stress_check(cfg, TfinalTop);
    writetable(Tstress, cfg.paths.stressCsv);
    log_msg(cfg, sprintf('Stress check rows: %d', height(Tstress)), true);
else
    log_msg(cfg, 'Stress check skipped.', true);
end
stageTimes.stress_check_s = toc(stTic);

%% ===== STAGE 8: PARETO FRONTIER + BEST-PER-LIMIT =====
stTic = tic;
log_msg(cfg, '========== STAGE 8: PARETO FRONTIER ==========', true);
TPareto = build_pareto_frontier(cfg, TfinalAgg);
writetable(TPareto, cfg.paths.paretoCsv);

TBestPerLimit = best_per_package_limit(cfg, TfinalAgg);
writetable(TBestPerLimit, fullfile(cfg.paths.outputDir, 'best_per_package_limit.csv'));

try
    plot_pareto(cfg, TPareto, TfinalAgg, TBestPerLimit);
catch ME
    warning('Pareto plot failed: %s', ME.message);
end
stageTimes.pareto_s = toc(stTic);

%% ===== SUMMARY =====
stageTimes.total_s = toc(scriptStart);
write_summary_v6(cfg, stageTimes, TfinalAgg, TPareto, TBestPerLimit);
log_msg(cfg, '========== SCALED DESIGN OCEAN SWEEP v6 FINISHED ==========', true);
log_msg(cfg, sprintf('Total runtime: %s', format_duration(stageTimes.total_s)), true);
log_msg(cfg, sprintf('Output folder: %s', cfg.paths.outputDir), true);

end % main function


%% ===================================================================== %%
%%                              CONFIG                                   %%
%% ===================================================================== %%
function cfg = default_config_v6(scriptDir)
cfg = struct();

% ---- Paths ----------------------------------------------------------
cfg.paths.scriptDir         = scriptDir;
cfg.paths.outputBaseDir     = fullfile(scriptDir, '..', 'results', '06_B1_rao_bumper_diagnostic');
cfg.paths.outputDir         = fullfile(cfg.paths.outputBaseDir, ...
                                       ['run_' datestr(now, 'yyyymmdd_HHMMSS')]);
cfg.paths.waveNcPath        = fullfile(scriptDir, '..', 'data', 'sea_state', 'AR_TS_MO_Surtseyjardufl.nc');
cfg.paths.emCalibrationJson = fullfile(scriptDir, '..', 'results', '00_model_calibration', '01_em_replay', 'em_replay_calibration.json');
cfg.paths.coupledSummaryJson = fullfile(scriptDir, '..', 'results', '00_model_calibration', '02_coupled_validation_final_cycle_resolved', 'coupled_validation_summary.json');
cfg.paths.pdeFieldDir       = fullfile(scriptDir, '..', 'data', 'pde_fields');
cfg.paths.pdeCacheFolder    = fullfile(cfg.paths.outputDir, 'pde_cache');

% ---- Sea-state QC and binning --------------------------------------
cfg.sea.acceptedQcFlags    = [1 2];
cfg.sea.HsRange_m          = [0.05 25];
cfg.sea.TzRange_s          = [2 25];
cfg.sea.HsBinEdges_m       = [0 0.5 1:1:16 20 25];
cfg.sea.TzBinEdges_s       = [2:1:16 18 20 25];
cfg.sea.nRepresentativeStates = 10;
cfg.sea.nTopFrequencyBins  = 5;
cfg.sea.nTopEnergyBins     = 5;
cfg.sea.nExtremeBins       = 3;
cfg.sea.minExtremeBinProbability = 0.001;
cfg.sea.operationalHsLimit_m = 4.0;  % >4 m Hs -> stress class

% ---- Wave synthesis -------------------------------------------------
cfg.wave.spectrumType   = "bretschneider";   % "bretschneider" or "jonswap"
cfg.wave.gammaJonswap   = 3.3;
cfg.wave.Tp_over_Tz     = 1.286;
cfg.wave.fMin_Hz        = 0.025;
cfg.wave.fMax_Hz        = 0.50;
cfg.wave.nFreq          = 900;
cfg.wave.baseMotionScale = 1.0;
cfg.wave.removeMean     = true;
cfg.wave.rescaleToHs    = true;

% ---- Buoy hydrodynamics (RAO model) --------------------------------
% Vertical surface-piercing cylinder, free heave only. The RAO depends on
% the buoy total mass (movingMass + buoyStructuralMass) and the diameter.
cfg.buoy.diameter_m              = 0.40;
cfg.buoy.addedMassCoeff_Ca       = 1.0;
cfg.buoy.zeta                    = 0.30;
cfg.buoy.water_density_kg_per_m3 = 1025;
cfg.buoy.g_m_per_s2              = 9.81;
cfg.buoy.rao_model               = "cylinder_2nd_order";  % main model
% Fallback to wave-follower for sensitivity scenarios when set explicitly.

% ---- Design / mass split -------------------------------------------
cfg.design.buoyStructuralMass_kg     = 20.0;   % M_buoy = movingMass + this
cfg.design.minStructuralReserve_kg   = 15.0;   % movingMass <= M_buoy - this
cfg.design.coilPitch_m               = 0.030;
cfg.design.coilActiveLength_m        = 0.027;
cfg.design.endMargin_m               = 0.05;
cfg.design.k3_N_per_m3               = 0.0;
cfg.design.foldCoilOffsetsForPeriodicPde = true;
cfg.design.prototypeNCoils           = 3;
cfg.design.prototypeCarriageLength_m = 0.14;
cfg.design.nonActiveStructureMargin_m = ...
    cfg.design.prototypeCarriageLength_m - ...
    (cfg.design.coilActiveLength_m + (cfg.design.prototypeNCoils - 1)*cfg.design.coilPitch_m);

cfg.coil.turnsPerCoil          = 800;
cfg.coil.coilID_mm             = 29.2;
cfg.coil.coilOD_mm             = 45.8;
cfg.coil.coilActiveLength_mm   = 27.0;
cfg.coil.coilRadialLayers      = 16;
cfg.coil.coilAxialTurnsPerLayer = 50;
cfg.coil.magneticPeriod_m      = 0.060;

% ---- Validated baseline (JSON files override these where possible) -
cfg.validated.Rcoil_per_branch_Ohm = 10.2;
cfg.validated.Rshunt_Ohm           = 0.2;
cfg.validated.RleadContact_Ohm     = 0.0;
cfg.validated.emScaleFactor        = 0.951718469606969;
cfg.validated.coilConnection_default = 'parallel_exact';
cfg.validated.pdeModelMode         = 'periodic_window';
cfg.validated.c_visc_Ns_per_m      = 3.40;
cfg.validated.Fc_N                 = 0.95;
cfg.validated.m_ref_kg             = 6.5;
cfg.validated.carriageLength_ref_m = 0.14;

% ---- Limits --------------------------------------------------------
cfg.limits.targetPower_W       = 10.0;
cfg.limits.maxCoilCurrent_A    = 5.0;
% Package limits: 1.0 m is the compact target, 3.0 m is the hard cap.
cfg.limits.packageLimits_m     = [1.00 1.25 1.50 1.80 2.00 2.25 2.50 2.75 3.00];
cfg.limits.referencePackage_m  = 1.80;   % retained for legacy comparison

% ---- Main design grid ---------------------------------------------
cfg.sweep.nCoilsGrid           = [3 6 9 12 15 18];
cfg.sweep.movingMassGrid_kg    = [25 30 35 40 50 60];
cfg.sweep.fnGrid_Hz            = [0.20 0.25 0.30 0.35 0.40 0.45 0.50 0.55 0.60 0.70];
cfg.sweep.RloadGrid_Ohm        = [3 5 7 9 12 16 21 28 38 50 70];

% ---- Five graded scenarios ----------------------------------------
cfg.scenarios = struct( ...
    'name',  {'baseline',          'improved_guidance', 'low_friction', 'em_sensitivity', 'aspirational'}, ...
    'FcMul', { 1.00,                0.50,                0.25,           0.50,             0.25}, ...
    'emMul', { 1.00,                1.00,                1.00,           1.25,             1.50});

% ---- Spectral screen settings -------------------------------------
cfg.screen.Kemf_ref_3coil_Vs_per_m = 14.34;
cfg.screen.qpp_from_qrms_factor    = 5.5;
% Package-class quotas. Compact classes (<=1.5 m) get protected slots so
% they are not crowded out by long-stroke high-power candidates.
cfg.screen.packageClassEdges_m = [0    1.00 1.25 1.50 1.80 2.00 2.25 2.50 2.75 3.00 inf];
cfg.screen.packageClassLabels  = ["pkg_le_1p00", "pkg_1p00_1p25", "pkg_1p25_1p50", ...
                                  "pkg_1p50_1p80", "pkg_1p80_2p00", "pkg_2p00_2p25", ...
                                  "pkg_2p25_2p50", "pkg_2p50_2p75", "pkg_2p75_3p00", ...
                                  "pkg_gt_3p00"];
cfg.screen.packageClassCounts  = [   6,           6,                 6, ...
                                     12,          10,                10, ...
                                     8,           8,                 6, ...
                                     2];
cfg.screen.keepTopUnconstrained = 4;  % a few global top references
cfg.screen.targetTotalCandidates = 80;

% ---- Operational nonlinear screen ---------------------------------
cfg.operational.dt_s         = 0.006;
cfg.operational.evalTime_s   = 192;
cfg.operational.warmupTime_s = 96;
cfg.operational.nSeeds       = 2;
cfg.operational.useLoadSearch = false;
cfg.operational.R_load_range_Ohm = cfg.sweep.RloadGrid_Ohm;

% ---- Final all-sea-state rerun ------------------------------------
cfg.final.runFinalRerun           = true;
cfg.final.nTopCandidates          = 50;
cfg.final.keepPerPackageClass     = 4;     % per-class cap on candidates kept
cfg.final.dt_s                    = 0.005;
cfg.final.evalTime_s              = 400;
cfg.final.warmupTime_s            = 200;
cfg.final.nSeeds                  = 5;
cfg.final.useLoadSearch           = false;
cfg.final.R_load_range_Ohm        = cfg.sweep.RloadGrid_Ohm;
cfg.final.nTopForSensitivities    = 8;

% ---- RAO sensitivity ----------------------------------------------
cfg.rao.runSensitivity = true;
cfg.rao.variants = struct( ...
    'label', {"wave_follower",      "rao_zeta_0p20",         "rao_zeta_0p30_main", "rao_zeta_0p40"}, ...
    'model', {"wave_follower",      "cylinder_2nd_order",    "cylinder_2nd_order", "cylinder_2nd_order"}, ...
    'zeta',  {NaN,                  0.20,                    0.30,                 0.40});
cfg.rao.nTopCandidates = 8;
cfg.rao.nSeeds         = 3;
cfg.rao.dt_s           = 0.005;
cfg.rao.evalTime_s     = 384;
cfg.rao.warmupTime_s   = 192;

% ---- k3 Duffing sensitivity ---------------------------------------
% k3 is set so that the cubic term equals the linear term at a chosen
% softening reference stroke q_ref. We pick q_ref relative to the
% candidate's expected free stroke (use cfg.k3sens.qRefRelative) and
% compute k3 = k_eff / q_ref^2 inside the stage.
cfg.k3sens.runSensitivity = true;
cfg.k3sens.nTopCandidates = 6;
cfg.k3sens.nSeeds         = 3;
cfg.k3sens.dt_s           = 0.005;
cfg.k3sens.evalTime_s     = 384;
cfg.k3sens.warmupTime_s   = 192;
cfg.k3sens.variants = struct( ...
    'label',          {"k3_off",       "k3_soft",  "k3_medium", "k3_hard"}, ...
    'qRef_m',         { Inf,            1.20,       0.90,        0.70}, ...
    'cubicMultiplier',{ 0.0,            1.0,        1.0,         1.0});

% ---- Bumper soft-stop diagnostic ----------------------------------
% Bumpers are OFF by default. Diagnostic stage replaces them with a
% piecewise polynomial soft stop:
%   F_stop = k_stop * max(0, |q| - q_stop)^n * sign(q)
% Damping in the contact region is c_stop_Ns_per_m * qdot when |q|>q_stop.
cfg.bumper.runDiagnostic = true;
cfg.bumper.nTopCandidates = 5;
cfg.bumper.nSeeds        = 3;
cfg.bumper.dt_s          = 0.004;   % tighter timestep for contact
cfg.bumper.evalTime_s    = 384;
cfg.bumper.warmupTime_s  = 192;
cfg.bumper.variants = struct( ...
    'label',           {"bumper_off",  "bumper_soft", "bumper_medium", "bumper_hard"}, ...
    'qStop_m',         { Inf,           0.70,         0.70,            0.70}, ...
    'kStop_N_per_m',   { 0.0,           5000,         15000,           40000}, ...
    'nStopExponent',   { 2.0,           2.0,          2.0,             2.0}, ...
    'cStop_Ns_per_m',  { 0.0,           50,           150,             400});

% ---- Stress check (extreme sea states) ----------------------------
cfg.stress.runCheck       = true;
cfg.stress.nTopCandidates = 8;
cfg.stress.dt_s           = 0.006;
cfg.stress.evalTime_s     = 192;
cfg.stress.warmupTime_s   = 96;
cfg.stress.nSeeds         = 2;
cfg.stress.useLoadSearch  = false;
cfg.stress.R_load_range_Ohm = cfg.sweep.RloadGrid_Ohm;

% ---- Regression check (v6 sim with stops OFF vs original sim) -----
cfg.regression.runCheck   = true;
cfg.regression.tolerance  = 1e-9;  % regression tolerance when stops are off
cfg.regression.nTestCases = 3;

% ---- Execution ----------------------------------------------------
cfg.execution.useParallel       = true;
cfg.execution.numWorkers        = 8;
cfg.execution.prebuildPdeCaches = true;
cfg.execution.randomBaseSeed    = 47281;
cfg.execution.figureDPI         = 200;
cfg.execution.simulator_v6      = 'simulate_scaled_harvester_v6';
cfg.execution.simulator_orig    = 'simulate_scaled_harvester';

end % default_config_v6


function cfg = inherit_validated_parameters(cfg, emCalib, cvCalib)
cfg.validated.Rcoil_per_branch_Ohm = getfield_default(emCalib, 'Rcoil_per_branch_Ohm', cfg.validated.Rcoil_per_branch_Ohm);
cfg.validated.Rshunt_Ohm           = getfield_default(emCalib, 'Rshunt_Ohm',           cfg.validated.Rshunt_Ohm);
cfg.validated.RleadContact_Ohm     = getfield_default(emCalib, 'RleadContact_Ohm',     cfg.validated.RleadContact_Ohm);
cfg.validated.emScaleFactor        = getfield_default(emCalib, 'emScaleFactor',        cfg.validated.emScaleFactor);
if isfield(emCalib, 'coilConnection') && ~isempty(emCalib.coilConnection)
    cfg.validated.coilConnection_default = char(emCalib.coilConnection);
end
if isfield(emCalib, 'pdeModelMode') && ~isempty(emCalib.pdeModelMode)
    cfg.validated.pdeModelMode = char(emCalib.pdeModelMode);
end
cfg.validated.c_visc_Ns_per_m = getfield_default(cvCalib, 'c_visc_Ns_per_m', cfg.validated.c_visc_Ns_per_m);
cfg.validated.Fc_N            = getfield_default(cvCalib, 'Fc_N',            cfg.validated.Fc_N);
cfg.validated.m_ref_kg        = getfield_default(cvCalib, 'm_kg',            cfg.validated.m_ref_kg);
end


%% ===================================================================== %%
%%                       SEA-STATE PROCESSING                            %%
%% ===================================================================== %%
function T = read_surtseyjardufl_nc(cfg)
Hs = squeeze(double(ncread(cfg.paths.waveNcPath, 'VAVH')));
Tz = squeeze(double(ncread(cfg.paths.waveNcPath, 'VTZA')));
timeDays = squeeze(double(ncread(cfg.paths.waveNcPath, 'TIME')));

Hs = replace_fill_values(cfg.paths.waveNcPath, 'VAVH', Hs);
Tz = replace_fill_values(cfg.paths.waveNcPath, 'VTZA', Tz);

qcOK = true(size(Hs));
try
    HsQC = squeeze(double(ncread(cfg.paths.waveNcPath, 'VAVH_QC')));
    TzQC = squeeze(double(ncread(cfg.paths.waveNcPath, 'VTZA_QC')));
    qcOK = ismember(HsQC, cfg.sea.acceptedQcFlags) & ismember(TzQC, cfg.sea.acceptedQcFlags);
catch
end

valid = qcOK & isfinite(Hs) & isfinite(Tz) & ...
    Hs >= cfg.sea.HsRange_m(1) & Hs <= cfg.sea.HsRange_m(2) & ...
    Tz >= cfg.sea.TzRange_s(1) & Tz <= cfg.sea.TzRange_s(2);

if nnz(valid) < 100
    valid = isfinite(Hs) & isfinite(Tz) & ...
        Hs >= cfg.sea.HsRange_m(1) & Hs <= cfg.sea.HsRange_m(2) & ...
        Tz >= cfg.sea.TzRange_s(1) & Tz <= cfg.sea.TzRange_s(2);
end

% Force column shape on every output. Some NetCDF files return TIME as a
% row vector while VAVH/VTZA come back as column vectors after squeeze;
% mixing the two breaks the table constructor below.
Hs       = Hs(valid);       Hs       = Hs(:);
Tz       = Tz(valid);       Tz       = Tz(:);
timeDays = timeDays(valid); timeDays = timeDays(:);

timeUTC  = datetime(1950,1,1,0,0,0,'TimeZone','UTC') + days(timeDays);
timeUTC  = timeUTC(:);
monthNum = month(timeUTC); monthNum = monthNum(:);
season   = strings(numel(Hs), 1);
season(ismember(monthNum, [12 1 2])) = "winter";
season(ismember(monthNum, [3 4 5]))  = "spring";
season(ismember(monthNum, [6 7 8]))  = "summer";
season(ismember(monthNum, [9 10 11])) = "autumn";

T = table(Hs(:), Tz(:), timeUTC(:), season(:), ...
    'VariableNames', {'Hs_m','Tz_s','time_utc','season'});
end


function x = replace_fill_values(ncPath, varName, x)
try
    info = ncinfo(ncPath, varName);
    for k = 1:numel(info.Attributes)
        a = info.Attributes(k);
        if any(strcmpi(a.Name, {'_FillValue','missing_value'}))
            fv = double(a.Value);
            if isfinite(fv)
                x(abs(x - fv) < eps(max(abs(fv),1))) = NaN;
            end
        end
    end
catch
end
end


function [binT, repT] = build_representative_sea_states(cfg, seaRaw)
edgesHs = cfg.sea.HsBinEdges_m;
edgesTz = cfg.sea.TzBinEdges_s;
[Hi, ~] = histc(seaRaw.Hs_m, edgesHs); %#ok<HISTC>
[Ti, ~] = histc(seaRaw.Tz_s, edgesTz); %#ok<HISTC>
iH = max(1, min(numel(edgesHs)-1, discretize(seaRaw.Hs_m, edgesHs)));
iT = max(1, min(numel(edgesTz)-1, discretize(seaRaw.Tz_s, edgesTz)));

% Build bins
nH = numel(edgesHs) - 1;
nT = numel(edgesTz) - 1;
binMatrix = zeros(nH, nT);
HsSum = zeros(nH, nT);
TzSum = zeros(nH, nT);
for i = 1:numel(iH)
    if ~isfinite(iH(i)) || ~isfinite(iT(i)); continue; end
    binMatrix(iH(i), iT(i)) = binMatrix(iH(i), iT(i)) + 1;
    HsSum(iH(i), iT(i)) = HsSum(iH(i), iT(i)) + seaRaw.Hs_m(i);
    TzSum(iH(i), iT(i)) = TzSum(iH(i), iT(i)) + seaRaw.Tz_s(i);
end
totalN = sum(binMatrix(:));

binRows = {};
for h = 1:nH
    for t = 1:nT
        n = binMatrix(h, t);
        if n == 0; continue; end
        binRows{end+1,1} = struct( ...
            'Hs_bin_lo', edgesHs(h), 'Hs_bin_hi', edgesHs(h+1), ...
            'Tz_bin_lo', edgesTz(t), 'Tz_bin_hi', edgesTz(t+1), ...
            'Hs_mean_m', HsSum(h,t)/n, 'Tz_mean_s', TzSum(h,t)/n, ...
            'count', n, 'probability', n/totalN); %#ok<AGROW>
    end
end
binT = struct2table(vertcat(binRows{:}));
binT = sortrows(binT, 'probability', 'descend');

% Select representative sea states: top by occurrence + extra extreme bins
nRep = cfg.sea.nRepresentativeStates;
nFreq = cfg.sea.nTopFrequencyBins;
nExt  = cfg.sea.nExtremeBins;

byFreq = binT(1:min(nFreq, height(binT)), :);
byEnergy = sortrows(binT, ...
    {'Hs_mean_m'}, 'descend');
% Take top energy bins not already in byFreq
selectedRows = byFreq;
nNeed = nRep - nFreq;
i = 1;
while height(selectedRows) < nRep && i <= height(binT)
    cand = binT(i, :);
    inSelected = any(abs(selectedRows.Hs_mean_m - cand.Hs_mean_m) < 1e-9 & ...
                     abs(selectedRows.Tz_mean_s - cand.Tz_mean_s) < 1e-9);
    if ~inSelected && cand.probability > cfg.sea.minExtremeBinProbability
        if (height(selectedRows) - nFreq) < nExt && cand.Hs_mean_m > 4.0
            selectedRows = [selectedRows; cand]; %#ok<AGROW>
        elseif height(selectedRows) >= (nFreq + nExt)
            selectedRows = [selectedRows; cand]; %#ok<AGROW>
        end
    end
    i = i + 1;
end
% If still under target, add by probability
i = 1;
while height(selectedRows) < nRep && i <= height(binT)
    cand = binT(i, :);
    inSelected = any(abs(selectedRows.Hs_mean_m - cand.Hs_mean_m) < 1e-9 & ...
                     abs(selectedRows.Tz_mean_s - cand.Tz_mean_s) < 1e-9);
    if ~inSelected
        selectedRows = [selectedRows; cand]; %#ok<AGROW>
    end
    i = i + 1;
end
selectedRows = sortrows(selectedRows, 'Hs_mean_m', 'ascend');

% Rep_weight = probability normalized over the chosen set
w = selectedRows.probability;
w = w ./ sum(w);

ids = strings(height(selectedRows),1);
classCol = strings(height(selectedRows),1);
for i = 1:height(selectedRows)
    ids(i) = sprintf('SS%02d', i);
    if selectedRows.Hs_mean_m(i) <= cfg.sea.operationalHsLimit_m
        classCol(i) = "operational";
    else
        classCol(i) = "stress";
    end
end

repT = table(ids, selectedRows.Hs_mean_m, selectedRows.Tz_mean_s, ...
    cfg.wave.Tp_over_Tz .* selectedRows.Tz_mean_s, ...
    selectedRows.probability, w, classCol, ...
    'VariableNames', {'sea_state_id','Hs_m','Tz_s','Tp_s','original_probability','rep_weight','class'});
end


%% ===================================================================== %%
%%                       BUOY HEAVE RAO MODEL                            %%
%% ===================================================================== %%
function rao = buoy_heave_rao(cfg, f, M_buoy_total_kg, raoModel, zetaOverride)
% Vertical surface-piercing cylinder, free heave. Returns the complex RAO
% from wave-surface elevation eta to buoy heave y_buoy, plus its scalar
% characteristics. M_buoy_total_kg = movingMass + buoyStructuralMass.

if nargin < 4 || isempty(raoModel); raoModel = cfg.buoy.rao_model; end
if nargin < 5 || isempty(zetaOverride); zeta = cfg.buoy.zeta; else; zeta = zetaOverride; end

D = cfg.buoy.diameter_m;
A_wp = pi * (D/2)^2;
rho_w = cfg.buoy.water_density_kg_per_m3;
g = cfg.buoy.g_m_per_s2;
k_h = rho_w * g * A_wp;                               % hydrostatic stiffness
draft = M_buoy_total_kg / (rho_w * A_wp);
m_added = cfg.buoy.addedMassCoeff_Ca * rho_w * A_wp * draft;
M_eff = M_buoy_total_kg + m_added;
w_n = sqrt(k_h / max(M_eff, eps));
fn = w_n / (2*pi);
B = 2 * zeta * sqrt(k_h * M_eff);

f = f(:);
w = 2*pi*f;

if string(raoModel) == "wave_follower"
    H = ones(size(w));
else
    % Standard 2nd-order RAO from eta to y_buoy
    H = k_h ./ (k_h - w.^2 .* M_eff + 1i*w*B);
    H(~isfinite(H)) = 0;
end

rao = struct();
rao.model    = string(raoModel);
rao.f_Hz     = f;
rao.H        = H;
rao.H_abs    = abs(H);
rao.fn_Hz    = fn;
rao.zeta     = zeta;
rao.M_buoy_kg = M_buoy_total_kg;
rao.M_added_kg = m_added;
rao.draft_m  = draft;
rao.D_buoy_m = D;
rao.k_hydrostatic_N_per_m = k_h;
end


%% ===================================================================== %%
%%                       SPECTRAL SCREEN (with RAO)                      %%
%% ===================================================================== %%
function T = run_spectral_screen_v6(cfg, seaStatesOper)
% Cheap linear-spectral screening across the full design grid, with the
% buoy heave RAO applied per (M_buoy) value.

f = linspace(cfg.wave.fMin_Hz, cfg.wave.fMax_Hz, cfg.wave.nFreq).';
w = 2*pi*f;
df = mean(diff(f));

% Precompute Seta for each operational sea state
nSea = height(seaStatesOper);
Seta = zeros(numel(f), nSea);
for iSea = 1:nSea
    Tp = cfg.wave.Tp_over_Tz * seaStatesOper.Tz_s(iSea);
    Si = wave_spectrum_density(cfg, f, seaStatesOper.Hs_m(iSea), Tp);
    Si = rescale_spectrum_to_Hs(f, Si, seaStatesOper.Hs_m(iSea));
    Seta(:, iSea) = Si;
end
seaWeights = seaStatesOper.rep_weight;
seaTz = seaStatesOper.Tz_s;

nC = numel(cfg.sweep.nCoilsGrid);
nM = numel(cfg.sweep.movingMassGrid_kg);
nF = numel(cfg.sweep.fnGrid_Hz);
nS = numel(cfg.scenarios);
nR = numel(cfg.sweep.RloadGrid_Ohm);
nTotal = nC * nM * nF * nS * nR;

rows = cell(nTotal, 1);
idx = 0;

% Cache RAO and Sbase per (M_buoy) since RAO depends on it
movingMassList = cfg.sweep.movingMassGrid_kg;
SbaseCache = cell(nM, 1);
raoCache = cell(nM, 1);
for iM = 1:nM
    M_buoy = movingMassList(iM) + cfg.design.buoyStructuralMass_kg;
    rao = buoy_heave_rao(cfg, f, M_buoy);
    raoCache{iM} = rao;
    Sb = zeros(numel(f), nSea);
    for iSea = 1:nSea
        Sb(:, iSea) = (rao.H_abs.^2) * (cfg.wave.baseMotionScale^2) .* Seta(:, iSea);
    end
    SbaseCache{iM} = Sb;
end

for iC = 1:nC
    nCoils = cfg.sweep.nCoilsGrid(iC);
    carriageLength_m = carriage_length_from_ncoils(cfg, nCoils);
    nScale = double(nCoils) / cfg.design.prototypeNCoils;

    for iM = 1:nM
        movingMass = movingMassList(iM);
        M_buoy = movingMass + cfg.design.buoyStructuralMass_kg;
        Sb = SbaseCache{iM};
        rao = raoCache{iM};

        for iF = 1:nF
            fn = cfg.sweep.fnGrid_Hz(iF);
            k_eff = movingMass * (2*pi*fn)^2;

            for iS = 1:nS
                sc = cfg.scenarios(iS);
                Kemf = cfg.screen.Kemf_ref_3coil_Vs_per_m * nScale * sc.emMul;
                Rcoil_eff = cfg.validated.Rcoil_per_branch_Ohm / max(nScale, eps);

                for iR = 1:nR
                    Rload = cfg.sweep.RloadGrid_Ohm(iR);
                    Rseries = Rload + cfg.validated.Rshunt_Ohm + cfg.validated.RleadContact_Ohm + Rcoil_eff;
                    c_em_total = Kemf^2 / max(Rseries, 1e-9);
                    load_fraction = Rload / max(Rseries, 1e-9);
                    c_em_load = c_em_total * load_fraction;

                    Psum = 0; qppMax = 0; vrmsW = 0;
                    for iSea = 1:nSea
                        Sbase = Sb(:, iSea);
                        % Pass 1 without Coulomb-equivalent
                        c0 = cfg.validated.c_visc_Ns_per_m + c_em_total;
                        Hq0 = (movingMass .* w.^2) ./ (k_eff - movingMass.*w.^2 + 1i*c0.*w);
                        qRms0 = sqrt(max(trapz(f, abs(Hq0).^2 .* Sbase), 0));
                        Xamp = max(cfg.screen.qpp_from_qrms_factor * qRms0 * 0.5, 1e-4);
                        omegaRef = 2*pi / max(seaTz(iSea), 1e-6);
                        cCoul = 4*(cfg.validated.Fc_N * sc.FcMul) / (pi * omegaRef * Xamp);
                        % Pass 2 with rough Coulomb-equivalent
                        c = cfg.validated.c_visc_Ns_per_m + c_em_total + cCoul;
                        Hq = (movingMass .* w.^2) ./ (k_eff - movingMass.*w.^2 + 1i*c.*w);
                        vRms = sqrt(max(trapz(f, w.^2 .* abs(Hq).^2 .* Sbase), 0));
                        qRms = sqrt(max(trapz(f, abs(Hq).^2 .* Sbase), 0));
                        qpp = cfg.screen.qpp_from_qrms_factor * qRms;
                        P = c_em_load * vRms^2;
                        Psum = Psum + seaWeights(iSea) * P;
                        vrmsW = vrmsW + seaWeights(iSea) * vRms;
                        qppMax = max(qppMax, qpp);
                    end

                    idx = idx + 1;
                    row = struct();
                    row.spectral_index = idx;
                    row.scenario = string(sc.name);
                    row.nCoils = double(nCoils);
                    row.movingMass_kg = double(movingMass);
                    row.totalBuoyMass_kg = double(M_buoy);
                    row.movingMassFraction = double(movingMass / M_buoy);
                    row.buoyDiameter_m = double(cfg.buoy.diameter_m);
                    row.rao_model = string(rao.model);
                    row.rao_fn_Hz = double(rao.fn_Hz);
                    row.rao_zeta = double(rao.zeta);
                    row.fn_target_Hz = double(fn);
                    row.FcMul = double(sc.FcMul);
                    row.emMul = double(sc.emMul);
                    row.R_load_est_Ohm = double(Rload);
                    row.ocean_weighted_power_est_W = Psum;
                    row.weighted_vrel_rms_est_mps = vrmsW;
                    row.max_qpp_est_m = qppMax;
                    row.carriageLength_m = carriageLength_m;
                    row.Lrod_required_est_m = carriageLength_m + qppMax + 2*cfg.design.endMargin_m;
                    rows{idx} = row;
                end
            end
        end
    end
end

rows = rows(1:idx);
T = struct2table(vertcat(rows{:}));
end


function Tbest = select_best_spectral_loads(Tspec)
keys = compose('%s_N%d_M%.6g_FN%.6g_Fc%.6g_EM%.6g', string(Tspec.scenario), ...
    Tspec.nCoils, Tspec.movingMass_kg, Tspec.fn_target_Hz, Tspec.FcMul, Tspec.emMul);
[G, ~] = findgroups(keys);
rows = cell(max(G),1);
for g = 1:max(G)
    idx = find(G == g);
    [~, imax] = max(Tspec.ocean_weighted_power_est_W(idx));
    rows{g} = Tspec(idx(imax), :);
end
Tbest = vertcat(rows{:});
Tbest = sortrows(Tbest, 'ocean_weighted_power_est_W', 'descend');
end


function Tcand = build_candidates_by_package_class(cfg, TspecBest)
% Quota-based shortlist by required package length. Compact classes are
% PROTECTED with guaranteed slots even if their power is lower than
% longer-stroke candidates.

T = TspecBest;
edges = cfg.screen.packageClassEdges_m;
counts = cfg.screen.packageClassCounts;
labels = cfg.screen.packageClassLabels;
nClasses = numel(counts);

rows = {};
for ib = 1:nClasses
    lo = edges(ib);
    hi = edges(ib+1);
    if ib == 1
        mask = T.Lrod_required_est_m <= hi;
    else
        mask = T.Lrod_required_est_m > lo & T.Lrod_required_est_m <= hi;
    end
    Tb = sortrows(T(mask, :), 'ocean_weighted_power_est_W', 'descend');
    nKeep = min(counts(ib), height(Tb));
    if nKeep == 0; continue; end
    for i = 1:nKeep
        rows{end+1,1} = candidate_row_from_spectral(cfg, Tb(i,:), ...
            "spectral_class", labels(ib)); %#ok<AGROW>
    end
end

% A few global-top references regardless of package class
Tu = sortrows(T, 'ocean_weighted_power_est_W', 'descend');
nU = min(cfg.screen.keepTopUnconstrained, height(Tu));
for i = 1:nU
    rows{end+1,1} = candidate_row_from_spectral(cfg, Tu(i,:), ...
        "spectral_global_top", "global_top"); %#ok<AGROW>
end

if isempty(rows)
    Tcand = empty_candidate_table();
    return;
end
Tcand = struct2table(vertcat(rows{:}));
Tcand = dedupe_candidate_table(Tcand);
Tcand = sortrows(Tcand, 'screen_power_est_W', 'descend');
Tcand.candidateID = string(arrayfun(@(i) sprintf('OC%04d', i), ...
    (1:height(Tcand)).', 'UniformOutput', false));
end


function row = candidate_row_from_spectral(cfg, Trow, sourceLabel, classLabel)
row = struct();
row.candidateID = "";
row.source = string(sourceLabel);
row.screen_class = string(classLabel);
row.scenario = string(Trow.scenario);
row.nCoils = double(Trow.nCoils);
row.movingMass_kg = double(Trow.movingMass_kg);
row.totalBuoyMass_kg = double(Trow.totalBuoyMass_kg);
row.movingMassFraction = double(Trow.movingMassFraction);
row.buoyDiameter_m = double(Trow.buoyDiameter_m);
row.rao_model = string(Trow.rao_model);
row.rao_fn_Hz = double(Trow.rao_fn_Hz);
row.rao_zeta = double(Trow.rao_zeta);
row.fn_target_Hz = double(Trow.fn_target_Hz);
row.carriageLength_m = double(Trow.carriageLength_m);
row.FcMul = double(Trow.FcMul);
row.emMul = double(Trow.emMul);
row.c_visc_Ns_per_m = cfg.validated.c_visc_Ns_per_m;
row.Fc_N = cfg.validated.Fc_N * row.FcMul;
row.R_load_hint_Ohm = double(Trow.R_load_est_Ohm);
row.k3_N_per_m3 = 0.0;
row.k_stop_N_per_m = 0.0;
row.q_stop_m = 0.0;
row.n_stop_exponent = 2.0;
row.c_stop_Ns_per_m = 0.0;
row.variant_label = "free_stroke";
row.screen_power_est_W = double(Trow.ocean_weighted_power_est_W);
row.screen_Lrod_required_est_m = double(Trow.Lrod_required_est_m);
end


function T = dedupe_candidate_table(T)
if isempty(T); return; end
key = compose('N%d_Mm%.3f_Mb%.3f_FN%.5f_Fc%.4f_EM%.4f_R%.3f', ...
    T.nCoils, T.movingMass_kg, T.totalBuoyMass_kg, T.fn_target_Hz, ...
    T.FcMul, T.emMul, T.R_load_hint_Ohm);
[~, ia] = unique(key, 'stable');
T = T(ia, :);
end


function T = empty_candidate_table()
T = table();
T.candidateID = string.empty(0,1);
T.source = string.empty(0,1);
T.screen_class = string.empty(0,1);
T.scenario = string.empty(0,1);
T.nCoils = zeros(0,1);
T.movingMass_kg = zeros(0,1);
T.totalBuoyMass_kg = zeros(0,1);
T.movingMassFraction = zeros(0,1);
T.buoyDiameter_m = zeros(0,1);
T.rao_model = string.empty(0,1);
T.rao_fn_Hz = zeros(0,1);
T.rao_zeta = zeros(0,1);
T.fn_target_Hz = zeros(0,1);
T.carriageLength_m = zeros(0,1);
T.FcMul = zeros(0,1);
T.emMul = zeros(0,1);
T.c_visc_Ns_per_m = zeros(0,1);
T.Fc_N = zeros(0,1);
T.R_load_hint_Ohm = zeros(0,1);
T.k3_N_per_m3 = zeros(0,1);
T.k_stop_N_per_m = zeros(0,1);
T.q_stop_m = zeros(0,1);
T.n_stop_exponent = zeros(0,1);
T.c_stop_Ns_per_m = zeros(0,1);
T.variant_label = string.empty(0,1);
T.screen_power_est_W = zeros(0,1);
T.screen_Lrod_required_est_m = zeros(0,1);
end


function Tsum = summarize_candidates_by_class(Tcand)
if isempty(Tcand)
    Tsum = table(); return;
end
classes = unique(Tcand.screen_class, 'stable');
rows = cell(numel(classes), 1);
for i = 1:numel(classes)
    mask = Tcand.screen_class == classes(i);
    rows{i} = struct( ...
        'screen_class', classes(i), ...
        'n_candidates', sum(mask), ...
        'best_screen_power_W', max(Tcand.screen_power_est_W(mask), [], 'omitnan'), ...
        'min_screen_Lrod_required_m', min(Tcand.screen_Lrod_required_est_m(mask), [], 'omitnan'), ...
        'max_screen_Lrod_required_m', max(Tcand.screen_Lrod_required_est_m(mask), [], 'omitnan'));
end
Tsum = struct2table(vertcat(rows{:}));
end


%% ===================================================================== %%
%%                       NONLINEAR TIME-DOMAIN STAGE                     %%
%% ===================================================================== %%
function Tout = run_nonlinear_stage(cfg, Tcand, seaStates, stageName)
if isempty(Tcand)
    Tout = table();
    return;
end

stage = get_stage_cfg(cfg, stageName);
nSeeds = stage.nSeeds;
% Build wave cache for THIS stage (depends on RAO/buoy mass per candidate
% group, but we cache by sea state x seed x rao_signature).
% For efficiency, candidates that share the same M_buoy and RAO settings
% share the same wave cache. We build per-group caches lazily below.

allRows = {};
prevWaveKey = "";
waveCache = [];
for iCand = 1:height(Tcand)
    cand = table2struct(Tcand(iCand,:));
    candTic = tic;
    log_msg(cfg, sprintf('%s candidate %d/%d: %s | %s | N=%d, mC=%.0f, mB=%.0f, fn=%.2f, R=%.1f, variant=%s', ...
        upper(stageName), iCand, height(Tcand), char(cand.candidateID), char(cand.scenario), ...
        cand.nCoils, cand.movingMass_kg, cand.totalBuoyMass_kg, cand.fn_target_Hz, ...
        cand.R_load_hint_Ohm, char(cand.variant_label)), true);

    % Determine RAO settings for THIS candidate
    [raoModel, zetaUse] = resolve_rao_for_candidate(cfg, cand);
    waveKey = sprintf('%s|%.4f|%.4f|%.2f|%s', char(raoModel), zetaUse, ...
        cand.totalBuoyMass_kg, cand.buoyDiameter_m, stageName);
    if string(waveKey) ~= string(prevWaveKey)
        waveCache = build_wave_cache(cfg, seaStates, stage, nSeeds, ...
            stageName, raoModel, zetaUse, cand.totalBuoyMass_kg);
        prevWaveKey = waveKey;
    end

    nSea = height(seaStates);
    nCases = nSea * nSeeds;
    rows = cell(nCases, 1);
    caseList = zeros(nCases, 2);
    k = 0;
    for iSea = 1:nSea
        for iSeed = 1:nSeeds
            k = k + 1;
            caseList(k,:) = [iSea, iSeed];
        end
    end

    usePool = cfg.execution.useParallel && parallel_available();
    if usePool
        ensure_parallel_pool(cfg);
        parfor ii = 1:nCases
            iSea = caseList(ii,1);
            iSeed = caseList(ii,2);
            rows{ii} = run_one_ocean_nonlinear_case(cfg, cand, ...
                seaStates(iSea,:), iSea, iSeed, nSeeds, stageName, ...
                waveCache{iSea, iSeed});
        end
    else
        for ii = 1:nCases
            iSea = caseList(ii,1);
            iSeed = caseList(ii,2);
            rows{ii} = run_one_ocean_nonlinear_case(cfg, cand, ...
                seaStates(iSea,:), iSea, iSeed, nSeeds, stageName, ...
                waveCache{iSea, iSeed});
        end
    end

    Tc = struct2table(vertcat(rows{:}));
    allRows{end+1,1} = Tc; %#ok<AGROW>
    bestP = max(Tc.Pavail_mean_W, [], 'omitnan');
    log_msg(cfg, sprintf('  Finished %s in %s. Rows=%d, best single-state P=%.3f W', ...
        char(cand.candidateID), format_duration(toc(candTic)), height(Tc), bestP), true);
end

Tout = vertcat_tables(allRows);
end


function [raoModel, zetaUse] = resolve_rao_for_candidate(cfg, cand)
% Candidates carry the rao_model and rao_zeta they were configured with.
% Sensitivity stages set these explicitly via variant_label.
if isfield(cand, 'rao_model') && ~isempty(string(cand.rao_model)) && ...
        string(cand.rao_model) ~= ""
    raoModel = string(cand.rao_model);
else
    raoModel = string(cfg.buoy.rao_model);
end
if isfield(cand, 'rao_zeta') && isfinite(cand.rao_zeta) && cand.rao_zeta > 0
    zetaUse = double(cand.rao_zeta);
else
    zetaUse = double(cfg.buoy.zeta);
end
end


function waveCache = build_wave_cache(cfg, seaStates, stage, nSeeds, stageName, raoModel, zetaUse, M_buoy_total_kg)
nSea = height(seaStates);
waveCache = cell(nSea, nSeeds);
for iSea = 1:nSea
    for iSeed = 1:nSeeds
        seed = cfg.execution.randomBaseSeed + stage_seed_offset(stageName) ...
            + 100000*iSea + 1000*iSeed;
        [t, y] = synthesize_irregular_base_motion_v6(cfg, ...
            seaStates.Hs_m(iSea), seaStates.Tz_s(iSea), ...
            stage.warmupTime_s, stage.evalTime_s, stage.dt_s, seed, ...
            raoModel, zetaUse, M_buoy_total_kg);
        waveCache{iSea, iSeed} = struct('t_s', t, 'y_m', y, 'seed', seed);
    end
end
end


function [t, y] = synthesize_irregular_base_motion_v6(cfg, Hs, Tz, warmupTime_s, evalTime_s, dt_s, seed, raoModel, zetaUse, M_buoy_total_kg)
rng(double(seed), 'twister');
t = (-warmupTime_s : dt_s : evalTime_s).';
f = linspace(cfg.wave.fMin_Hz, cfg.wave.fMax_Hz, cfg.wave.nFreq).';
Tp = cfg.wave.Tp_over_Tz * Tz;
Seta = wave_spectrum_density(cfg, f, Hs, Tp);
Seta = rescale_spectrum_to_Hs(f, Seta, Hs);

% Apply RAO
rao = buoy_heave_rao(cfg, f, M_buoy_total_kg, raoModel, zetaUse);
Sbase = (rao.H_abs.^2) * (cfg.wave.baseMotionScale^2) .* Seta;
% Random-phase realisation. We also need to preserve the phase shift from
% the RAO so y_buoy is causal; for a 2nd-order RAO the phase is
% frequency-dependent. Apply phase angle from H.
phase_eta = 2*pi*rand(size(f));
phase_H = angle(rao.H);
amp = sqrt(2*Sbase*mean(diff(f)));
y = zeros(size(t));
for k = 1:numel(f)
    y = y + amp(k) .* cos(2*pi*f(k).*t + phase_eta(k) + phase_H(k));
end
if cfg.wave.removeMean
    y = y - mean(y, 'omitnan');
end
if cfg.wave.rescaleToHs
    sig = std(y(t >= 0), 'omitnan');
    targetSig = sqrt(max(trapz(f, Sbase), 0));
    if isfinite(sig) && sig > 0 && isfinite(targetSig) && targetSig > 0
        y = y .* (targetSig / sig);
    end
end
end


function row = run_one_ocean_nonlinear_case(cfg, cand, seaStateRow, iSea, iSeed, nSeeds, stageName, waveRecord)
try
    stage = get_stage_cfg(cfg, stageName);
    seed = waveRecord.seed;
    t = waveRecord.t_s;
    y = waveRecord.y_m;

    design = make_design_from_candidate(cfg, cand);
    excitation = struct();
    excitation.mode = 'timeseries';
    excitation.t_s = t;
    excitation.y_m = y;
    excitation.period_s = stage.evalTime_s;
    excitation.R_load_search = stage.useLoadSearch;
    excitation.R_load_range_Ohm = stage.R_load_range_Ohm;
    if stage.useLoadSearch
        excitation.R_load_Ohm = stage.R_load_range_Ohm(round(numel(stage.R_load_range_Ohm)/2));
    else
        excitation.R_load_Ohm = cand.R_load_hint_Ohm;
    end

    opt = make_opt_v6(cfg, design, cand.emMul, stage);
    r = feval(cfg.execution.simulator_v6, design, excitation, opt);
    row = result_row_from_sim(cfg, r, cand, seaStateRow, iSea, iSeed, nSeeds, stageName, seed);
catch ME
    row = failed_result_row(cfg, cand, seaStateRow, iSea, iSeed, nSeeds, stageName, ME.message);
end
end


function design = make_design_from_candidate(cfg, cand)
design = struct();
design.nCoils = double(cand.nCoils);
design.fn_target_Hz = double(cand.fn_target_Hz);
design.m_kg = double(cand.movingMass_kg);
design.carriageLength_m = double(cand.carriageLength_m);
design.endMargin_m = cfg.design.endMargin_m;
design.k3_N_per_m3 = double(getfield_default(cand, 'k3_N_per_m3', 0.0));
design.c_visc_Ns_per_m = double(cand.c_visc_Ns_per_m);
design.Fc_N = double(cand.Fc_N);
design.Fc_scaling_rule = 'none';
% Soft-stop bumper parameters (v6 additions). Default to OFF.
design.k_stop_N_per_m  = double(getfield_default(cand, 'k_stop_N_per_m',  0.0));
design.q_stop_m        = double(getfield_default(cand, 'q_stop_m',        0.0));
design.n_stop_exponent = double(getfield_default(cand, 'n_stop_exponent', 2.0));
design.c_stop_Ns_per_m = double(getfield_default(cand, 'c_stop_Ns_per_m', 0.0));

design.turnsPerCoil = cfg.coil.turnsPerCoil;
design.coilID_mm = cfg.coil.coilID_mm;
design.coilOD_mm = cfg.coil.coilOD_mm;
design.coilActiveLength_mm = cfg.coil.coilActiveLength_mm;
design.coilRadialLayers = cfg.coil.coilRadialLayers;
design.coilAxialTurnsPerLayer = cfg.coil.coilAxialTurnsPerLayer;
design.magneticPeriod_m = cfg.coil.magneticPeriod_m;
design.coilPitch_m = cfg.design.coilPitch_m;

offsetsUnfolded_m = make_coil_offsets(design.nCoils, cfg.design.coilPitch_m);
design.coilCenterOffsets_unfolded_m = offsetsUnfolded_m;
design.coilCenterOffsets_m = offsetsUnfolded_m;
if cfg.design.foldCoilOffsetsForPeriodicPde && strcmpi(cfg.validated.pdeModelMode, 'periodic_window')
    design.coilCenterOffsets_m = fold_offsets_to_period(offsetsUnfolded_m, cfg.coil.magneticPeriod_m);
end
design.coilPolarity = make_alternating_polarity(design.nCoils);
end


function opt = make_opt_v6(cfg, design, emMul, stage)
opt = struct();
opt.dt_s = stage.dt_s;
opt.nWarmupPeriods = stage.warmupTime_s / stage.evalTime_s;
opt.nSimPeriods = 1;
opt.vSmooth_mps = 0.004;

opt.coilConnection = char(cfg.validated.coilConnection_default);
opt.pdeModelMode = char(cfg.validated.pdeModelMode);
opt.Rcoil_per_branch_Ohm = cfg.validated.Rcoil_per_branch_Ohm;
opt.Rshunt_Ohm = cfg.validated.Rshunt_Ohm;
opt.RleadContact_Ohm = cfg.validated.RleadContact_Ohm;
opt.emScaleFactor = cfg.validated.emScaleFactor * emMul;
opt.emCalibrationJsonPath = fullfile(cfg.paths.outputDir, '__do_not_reapply_em_calibration__.json');

opt.pdeFieldDir = cfg.paths.pdeFieldDir;
opt.pdeFieldCsvPath = fullfile(cfg.paths.pdeFieldDir, 'field_PDE_case_A_coil_window.csv');
opt.pdeFieldJsonPath = fullfile(cfg.paths.pdeFieldDir, 'field_PDE_case_A_coil_window.json');
opt.pdeCacheFolder = fullfile(cfg.paths.pdeCacheFolder, sprintf('cache_N%02d', round(double(design.nCoils))));
if ~exist(opt.pdeCacheFolder, 'dir'); mkdir(opt.pdeCacheFolder); end
opt.pdeLookupPointsPerPeriod = 1200;
opt.forceRebuildPdeLookup = false;

% Strict packaging limit retained for legacy single-limit reporting only.
opt.packagingLimit_m = cfg.limits.referencePackage_m;
opt.targetPower_W = cfg.limits.targetPower_W;
opt.maxCoilCurrent_A = cfg.limits.maxCoilCurrent_A;
opt.m_ref_kg = cfg.validated.m_ref_kg;
opt.carriageLength_ref_m = cfg.validated.carriageLength_ref_m;
opt.Fc_ref_N = design.Fc_N;
opt.figureDPI = cfg.execution.figureDPI;
end


function row = result_row_from_sim(cfg, r, cand, seaStateRow, iSea, iSeed, nSeeds, stageName, seed)
% Build a per-(candidate,sea-state,seed) result row with ALL relevant
% identifying columns the user asked for.
row = struct();
row.stage = string(stageName);
row.status = string(r.status);
row.message = string(r.message);
row.candidateID = string(cand.candidateID);
row.source = string(cand.source);
row.screen_class = string(cand.screen_class);
row.variant_label = string(cand.variant_label);
row.scenario = string(cand.scenario);
row.nCoils = double(cand.nCoils);
row.movingMass_kg = double(cand.movingMass_kg);
row.totalBuoyMass_kg = double(cand.totalBuoyMass_kg);
row.movingMassFraction = double(cand.movingMassFraction);
row.buoyDiameter_m = double(cand.buoyDiameter_m);
row.rao_model = string(cand.rao_model);
row.rao_fn_Hz = double(cand.rao_fn_Hz);
row.rao_zeta = double(cand.rao_zeta);
row.fn_target_Hz = double(cand.fn_target_Hz);
row.FcMul = double(cand.FcMul);
row.emMul = double(cand.emMul);
row.Fc_N = double(cand.Fc_N);
row.c_visc_Ns_per_m = double(cand.c_visc_Ns_per_m);
row.k3_N_per_m3 = double(cand.k3_N_per_m3);
row.k_stop_N_per_m = double(cand.k_stop_N_per_m);
row.q_stop_m = double(cand.q_stop_m);
row.n_stop_exponent = double(cand.n_stop_exponent);
row.c_stop_Ns_per_m = double(cand.c_stop_Ns_per_m);
row.carriageLength_m = double(cand.carriageLength_m);
row.R_load_hint_Ohm = double(cand.R_load_hint_Ohm);
row.R_load_Ohm = double(r.R_load_Ohm);
row.R_load_opt_Ohm = double(r.R_load_opt_Ohm);
row.sea_state_id = string(seaStateRow.sea_state_id);
row.sea_state_index = double(iSea);
row.Hs_m = double(seaStateRow.Hs_m);
row.Tz_s = double(seaStateRow.Tz_s);
row.Tp_s = double(seaStateRow.Tp_s);
row.sea_class = string(seaStateRow.class);
row.rep_weight = double(seaStateRow.rep_weight);
row.seed_index = double(iSeed);
row.nSeeds = double(nSeeds);
row.wave_seed = double(seed);
row.row_weight = double(seaStateRow.rep_weight) / double(nSeeds);

row.Pavail_mean_W = double(r.Pavail_mean_W);
row.Pbypass_mean_W = double(r.Pbypass_mean_W);
row.Vload_rms_V = double(r.Vload_rms_V);
row.Iload_rms_A = double(r.Iload_rms_A);
row.Iload_peak_A = double(r.Iload_peak_A);
row.Icoil_rms_A_max = double(r.Icoil_rms_A_max);
row.q_pp_m = double(r.qPeakToPeak_m);
row.q_min_m = double(r.qMin_m);
row.q_max_m = double(r.qMax_m);
row.Lrod_required_m = double(r.Lrod_required_m);
row.qStopViolation_legacy = logical(r.qStopViolation);
row.rodLengthFeasible_18 = logical(r.rodLengthFeasible);
row.currentFeasible = logical(r.currentFeasible);
row.meetsTargetPower = logical(r.meetsTargetPower);
% Per-package-limit feasibility flags (these are SAFE diagnostic flags
% based on this single seed's required rod length).
for pkg = cfg.limits.packageLimits_m
    fld = pkg_feasibility_field(pkg);
    row.(fld) = (row.Lrod_required_m <= pkg);
end
row.c_em_eff_Ns_per_m = double(r.c_em_eff_Ns_per_m);
row.zeta_eff = double(r.zeta_eff);
end


function row = failed_result_row(cfg, cand, seaStateRow, iSea, iSeed, nSeeds, stageName, message)
row = struct();
row.stage = string(stageName);
row.status = "failed";
row.message = string(message);
row.candidateID = string(cand.candidateID);
row.source = string(cand.source);
row.screen_class = string(cand.screen_class);
row.variant_label = string(cand.variant_label);
row.scenario = string(cand.scenario);
row.nCoils = double(cand.nCoils);
row.movingMass_kg = double(cand.movingMass_kg);
row.totalBuoyMass_kg = double(cand.totalBuoyMass_kg);
row.movingMassFraction = double(cand.movingMassFraction);
row.buoyDiameter_m = double(cand.buoyDiameter_m);
row.rao_model = string(cand.rao_model);
row.rao_fn_Hz = double(cand.rao_fn_Hz);
row.rao_zeta = double(cand.rao_zeta);
row.fn_target_Hz = double(cand.fn_target_Hz);
row.FcMul = double(cand.FcMul);
row.emMul = double(cand.emMul);
row.Fc_N = double(cand.Fc_N);
row.c_visc_Ns_per_m = double(cand.c_visc_Ns_per_m);
row.k3_N_per_m3 = double(cand.k3_N_per_m3);
row.k_stop_N_per_m = double(cand.k_stop_N_per_m);
row.q_stop_m = double(cand.q_stop_m);
row.n_stop_exponent = double(cand.n_stop_exponent);
row.c_stop_Ns_per_m = double(cand.c_stop_Ns_per_m);
row.carriageLength_m = double(cand.carriageLength_m);
row.R_load_hint_Ohm = double(cand.R_load_hint_Ohm);
row.R_load_Ohm = NaN; row.R_load_opt_Ohm = NaN;
row.sea_state_id = string(seaStateRow.sea_state_id);
row.sea_state_index = double(iSea);
row.Hs_m = double(seaStateRow.Hs_m);
row.Tz_s = double(seaStateRow.Tz_s);
row.Tp_s = double(seaStateRow.Tp_s);
row.sea_class = string(seaStateRow.class);
row.rep_weight = double(seaStateRow.rep_weight);
row.seed_index = double(iSeed);
row.nSeeds = double(nSeeds);
row.wave_seed = NaN;
row.row_weight = double(seaStateRow.rep_weight) / double(nSeeds);
row.Pavail_mean_W = NaN; row.Pbypass_mean_W = NaN;
row.Vload_rms_V = NaN; row.Iload_rms_A = NaN; row.Iload_peak_A = NaN;
row.Icoil_rms_A_max = NaN;
row.q_pp_m = NaN; row.q_min_m = NaN; row.q_max_m = NaN;
row.Lrod_required_m = NaN;
row.qStopViolation_legacy = false;
row.rodLengthFeasible_18 = false;
row.currentFeasible = false;
row.meetsTargetPower = false;
for pkg = cfg.limits.packageLimits_m
    fld = pkg_feasibility_field(pkg);
    row.(fld) = false;
end
row.c_em_eff_Ns_per_m = NaN; row.zeta_eff = NaN;
end


%% ===================================================================== %%
%%           AGGREGATION WITH PER-PACKAGE-LIMIT CUTOFFS                  %%
%% ===================================================================== %%
function Tagg = aggregate_with_pareto_cutoffs(cfg, T, stageName) %#ok<INUSD>
% Aggregate per-(sea-state, seed) results to one row per (candidateID,
% variant_label). Adds columns for cutout-weighted power at every package
% limit in cfg.limits.packageLimits_m, plus max single-state power,
% required package, and feasibility flags.

if isempty(T)
    Tagg = table(); return;
end
valid = T.status == "ok" | T.status == "no_feasible_load";
Tv = T(valid, :);
if isempty(Tv)
    Tagg = table(); return;
end

% Group by candidateID + variant_label so RAO/k3/bumper variants are
% treated as separate rows.
keys = strcat(Tv.candidateID, '|', Tv.variant_label);
[G, keyVals] = findgroups(keys);

pkgList = cfg.limits.packageLimits_m;
rows = cell(max(G), 1);
for g = 1:max(G)
    A = Tv(G == g, :);
    w = A.row_weight;
    w(~isfinite(w)) = 0;
    if sum(w) > 0
        wn = w ./ sum(w);
    else
        wn = w;
    end

    row = struct();
    row.stage = string(stageName);
    row.group_key = string(keyVals(g));
    row.candidateID = string(A.candidateID(1));
    row.source = string(A.source(1));
    row.screen_class = string(A.screen_class(1));
    row.variant_label = string(A.variant_label(1));
    row.scenario = string(A.scenario(1));
    row.nCoils = A.nCoils(1);
    row.movingMass_kg = A.movingMass_kg(1);
    row.totalBuoyMass_kg = A.totalBuoyMass_kg(1);
    row.movingMassFraction = A.movingMassFraction(1);
    row.buoyDiameter_m = A.buoyDiameter_m(1);
    row.rao_model = string(A.rao_model(1));
    row.rao_fn_Hz = A.rao_fn_Hz(1);
    row.rao_zeta = A.rao_zeta(1);
    row.fn_target_Hz = A.fn_target_Hz(1);
    row.FcMul = A.FcMul(1);
    row.emMul = A.emMul(1);
    row.Fc_N = A.Fc_N(1);
    row.c_visc_Ns_per_m = A.c_visc_Ns_per_m(1);
    row.k3_N_per_m3 = A.k3_N_per_m3(1);
    row.k_stop_N_per_m = A.k_stop_N_per_m(1);
    row.q_stop_m = A.q_stop_m(1);
    row.n_stop_exponent = A.n_stop_exponent(1);
    row.c_stop_Ns_per_m = A.c_stop_Ns_per_m(1);
    row.carriageLength_m = A.carriageLength_m(1);
    row.R_load_hint_Ohm = A.R_load_hint_Ohm(1);
    row.n_rows = height(A);
    row.n_sea_states = numel(unique(A.sea_state_id));
    row.n_seeds = numel(unique(A.seed_index));

    row.ocean_weighted_power_W = sum(wn .* A.Pavail_mean_W, 'omitnan');
    row.ocean_weighted_bypass_power_W = sum(wn .* A.Pbypass_mean_W, 'omitnan');
    row.annual_energy_kWh = row.ocean_weighted_power_W * 8760 / 1000;
    row.max_single_state_power_W = max(A.Pavail_mean_W, [], 'omitnan');
    row.max_q_pp_m = max(A.q_pp_m, [], 'omitnan');
    row.Lrod_required_max_m = max(A.Lrod_required_m, [], 'omitnan');
    row.max_Icoil_rms_A = max(A.Icoil_rms_A_max, [], 'omitnan');
    row.max_Iload_peak_A = max(A.Iload_peak_A, [], 'omitnan');

    % Cutout-weighted power at each package limit. Sea states whose
    % required rod length exceeds the limit contribute zero.
    for pkg = pkgList
        Pcut = compute_cutout_weighted_power(A, pkg);
        fldP = pkg_power_field(pkg);
        row.(fldP) = Pcut;
        fldF = pkg_feasibility_field(pkg);
        row.(fldF) = all(A.Lrod_required_m <= pkg);
    end
    % Convenience: package-class label (which limit does this candidate
    % land in based on Lrod_required_max_m).
    row.package_class = package_class_label(cfg, row.Lrod_required_max_m);

    rows{g} = row;
end
Tagg = struct2table(vertcat(rows{:}));
Tagg = sortrows(Tagg, 'ocean_weighted_power_W', 'descend');
end


function P = compute_cutout_weighted_power(A, pkg_limit)
% Sum row_weight * Pavail where required rod length <= pkg_limit.
% Sea states/seeds with Lrod > pkg_limit contribute zero (lost output).
w = A.row_weight;
w(~isfinite(w)) = 0;
P_avail = A.Pavail_mean_W;
P_avail(~isfinite(P_avail)) = 0;
mask = isfinite(A.Lrod_required_m) & A.Lrod_required_m <= pkg_limit;
if sum(w) > 0
    P = sum(w(mask) .* P_avail(mask)) / sum(w);  % preserve weight loss
else
    P = 0;
end
end


function lbl = package_class_label(cfg, Lrod_max)
edges = cfg.screen.packageClassEdges_m;
labels = cfg.screen.packageClassLabels;
if ~isfinite(Lrod_max)
    lbl = "unknown"; return;
end
ix = find(Lrod_max <= edges(2:end), 1, 'first');
if isempty(ix); lbl = labels(end); else; lbl = labels(ix); end
end


function fld = pkg_power_field(pkg)
fld = sprintf('P_cutout_pkg_%.2fm', pkg);
fld = strrep(fld, '.', 'p');
end


function fld = pkg_feasibility_field(pkg)
fld = sprintf('feasible_pkg_%.2fm', pkg);
fld = strrep(fld, '.', 'p');
end


%% ===================================================================== %%
%%              FINAL CANDIDATE SELECTION (PARETO-AWARE)                 %%
%% ===================================================================== %%
function Tsel = select_final_candidates_pareto(cfg, ToperAgg, Tcand)
% Choose top candidates per package class (so compact designs aren't
% drowned out by long-stroke high-power ones), plus a few overall-top
% references. Then sort and dedupe.

if isempty(ToperAgg)
    Tsel = empty_candidate_table(); return;
end

% For each package class, keep the top-N by ocean_weighted_power_W.
classes = cfg.screen.packageClassLabels;
keepPerClass = cfg.final.keepPerPackageClass;
selectedIDs = strings(0,1);
for i = 1:numel(classes)
    mask = ToperAgg.package_class == classes(i);
    Tc = sortrows(ToperAgg(mask, :), 'ocean_weighted_power_W', 'descend');
    n = min(keepPerClass, height(Tc));
    if n > 0
        selectedIDs = [selectedIDs; Tc.candidateID(1:n)]; %#ok<AGROW>
    end
end
% Also: top-K overall regardless of class, to anchor the Pareto frontier.
ToperSorted = sortrows(ToperAgg, 'ocean_weighted_power_W', 'descend');
nTop = min(cfg.final.nTopCandidates, height(ToperSorted));
selectedIDs = [selectedIDs; ToperSorted.candidateID(1:nTop)];
selectedIDs = unique(selectedIDs, 'stable');
if numel(selectedIDs) > cfg.final.nTopCandidates
    selectedIDs = selectedIDs(1:cfg.final.nTopCandidates);
end

% Pull the corresponding rows from Tcand.
mask = ismember(Tcand.candidateID, selectedIDs);
Tsel = Tcand(mask, :);
[~, loc] = ismember(selectedIDs, Tsel.candidateID);
loc = loc(loc > 0);
Tsel = Tsel(loc, :);
end


function TfinalTop = select_top_for_sensitivities(cfg, TfinalAgg, TfinalCand)
% Pick top N candidates from the final aggregate to carry into sensitivity
% stages. Use raw ocean_weighted_power_W as the ranking metric here so
% compact candidates with high weighted power still get sensitivity runs.
if isempty(TfinalAgg)
    TfinalTop = empty_candidate_table(); return;
end
T = sortrows(TfinalAgg, 'ocean_weighted_power_W', 'descend');
ids = T.candidateID(1:min(cfg.final.nTopForSensitivities, height(T)));
mask = ismember(TfinalCand.candidateID, ids);
TfinalTop = TfinalCand(mask, :);
end


%% ===================================================================== %%
%%                  RAO SENSITIVITY STAGE                                %%
%% ===================================================================== %%
function Tout = run_rao_sensitivity(cfg, TfinalTop, seaStates)
nTop = min(cfg.rao.nTopCandidates, height(TfinalTop));
if nTop == 0; Tout = table(); return; end
TtopUsed = TfinalTop(1:nTop, :);

variants = cfg.rao.variants;
nVar = numel(variants);
allRows = {};

% Build a temporary stage cfg with the RAO stage settings.
cfg.rao.useLoadSearch = false;
cfg.rao.R_load_range_Ohm = cfg.sweep.RloadGrid_Ohm;

for iv = 1:nVar
    v = variants(iv);
    Tvar = TtopUsed;
    Tvar.variant_label = repmat(string(v.label), height(Tvar), 1);
    Tvar.rao_model = repmat(string(v.model), height(Tvar), 1);
    if isfinite(v.zeta)
        Tvar.rao_zeta = repmat(double(v.zeta), height(Tvar), 1);
    end
    % Recompute rao_fn_Hz for the documented value
    for j = 1:height(Tvar)
        rao = buoy_heave_rao(cfg, [0.1 1.0], Tvar.totalBuoyMass_kg(j), ...
            Tvar.rao_model(j), Tvar.rao_zeta(j));
        Tvar.rao_fn_Hz(j) = rao.fn_Hz;
    end
    log_msg(cfg, sprintf('RAO sensitivity variant: %s (model=%s, zeta=%.2f)', ...
        char(v.label), char(v.model), v.zeta), true);
    Tc = run_nonlinear_stage(cfg, Tvar, seaStates, "rao_sens");
    allRows{end+1,1} = Tc; %#ok<AGROW>
end
Tout = vertcat_tables(allRows);
end


%% ===================================================================== %%
%%                  k3 DUFFING SENSITIVITY STAGE                         %%
%% ===================================================================== %%
function Tout = run_k3_sensitivity(cfg, TfinalTop, seaStates)
nTop = min(cfg.k3sens.nTopCandidates, height(TfinalTop));
if nTop == 0; Tout = table(); return; end
TtopUsed = TfinalTop(1:nTop, :);

variants = cfg.k3sens.variants;
nVar = numel(variants);
allRows = {};
cfg.k3sens.useLoadSearch = false;
cfg.k3sens.R_load_range_Ohm = cfg.sweep.RloadGrid_Ohm;

for iv = 1:nVar
    v = variants(iv);
    Tvar = TtopUsed;
    Tvar.variant_label = repmat(string(v.label), height(Tvar), 1);
    for j = 1:height(Tvar)
        if ~isfinite(v.qRef_m) || v.cubicMultiplier == 0
            Tvar.k3_N_per_m3(j) = 0.0;
        else
            k_eff = Tvar.movingMass_kg(j) * (2*pi*Tvar.fn_target_Hz(j))^2;
            Tvar.k3_N_per_m3(j) = v.cubicMultiplier * k_eff / (v.qRef_m^2);
        end
    end
    log_msg(cfg, sprintf('k3 sensitivity variant: %s (q_ref=%.2f m, mult=%.2g)', ...
        char(v.label), v.qRef_m, v.cubicMultiplier), true);
    Tc = run_nonlinear_stage(cfg, Tvar, seaStates, "k3_sens");
    allRows{end+1,1} = Tc; %#ok<AGROW>
end
Tout = vertcat_tables(allRows);
end


%% ===================================================================== %%
%%              SOFT-STOP BUMPER DIAGNOSTIC STAGE                        %%
%% ===================================================================== %%
function Tout = run_bumper_diagnostic(cfg, TfinalTop, seaStates)
nTop = min(cfg.bumper.nTopCandidates, height(TfinalTop));
if nTop == 0; Tout = table(); return; end
TtopUsed = TfinalTop(1:nTop, :);

variants = cfg.bumper.variants;
nVar = numel(variants);
allRows = {};
cfg.bumper.useLoadSearch = false;
cfg.bumper.R_load_range_Ohm = cfg.sweep.RloadGrid_Ohm;

for iv = 1:nVar
    v = variants(iv);
    Tvar = TtopUsed;
    Tvar.variant_label = repmat(string(v.label), height(Tvar), 1);
    Tvar.k_stop_N_per_m = repmat(double(v.kStop_N_per_m), height(Tvar), 1);
    Tvar.q_stop_m = repmat(double(v.qStop_m), height(Tvar), 1);
    Tvar.n_stop_exponent = repmat(double(v.nStopExponent), height(Tvar), 1);
    Tvar.c_stop_Ns_per_m = repmat(double(v.cStop_Ns_per_m), height(Tvar), 1);
    log_msg(cfg, sprintf('Bumper variant: %s (k_stop=%.0f, q_stop=%.2f, c_stop=%.0f)', ...
        char(v.label), v.kStop_N_per_m, v.qStop_m, v.cStop_Ns_per_m), true);
    Tc = run_nonlinear_stage(cfg, Tvar, seaStates, "bumper");
    allRows{end+1,1} = Tc; %#ok<AGROW>
end
Tout = vertcat_tables(allRows);
end


%% ===================================================================== %%
%%                         STRESS CHECK STAGE                            %%
%% ===================================================================== %%
function Tout = run_stress_check(cfg, TfinalTop)
nTop = min(cfg.stress.nTopCandidates, height(TfinalTop));
if nTop == 0; Tout = table(); return; end
TtopUsed = TfinalTop(1:nTop, :);
TtopUsed.variant_label = repmat("stress_check", height(TtopUsed), 1);

% Build synthetic extreme sea states for the stress check.
HsList = [8.0 10.0 12.0];
TzList = [8.5 9.5 11.0];
[HH, TT] = ndgrid(HsList, TzList);
Hs = HH(:); Tz = TT(:);
ids = strings(numel(Hs),1);
for i = 1:numel(Hs)
    ids(i) = sprintf('EX%02d_Hs%.1f_Tz%.1f', i, Hs(i), Tz(i));
end
TstressStates = table(ids, Hs, Tz, cfg.wave.Tp_over_Tz .* Tz, ...
    ones(numel(Hs),1)./numel(Hs), ones(numel(Hs),1)./numel(Hs), ...
    repmat("stress", numel(Hs), 1), ...
    'VariableNames', {'sea_state_id','Hs_m','Tz_s','Tp_s','original_probability','rep_weight','class'});

Tout = run_nonlinear_stage(cfg, TtopUsed, TstressStates, "stress");
end


%% ===================================================================== %%
%%                  PARETO FRONTIER + BEST-PER-LIMIT                     %%
%% ===================================================================== %%
function TPareto = build_pareto_frontier(cfg, TfinalAgg) %#ok<INUSL>
% Standard Pareto frontier: minimize Lrod_required_max_m, maximize
% ocean_weighted_power_W. Walk candidates sorted by package length
% ascending and keep only those whose power strictly improves on the
% running max.

if isempty(TfinalAgg)
    TPareto = table(); return;
end
% Use only baseline-variant rows (free_stroke, no bumpers, main RAO).
mask = TfinalAgg.variant_label == "free_stroke" | TfinalAgg.variant_label == "" | TfinalAgg.variant_label == "<missing>";
if any(mask)
    T = TfinalAgg(mask, :);
else
    T = TfinalAgg;
end
T = sortrows(T, 'Lrod_required_max_m', 'ascend');
runMaxP = -inf;
keep = false(height(T),1);
for i = 1:height(T)
    if isfinite(T.ocean_weighted_power_W(i)) && T.ocean_weighted_power_W(i) > runMaxP + 1e-9
        runMaxP = T.ocean_weighted_power_W(i);
        keep(i) = true;
    end
end
TPareto = T(keep, :);
TPareto = sortrows(TPareto, 'Lrod_required_max_m', 'ascend');
end


function Tbest = best_per_package_limit(cfg, TfinalAgg)
% For each package limit in cfg.limits.packageLimits_m, identify the
% candidate with the highest ocean_weighted_power_W *amongst those whose
% Lrod_required_max_m <= limit*. Returns one row per limit (or NaN if
% none feasible).
limits = cfg.limits.packageLimits_m;
rows = cell(numel(limits), 1);
mask = TfinalAgg.variant_label == "free_stroke";
if any(mask)
    T = TfinalAgg(mask, :);
else
    T = TfinalAgg;
end
for i = 1:numel(limits)
    pkg = limits(i);
    feas = T(T.Lrod_required_max_m <= pkg, :);
    row = struct();
    row.package_limit_m = pkg;
    if isempty(feas)
        row.best_candidateID = "(none feasible)";
        row.best_ocean_weighted_power_W = NaN;
        row.best_max_single_state_power_W = NaN;
        row.best_Lrod_required_max_m = NaN;
        row.best_scenario = "";
        row.best_nCoils = NaN;
        row.best_movingMass_kg = NaN;
        row.best_totalBuoyMass_kg = NaN;
        row.best_fn_target_Hz = NaN;
        row.best_R_load_Ohm = NaN;
        row.best_max_Icoil_rms_A = NaN;
        row.best_annual_energy_kWh = NaN;
    else
        feas = sortrows(feas, 'ocean_weighted_power_W', 'descend');
        b = feas(1,:);
        row.best_candidateID = string(b.candidateID);
        row.best_ocean_weighted_power_W = b.ocean_weighted_power_W;
        row.best_max_single_state_power_W = b.max_single_state_power_W;
        row.best_Lrod_required_max_m = b.Lrod_required_max_m;
        row.best_scenario = string(b.scenario);
        row.best_nCoils = b.nCoils;
        row.best_movingMass_kg = b.movingMass_kg;
        row.best_totalBuoyMass_kg = b.totalBuoyMass_kg;
        row.best_fn_target_Hz = b.fn_target_Hz;
        row.best_R_load_Ohm = b.R_load_hint_Ohm;
        row.best_max_Icoil_rms_A = b.max_Icoil_rms_A;
        row.best_annual_energy_kWh = b.annual_energy_kWh;
    end
    rows{i} = row;
end
Tbest = struct2table(vertcat(rows{:}));
end


function plot_pareto(cfg, TPareto, TfinalAgg, TBestPerLimit) %#ok<INUSD>
if isempty(TPareto) || isempty(TfinalAgg); return; end
fh = figure('Visible','off','Position',[100 100 900 600]);
hold on; grid on;

% All final candidates (free-stroke only)
mask = TfinalAgg.variant_label == "free_stroke";
if any(mask)
    Tall = TfinalAgg(mask, :);
else
    Tall = TfinalAgg;
end
scatter(Tall.Lrod_required_max_m, Tall.ocean_weighted_power_W, ...
    40, 'filled', 'MarkerFaceAlpha', 0.4, 'DisplayName', 'All final candidates');

% Pareto frontier
plot(TPareto.Lrod_required_max_m, TPareto.ocean_weighted_power_W, ...
    'r-o', 'LineWidth', 2, 'MarkerSize', 8, 'DisplayName', 'Pareto frontier');

% Annotate Pareto points with candidate ID
for i = 1:height(TPareto)
    text(TPareto.Lrod_required_max_m(i) + 0.02, TPareto.ocean_weighted_power_W(i), ...
        char(TPareto.candidateID(i)), 'FontSize', 8);
end

% Vertical lines at package limits
yL = ylim();
for pkg = cfg.limits.packageLimits_m
    plot([pkg pkg], yL, 'k--', 'Color', [0.5 0.5 0.5], 'HandleVisibility','off');
    text(pkg, yL(2)*0.95, sprintf('%.2f m', pkg), 'FontSize', 7, ...
        'Rotation', 90, 'VerticalAlignment','top');
end
% Target power horizontal line
plot(xlim, [cfg.limits.targetPower_W cfg.limits.targetPower_W], 'g--', ...
    'DisplayName', sprintf('Target %.1f W', cfg.limits.targetPower_W));

xlabel('Required package length [m] (worst representative case)');
ylabel('Ocean-weighted raw power [W]');
title('v6 Pareto frontier: weighted power vs required package length');
legend('Location','best');
xlim([0.8 3.2]);

fname = fullfile(cfg.paths.outputDir, 'pareto_frontier.png');
exportgraphics(fh, fname, 'Resolution', cfg.execution.figureDPI);
close(fh);
end


%% ===================================================================== %%
%%                  REGRESSION CHECK (v6 vs original)                    %%
%% ===================================================================== %%
function T = run_simulator_regression_check(cfg)
% Run a small number of deterministic test cases on BOTH simulators and
% compare key results. The v6 simulator with k_stop=0 should reproduce
% the earlier simulator results within the configured numerical tolerance.
testCases = build_regression_test_cases(cfg);
rows = cell(numel(testCases), 1);
for i = 1:numel(testCases)
    tc = testCases(i);
    rows{i} = run_one_regression_case(cfg, tc);
end
T = struct2table(vertcat(rows{:}));
end


function tcs = build_regression_test_cases(cfg) %#ok<INUSD>
tcs = struct( ...
    'name',        {"sine_small",                 "sine_mid",                    "sine_large"}, ...
    'mode',        {"sinusoid",                   "sinusoid",                    "sinusoid"}, ...
    'A_base_m',    {0.10,                         0.25,                          0.40}, ...
    'T_base_s',    {4.0,                          4.0,                           6.0}, ...
    'nCoils',      {6,                            9,                             12}, ...
    'mass_kg',     {30,                           40,                            50}, ...
    'fn_Hz',       {0.30,                         0.40,                          0.50}, ...
    'R_load_Ohm',  {12,                           9,                             16}, ...
    'evalTime_s',  {16,                           16,                            24}, ...
    'warmupTime_s',{8,                            8,                             12});
end


function row = run_one_regression_case(cfg, tc)
% Build design, excitation, opt that work for both simulators.
design = struct();
design.nCoils = double(tc.nCoils);
design.fn_target_Hz = double(tc.fn_Hz);
design.m_kg = double(tc.mass_kg);
design.carriageLength_m = carriage_length_from_ncoils(cfg, design.nCoils);
design.endMargin_m = cfg.design.endMargin_m;
design.k3_N_per_m3 = 0.0;
design.c_visc_Ns_per_m = cfg.validated.c_visc_Ns_per_m;
design.Fc_N = cfg.validated.Fc_N;
design.Fc_scaling_rule = 'none';
% v6 bumper params - explicitly OFF
design.k_stop_N_per_m = 0.0;
design.q_stop_m = 0.0;
design.n_stop_exponent = 2.0;
design.c_stop_Ns_per_m = 0.0;
design.turnsPerCoil = cfg.coil.turnsPerCoil;
design.coilID_mm = cfg.coil.coilID_mm;
design.coilOD_mm = cfg.coil.coilOD_mm;
design.coilActiveLength_mm = cfg.coil.coilActiveLength_mm;
design.coilRadialLayers = cfg.coil.coilRadialLayers;
design.coilAxialTurnsPerLayer = cfg.coil.coilAxialTurnsPerLayer;
design.magneticPeriod_m = cfg.coil.magneticPeriod_m;
design.coilPitch_m = cfg.design.coilPitch_m;
offs = make_coil_offsets(design.nCoils, cfg.design.coilPitch_m);
design.coilCenterOffsets_unfolded_m = offs;
if cfg.design.foldCoilOffsetsForPeriodicPde && strcmpi(cfg.validated.pdeModelMode, 'periodic_window')
    design.coilCenterOffsets_m = fold_offsets_to_period(offs, cfg.coil.magneticPeriod_m);
else
    design.coilCenterOffsets_m = offs;
end
design.coilPolarity = make_alternating_polarity(design.nCoils);

excitation = struct();
excitation.mode = 'sinusoid';
excitation.A_base_m = tc.A_base_m;
excitation.T_base_s = tc.T_base_s;
excitation.R_load_search = false;
excitation.R_load_Ohm = tc.R_load_Ohm;
excitation.period_s = tc.T_base_s;

opt = struct();
opt.dt_s = 0.001;
opt.nWarmupPeriods = tc.warmupTime_s / tc.T_base_s;
opt.nSimPeriods = tc.evalTime_s / tc.T_base_s;
opt.vSmooth_mps = 0.004;
opt.coilConnection = char(cfg.validated.coilConnection_default);
opt.pdeModelMode = char(cfg.validated.pdeModelMode);
opt.Rcoil_per_branch_Ohm = cfg.validated.Rcoil_per_branch_Ohm;
opt.Rshunt_Ohm = cfg.validated.Rshunt_Ohm;
opt.RleadContact_Ohm = cfg.validated.RleadContact_Ohm;
opt.emScaleFactor = cfg.validated.emScaleFactor;
opt.emCalibrationJsonPath = fullfile(cfg.paths.outputDir, '__do_not_reapply_em_calibration__.json');
opt.pdeFieldDir = cfg.paths.pdeFieldDir;
opt.pdeFieldCsvPath = fullfile(cfg.paths.pdeFieldDir, 'field_PDE_case_A_coil_window.csv');
opt.pdeFieldJsonPath = fullfile(cfg.paths.pdeFieldDir, 'field_PDE_case_A_coil_window.json');
opt.pdeCacheFolder = fullfile(cfg.paths.pdeCacheFolder, sprintf('cache_N%02d', design.nCoils));
if ~exist(opt.pdeCacheFolder, 'dir'); mkdir(opt.pdeCacheFolder); end
opt.pdeLookupPointsPerPeriod = 1200;
opt.forceRebuildPdeLookup = false;
opt.packagingLimit_m = cfg.limits.referencePackage_m;
opt.targetPower_W = cfg.limits.targetPower_W;
opt.maxCoilCurrent_A = cfg.limits.maxCoilCurrent_A;
opt.m_ref_kg = cfg.validated.m_ref_kg;
opt.carriageLength_ref_m = cfg.validated.carriageLength_ref_m;
opt.Fc_ref_N = design.Fc_N;
opt.figureDPI = cfg.execution.figureDPI;

% Original simulator (does not understand bumper fields - they are
% ignored by struct field access).
r_orig = feval(cfg.execution.simulator_orig, design, excitation, opt);
% v6 simulator with bumper params OFF -> should match
r_v6 = feval(cfg.execution.simulator_v6, design, excitation, opt);

fields = {'Pavail_mean_W','Pbypass_mean_W','Vload_rms_V','Iload_rms_A', ...
          'Iload_peak_A','Icoil_rms_A_max','qPeakToPeak_m','qMin_m','qMax_m', ...
          'Lrod_required_m','c_em_eff_Ns_per_m','zeta_eff','R_load_Ohm'};
relErrs = zeros(numel(fields),1);
absErrs = zeros(numel(fields),1);
for k = 1:numel(fields)
    fn = fields{k};
    if isfield(r_orig, fn) && isfield(r_v6, fn)
        a = double(r_orig.(fn)); b = double(r_v6.(fn));
        absErrs(k) = abs(a - b);
        if abs(a) > 1e-12
            relErrs(k) = abs(a - b)/abs(a);
        else
            relErrs(k) = absErrs(k);
        end
    else
        relErrs(k) = NaN; absErrs(k) = NaN;
    end
end
row = struct();
row.test_name = string(tc.name);
row.nCoils = design.nCoils;
row.mass_kg = design.m_kg;
row.fn_Hz = design.fn_target_Hz;
row.A_base_m = tc.A_base_m;
row.T_base_s = tc.T_base_s;
row.R_load_Ohm = tc.R_load_Ohm;
row.orig_P_W = double(r_orig.Pavail_mean_W);
row.v6_P_W   = double(r_v6.Pavail_mean_W);
row.orig_qpp_m = double(r_orig.qPeakToPeak_m);
row.v6_qpp_m   = double(r_v6.qPeakToPeak_m);
row.orig_Iload_rms_A = double(r_orig.Iload_rms_A);
row.v6_Iload_rms_A   = double(r_v6.Iload_rms_A);
row.abs_err_max = max(absErrs, [], 'omitnan');
row.rel_err_max = max(relErrs, [], 'omitnan');
row.compared_fields = string(strjoin(fields, ','));
end


%% ===================================================================== %%
%%                       SUMMARY                                         %%
%% ===================================================================== %%
function write_summary_v6(cfg, stageTimes, TfinalAgg, TPareto, TBestPerLimit) %#ok<INUSL>
S = struct();
S.total_runtime_s = stageTimes.total_s;
S.total_runtime_text = format_duration(stageTimes.total_s);
S.stage_times_s = stageTimes;
S.package_limits_m = cfg.limits.packageLimits_m;
if ~isempty(TfinalAgg)
    S.n_final_candidates = height(TfinalAgg);
    bestRow = TfinalAgg(1,:);
    S.best_overall_candidateID = char(bestRow.candidateID);
    S.best_overall_power_W = bestRow.ocean_weighted_power_W;
    S.best_overall_required_pkg_m = bestRow.Lrod_required_max_m;
end
if ~isempty(TPareto)
    S.n_pareto_points = height(TPareto);
end
if ~isempty(TBestPerLimit)
    S.best_per_limit = table2struct(TBestPerLimit);
end
write_text_file(fullfile(cfg.paths.outputDir, 'sweep_v6_summary.json'), ...
    jsonencode(S, 'PrettyPrint', true));
write_text_file(fullfile(cfg.paths.outputDir, 'runtime_summary.txt'), ...
    sprintf(['Total runtime: %s\nOutput folder: %s\n\nStage times:\n%s\n'], ...
    S.total_runtime_text, cfg.paths.outputDir, format_stage_times(stageTimes)));
end


function s = format_stage_times(stageTimes)
s = '';
fields = fieldnames(stageTimes);
for i = 1:numel(fields)
    s = [s sprintf('  %-25s %s\n', fields{i}, format_duration(stageTimes.(fields{i})))]; %#ok<AGROW>
end
end


%% ===================================================================== %%
%%                       PDE CACHE WARM-UP                               %%
%% ===================================================================== %%
function prebuild_pde_caches_for_candidates(cfg, Tcand)
if isempty(Tcand); return; end
nList = unique(Tcand.nCoils(:)).';
for n = nList
    try
        cand = table2struct(Tcand(find(Tcand.nCoils == n, 1, 'first'), :));
        design = make_design_from_candidate(cfg, cand);
        excitation = struct('mode','sinusoid', 'A_base_m',0.001, 'T_base_s',4.0, ...
            'R_load_search',false, 'R_load_Ohm',20);
        stage = cfg.operational;
        stage.dt_s = 0.02;
        stage.evalTime_s = 1.0;
        stage.warmupTime_s = 0.0;
        opt = make_opt_v6(cfg, design, cand.emMul, stage);
        opt.nWarmupPeriods = 0;
        opt.nSimPeriods = 0.25;
        feval(cfg.execution.simulator_v6, design, excitation, opt);
    catch ME
        warning('PDE cache prebuild failed for nCoils=%g: %s', n, ME.message);
    end
end
end


%% ===================================================================== %%
%%                       WAVE SPECTRUM HELPERS                           %%
%% ===================================================================== %%
function S = wave_spectrum_density(cfg, f, Hs, Tp)
f = f(:);
fp = 1 / max(Tp, eps);
S = (5/16) * Hs^2 * fp^4 .* f.^(-5) .* exp(-(5/4) .* (fp./f).^4);
S(~isfinite(S)) = 0;
S(f <= 0) = 0;
if lower(string(cfg.wave.spectrumType)) == "jonswap"
    sigma = 0.07*ones(size(f));
    sigma(f > fp) = 0.09;
    r = exp(-((f - fp).^2) ./ (2*sigma.^2*fp^2));
    S = S .* cfg.wave.gammaJonswap.^r;
end
end


function S = rescale_spectrum_to_Hs(f, S, Hs)
m0 = trapz(f, S);
targetM0 = (Hs/4)^2;
if isfinite(m0) && m0 > 0
    S = S .* (targetM0 / m0);
end
end


%% ===================================================================== %%
%%                       GENERIC HELPERS                                 %%
%% ===================================================================== %%
function L = carriage_length_from_ncoils(cfg, nCoils)
L = cfg.design.coilActiveLength_m + ...
    (double(nCoils) - 1) * cfg.design.coilPitch_m + ...
    cfg.design.nonActiveStructureMargin_m;
L = max(L, cfg.design.prototypeCarriageLength_m);
end


function offsets = make_coil_offsets(nCoils, pitch_m)
offsets = ((1:double(nCoils)) - (double(nCoils)+1)/2) * pitch_m;
end


function folded = fold_offsets_to_period(offsets, period_m)
folded = offsets - period_m .* round(offsets ./ period_m);
folded(abs(folded) < 1e-12) = 0;
end


function polarity = make_alternating_polarity(nCoils)
polarity = ones(1, double(nCoils));
polarity(2:2:end) = -1;
end


function s = read_json_if_exists(path)
s = struct();
if ~isfile(path); return; end
try
    s = jsondecode(fileread(path));
catch
    s = struct();
end
end


function val = getfield_default(s, field, defaultVal)
if isstruct(s) && isfield(s, field) && ~isempty(s.(field)) && all(isfinite(s.(field)(:)))
    val = s.(field);
else
    val = defaultVal;
end
end


function assert_file_exists(path, msg)
if ~isfile(path)
    error('%s\nMissing file: %s', msg, path);
end
end


function write_text_file(path, txt)
fid = fopen(path, 'w');
if fid < 0; error('Could not write file: %s', path); end
fprintf(fid, '%s', txt);
fclose(fid);
end


function T = vertcat_tables(C)
C = C(~cellfun(@isempty, C));
if isempty(C)
    T = table();
else
    T = vertcat(C{:});
end
end


function log_msg(cfg, msg, alsoConsole)
stamp = datestr(now, 'yyyy-mm-dd HH:MM:SS');
line = sprintf('[%s] %s\n', stamp, msg);
fid = fopen(cfg.paths.runtimeLogPath, 'a');
if fid >= 0
    fprintf(fid, '%s', line);
    fclose(fid);
end
if alsoConsole
    fprintf('%s', line);
end
end


function txt = format_duration(sec)
if ~isfinite(sec); txt = 'NaN'; return; end
h = floor(sec/3600);
m = floor((sec - 3600*h)/60);
s = sec - 3600*h - 60*m;
if h > 0
    txt = sprintf('%dh %02dm %04.1fs', h, m, s);
elseif m > 0
    txt = sprintf('%dm %04.1fs', m, s);
else
    txt = sprintf('%.1fs', s);
end
end


function print_header(cfg)
fprintf('\n========== OCEAN-WEIGHTED SCALED DESIGN SWEEP v6 ==========');
fprintf('\nScript folder        : %s', cfg.paths.scriptDir);
fprintf('\nOutput folder        : %s', cfg.paths.outputDir);
fprintf('\nWave NetCDF          : %s', cfg.paths.waveNcPath);
fprintf('\nPDE field folder     : %s', cfg.paths.pdeFieldDir);
fprintf('\nBuoy diameter        : %.3f m', cfg.buoy.diameter_m);
fprintf('\nBuoy structural mass : %.1f kg (M_buoy = M_carriage + this)', cfg.design.buoyStructuralMass_kg);
fprintf('\nBuoy added-mass Ca   : %.2f', cfg.buoy.addedMassCoeff_Ca);
fprintf('\nBuoy heave zeta      : %.2f', cfg.buoy.zeta);
fprintf('\nDefault RAO model    : %s', string(cfg.buoy.rao_model));
fprintf('\nPackage limits [m]   : %s', mat2str(cfg.limits.packageLimits_m));
fprintf('\nTarget power         : %.1f W', cfg.limits.targetPower_W);
fprintf('\nScenarios            :');
for i = 1:numel(cfg.scenarios)
    fprintf('\n  %-18s FcMul=%.2f, emMul=%.2f', ...
        cfg.scenarios(i).name, cfg.scenarios(i).FcMul, cfg.scenarios(i).emMul);
end
fprintf('\nDesign grid          :');
fprintf('\n  nCoils         : %s', mat2str(cfg.sweep.nCoilsGrid));
fprintf('\n  movingMass_kg  : %s', mat2str(cfg.sweep.movingMassGrid_kg));
fprintf('\n  fn_Hz          : %s', mat2str(cfg.sweep.fnGrid_Hz));
fprintf('\n  Rload_Ohm      : %s', mat2str(cfg.sweep.RloadGrid_Ohm));
fprintf('\nValidated baseline   :');
fprintf('\n  emScaleFactor  : %.5g', cfg.validated.emScaleFactor);
fprintf('\n  Rcoil/branch   : %.3f Ohm', cfg.validated.Rcoil_per_branch_Ohm);
fprintf('\n  Fc             : %.3f N', cfg.validated.Fc_N);
fprintf('\n  c_visc         : %.3f N s/m', cfg.validated.c_visc_Ns_per_m);
fprintf('\n===========================================================\n\n');
end


function tf = parallel_available()
tf = false;
try
    tf = license('test', 'Distrib_Computing_Toolbox') && ~isempty(ver('parallel'));
catch
    tf = false;
end
end


function pool = ensure_parallel_pool(cfg)
pool = gcp('nocreate');
if isempty(pool)
    try
        pool = parpool('Processes', cfg.execution.numWorkers);
    catch
        pool = parpool(cfg.execution.numWorkers);
    end
end
end


function stage = get_stage_cfg(cfg, stageName)
switch char(stageName)
    case 'operational'; stage = cfg.operational;
    case 'final';       stage = cfg.final;
    case 'rao_sens';    stage = cfg.rao;
    case 'k3_sens';     stage = cfg.k3sens;
    case 'bumper';      stage = cfg.bumper;
    case 'stress';      stage = cfg.stress;
    otherwise;          stage = cfg.operational;
end
% Defensive defaults for sensitivity stages that may not define every field.
if ~isfield(stage, 'useLoadSearch'); stage.useLoadSearch = false; end
if ~isfield(stage, 'R_load_range_Ohm'); stage.R_load_range_Ohm = cfg.sweep.RloadGrid_Ohm; end
end


function offset = stage_seed_offset(stageName)
switch char(stageName)
    case 'final';      offset = 20000000;
    case 'stress';     offset = 10000000;
    case 'rao_sens';   offset = 30000000;
    case 'k3_sens';    offset = 40000000;
    case 'bumper';     offset = 50000000;
    otherwise;         offset = 0;
end
end