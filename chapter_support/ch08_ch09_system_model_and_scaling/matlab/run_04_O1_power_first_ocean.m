function run_04_O1_power_first_ocean()
%% run_04_O1_power_first_ocean.m
% =====================================================================
% Ocean-weighted irregular-wave scaled-design screening for Chapter 8.
%
% Purpose:
%   Uses measured Surtseyjardufl sea-state statistics to test scaled
%   harvester designs under synthetic irregular imposed-base motion.
%
% Scope:
%   This is not a full deployed-buoy hydrodynamic prediction. The validated
%   harvester model takes imposed base motion y_base(t), so this script uses
%   the wave-follower assumption y_base(t)=eta(t) by default. The mapping can
%   be replaced by a buoy heave RAO when a validated buoy model is available.
%
% Workflow:
%   1) Read Surtseyjardufl NetCDF sea-state data (VAVH = Hs, VTZA = Tz).
%   2) Build an Hs-Tz occurrence table and representative sea states.
%   3) Run a linear spectral screen over a broad design grid.
%   4) Add earlier sinusoidal candidates as anchor cases.
%   5) Run nonlinear time-domain simulations on the reduced candidate list.
%   6) Run a small extreme imposed-base stroke/current sanity check.
%   7) Optionally rerun finalists with longer records, more seeds, and a
%      denser load grid.
%
% Required repository-relative files:
%   simulator/old_versions/simulate_scaled_harvester.m
%   simulator/helpers/
%   ../data/pde_fields/field_PDE_case_A_coil_window.csv/json
%   ../data/sea_state/AR_TS_MO_Surtseyjardufl.nc
%   ../results/01_S1_linked_mass_sinusoid/top_scaled_candidates.csv
%   ../results/02_S2_independent_mass_sinusoid/final_candidates_long_reruns.csv
%   ../results/03_S3_long_period_sinusoid/final_candidates_long_reruns.csv
%
% Output folder:
%   ../results/04_O1_power_first_ocean/run_YYYYMMDD_HHMMSS/
% =====================================================================

close all; clc;
scriptStart = tic;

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

cfg = default_config_ocean_v4(scriptDir);

if ~exist(cfg.paths.outputDir, 'dir'); mkdir(cfg.paths.outputDir); end
cfg.paths.runtimeLogPath = fullfile(cfg.paths.outputDir, 'runtime_log.txt');
cfg.paths.nonlinearScreenCsv = fullfile(cfg.paths.outputDir, 'nonlinear_screen_results_incremental.csv');
cfg.paths.finalRerunCsv      = fullfile(cfg.paths.outputDir, 'final_rerun_results_incremental.csv');
cfg.paths.extremeCheckCsv    = fullfile(cfg.paths.outputDir, 'extreme_check_results_incremental.csv');

assert_file_exists(fullfile(scriptDir, 'simulator', 'old_versions', 'simulate_scaled_harvester.m'), ...
    'simulate_scaled_harvester.m not found at simulator/old_versions/simulate_scaled_harvester.m.');
if ~cfg.execution.finalOnlyFromPreviousRun
    assert_file_exists(cfg.paths.waveNcPath, ...
        'Surtseyjardufl NetCDF file was not found. Update cfg.paths.waveNcPath.');
end
assert_file_exists(fullfile(cfg.paths.pdeFieldDir, 'field_PDE_case_A_coil_window.csv'), ...
    'PDE field CSV was not found. Update cfg.paths.pdeFieldDir.');
assert_file_exists(fullfile(cfg.paths.pdeFieldDir, 'field_PDE_case_A_coil_window.json'), ...
    'PDE field JSON was not found. Update cfg.paths.pdeFieldDir.');

emCalib = read_json_if_exists(cfg.paths.emCalibrationJson);
cvCalib = read_json_if_exists(cfg.paths.coupledSummaryJson);
cfg = inherit_validated_parameters(cfg, emCalib, cvCalib);

write_text_file(fullfile(cfg.paths.outputDir, 'sweep_ocean_v4_config.json'), ...
    jsonencode(cfg, 'PrettyPrint', true));

log_msg(cfg, '========== SCALED DESIGN OCEAN SWEEP v4 START ==========', true);
print_header(cfg);

%% =================================================================== %%
%%   STAGES 0--4 OR FINAL-ONLY RESUME                                  %%
%% =================================================================== %%
if cfg.execution.finalOnlyFromPreviousRun
    log_msg(cfg, '========== FINAL-ONLY RESUME MODE ==========', true);
    [seaRaw, seaBins, seaStates, Tspec, TnewCand, ToldCand, TallCand, Tnl, TnlAgg, Textreme, TextremeAgg] = ...
        load_final_only_resume_inputs(cfg);
    log_msg(cfg, sprintf('Loaded previous run from: %s', cfg.paths.resumeFromOutputDir), true);
    log_msg(cfg, sprintf('Loaded representative sea states: %d', height(seaStates)), true);
    log_msg(cfg, sprintf('Loaded candidates: %d', height(TallCand)), true);
    log_msg(cfg, sprintf('Loaded nonlinear aggregate rows: %d', height(TnlAgg)), true);
else
%% =================================================================== %%
%%   STAGE 0: READ AND CONDENSE SEA STATES                             %%
%% =================================================================== %%
log_msg(cfg, '========== STAGE 0: SEA-STATE PROCESSING ==========', true);
seaRaw = read_surtseyjardufl_nc(cfg);
writetable(seaRaw, fullfile(cfg.paths.outputDir, 'sea_state_raw_qc_filtered.csv'));

[seaBins, seaStates] = build_representative_sea_states(cfg, seaRaw);
writetable(seaBins,   fullfile(cfg.paths.outputDir, 'sea_state_occurrence_bins.csv'));
writetable(seaStates, fullfile(cfg.paths.outputDir, 'sea_state_representatives.csv'));

log_msg(cfg, sprintf('QC-filtered sea-state samples: %d', height(seaRaw)), true);
log_msg(cfg, sprintf('Occurrence bins: %d', height(seaBins)), true);
log_msg(cfg, sprintf('Representative sea states: %d', height(seaStates)), true);
log_msg(cfg, sprintf('Representative weights sum: %.6f', sum(seaStates.rep_weight)), true);

%% =================================================================== %%
%%   STAGE 1: CHEAP LINEAR/SPECTRAL SCREEN                             %%
%% =================================================================== %%
log_msg(cfg, '========== STAGE 1: CHEAP SPECTRAL SCREEN ==========', true);
specTic = tic;
Tspec = run_spectral_screen(cfg, seaStates);
writetable(Tspec, fullfile(cfg.paths.outputDir, 'spectral_screen_all_loads.csv'));

TspecBest = select_best_spectral_loads(Tspec);
writetable(TspecBest, fullfile(cfg.paths.outputDir, 'spectral_screen_best_load_per_design.csv'));

TnewCand = build_candidates_from_spectral_screen(cfg, TspecBest);
writetable(TnewCand, fullfile(cfg.paths.outputDir, 'new_candidates_from_spectral_screen.csv'));
TshortSummary = summarize_candidate_shortlist(TnewCand);
writetable(TshortSummary, fullfile(cfg.paths.outputDir, 'candidate_shortlist_summary.csv'));

log_msg(cfg, sprintf('Spectral screen finished in %s.', format_duration(toc(specTic))), true);
log_msg(cfg, sprintf('Spectral rows: %d, best-load rows: %d, new candidates kept: %d', ...
    height(Tspec), height(TspecBest), height(TnewCand)), true);

%% =================================================================== %%
%%   STAGE 2: ADD OLD SWEEP ANCHORS                                    %%
%% =================================================================== %%
log_msg(cfg, '========== STAGE 2: PRIOR-SWEEP ANCHOR CANDIDATES ==========', true);
ToldCand = read_prior_anchor_candidates(cfg);
writetable(ToldCand, fullfile(cfg.paths.outputDir, 'prior_anchor_candidates.csv'));

TallCand = combine_and_deduplicate_candidates(cfg, TnewCand, ToldCand);
writetable(TallCand, fullfile(cfg.paths.outputDir, 'all_ocean_candidates.csv'));
log_msg(cfg, sprintf('Old anchor candidates kept: %d', height(ToldCand)), true);
log_msg(cfg, sprintf('Total deduplicated candidates for nonlinear screen: %d', height(TallCand)), true);

if cfg.execution.prebuildPdeCaches
    log_msg(cfg, 'Prebuilding PDE caches for candidate coil counts...', true);
    prebuild_pde_caches_for_candidates(cfg, TallCand);
end

%% =================================================================== %%
%%   STAGE 3: NONLINEAR IRREGULAR-WAVE SCREEN                          %%
%% =================================================================== %%
log_msg(cfg, '========== STAGE 3: NONLINEAR IRREGULAR-WAVE SCREEN ==========', true);
if isfile(cfg.paths.nonlinearScreenCsv); delete(cfg.paths.nonlinearScreenCsv); end
screenTic = tic;
Tnl = run_nonlinear_stage(cfg, TallCand, seaStates, "screen");
writetable(Tnl, fullfile(cfg.paths.outputDir, 'nonlinear_screen_results.csv'));

TnlAgg = aggregate_ocean_results(cfg, Tnl, "screen");
writetable(TnlAgg, fullfile(cfg.paths.outputDir, 'nonlinear_screen_ocean_weighted_summary.csv'));
log_msg(cfg, sprintf('Nonlinear screen finished in %s.', format_duration(toc(screenTic))), true);
log_msg(cfg, sprintf('Nonlinear screen rows: %d, aggregate candidates: %d', height(Tnl), height(TnlAgg)), true);

%% =================================================================== %%
%%   STAGE 4: EXTREME IMPOSED-BASE STROKE/CURRENT CHECK                %%
%% =================================================================== %%
if cfg.extreme.runExtremeCheck
    log_msg(cfg, '========== STAGE 4: EXTREME IMPOSED-BASE CHECK ==========', true);
    if isfile(cfg.paths.extremeCheckCsv); delete(cfg.paths.extremeCheckCsv); end

    TextremeStates = build_extreme_sea_states(cfg);
    writetable(TextremeStates, fullfile(cfg.paths.outputDir, 'extreme_check_sea_states.csv'));

    TextremeCand = select_extreme_check_candidates(cfg, TnlAgg, TallCand);
    writetable(TextremeCand, fullfile(cfg.paths.outputDir, 'extreme_check_candidates.csv'));
    log_msg(cfg, sprintf('Extreme-check candidates: %d, sea states: %d', ...
        height(TextremeCand), height(TextremeStates)), true);

    extremeTic = tic;
    Textreme = run_nonlinear_stage(cfg, TextremeCand, TextremeStates, "extreme");
    writetable(Textreme, fullfile(cfg.paths.outputDir, 'extreme_check_results.csv'));

    TextremeAgg = aggregate_ocean_results(cfg, Textreme, "extreme");
    writetable(TextremeAgg, fullfile(cfg.paths.outputDir, 'extreme_check_summary.csv'));
    write_text_file(fullfile(cfg.paths.outputDir, 'extreme_check_readme.txt'), ...
        ['Extreme-check sea states are imposed-base stress cases with uniform weights. ' ...
         'Do not quote ocean_weighted_power_W from the extreme summary as an annual or occurrence-weighted power estimate. ' ...
         'Use the stroke, rod-margin, stop-violation, and current metrics as pass/fail diagnostics.']);
    log_msg(cfg, sprintf('Extreme check finished in %s.', format_duration(toc(extremeTic))), true);
else
    Textreme = table(); %#ok<NASGU>
    TextremeAgg = table();
    log_msg(cfg, 'Extreme check disabled by cfg.extreme.runExtremeCheck = false.', true);
end


end

%% =================================================================== %%
%%   STAGE 5: OPTIONAL FINAL RERUN                                     %%
%% =================================================================== %%
if cfg.execution.finalOnlyFromPreviousRun && ~cfg.final.runFinalRerun
    error('finalOnlyFromPreviousRun is true, but cfg.final.runFinalRerun is false. Enable cfg.final.runFinalRerun to run final-only mode.');
end

if cfg.final.runFinalRerun
    log_msg(cfg, '========== STAGE 5: FINAL RERUN OF OCEAN CANDIDATES ==========', true);
    if isfile(cfg.paths.finalRerunCsv); delete(cfg.paths.finalRerunCsv); end

    TfinalCand = select_final_rerun_candidates(cfg, TnlAgg, TallCand);
    writetable(TfinalCand, fullfile(cfg.paths.outputDir, 'final_rerun_candidates.csv'));
    log_msg(cfg, sprintf('Final rerun candidates: %d', height(TfinalCand)), true);

    finalTic = tic;
    Tfinal = run_nonlinear_stage(cfg, TfinalCand, seaStates, "final");
    writetable(Tfinal, fullfile(cfg.paths.outputDir, 'final_rerun_results.csv'));

    TfinalAgg = aggregate_ocean_results(cfg, Tfinal, "final");
    writetable(TfinalAgg, fullfile(cfg.paths.outputDir, 'final_rerun_ocean_weighted_summary.csv'));
    log_msg(cfg, sprintf('Final rerun finished in %s.', format_duration(toc(finalTic))), true);
else
    Tfinal = table(); %#ok<NASGU>
    TfinalAgg = table();
    log_msg(cfg, 'Final rerun disabled by cfg.final.runFinalRerun = false.', true);
end

%% =================================================================== %%
%%   FINAL SUMMARY                                                     %%
%% =================================================================== %%
summary = struct();
summary.total_runtime_s = toc(scriptStart);
summary.total_runtime_text = format_duration(summary.total_runtime_s);
summary.n_sea_samples = height(seaRaw);
summary.n_sea_bins = height(seaBins);
summary.n_representative_sea_states = height(seaStates);
summary.n_spectral_rows = height(Tspec);
summary.n_new_candidates = height(TnewCand);
summary.n_old_anchor_candidates = height(ToldCand);
summary.n_nonlinear_candidates = height(TallCand);
summary.n_nonlinear_rows = height(Tnl);
if exist('Textreme', 'var')
    summary.n_extreme_rows = height(Textreme);
end
if exist('TextremeAgg', 'var') && ~isempty(TextremeAgg)
    summary.n_extreme_candidates = height(TextremeAgg);
    summary.extreme_any_stroke_violation = any(TextremeAgg.any_stroke_violation);
    summary.extreme_any_current_violation = any(TextremeAgg.any_current_violation);
end
if ~isempty(TnlAgg)
    summary.best_screen_candidate = char(TnlAgg.candidateID(1));
    summary.best_screen_weighted_power_W = TnlAgg.ocean_weighted_power_W(1);
end
if exist('TfinalAgg', 'var') && ~isempty(TfinalAgg)
    summary.best_final_candidate = char(TfinalAgg.candidateID(1));
    summary.best_final_weighted_power_W = TfinalAgg.ocean_weighted_power_W(1);
end
write_text_file(fullfile(cfg.paths.outputDir, 'sweep_ocean_v4_summary.json'), ...
    jsonencode(summary, 'PrettyPrint', true));
write_text_file(fullfile(cfg.paths.outputDir, 'runtime_summary.txt'), ...
    sprintf('Total runtime: %s\nOutput folder: %s\n', summary.total_runtime_text, cfg.paths.outputDir));

log_msg(cfg, '========== SCALED DESIGN OCEAN SWEEP v4 FINISHED ==========', true);
log_msg(cfg, sprintf('Total runtime: %s', summary.total_runtime_text), true);
log_msg(cfg, sprintf('Output folder: %s', cfg.paths.outputDir), true);
end

%% ===================================================================== %%
%%                              CONFIG                                   %%
%% ===================================================================== %%
function cfg = default_config_ocean_v4(scriptDir)
cfg = struct();

cfg.paths.scriptDir = scriptDir;
cfg.paths.outputBaseDir = fullfile(scriptDir, '..', 'results', '04_O1_power_first_ocean');
cfg.paths.outputDir = fullfile(cfg.paths.outputBaseDir, ['run_' datestr(now, 'yyyymmdd_HHMMSS')]);
cfg.paths.waveNcPath = fullfile(scriptDir, '..', 'data', 'sea_state', 'AR_TS_MO_Surtseyjardufl.nc');
cfg.paths.emCalibrationJson = fullfile(scriptDir, '..', 'results', '00_model_calibration', '01_em_replay', 'em_replay_calibration.json');
cfg.paths.coupledSummaryJson = fullfile(scriptDir, '..', 'results', '00_model_calibration', '02_coupled_validation_final_cycle_resolved', 'coupled_validation_summary.json');
cfg.paths.pdeFieldDir = fullfile(scriptDir, '..', 'data', 'pde_fields');
cfg.paths.pdeCacheFolder = fullfile(cfg.paths.outputDir, 'pde_cache');
cfg.paths.priorExtractDir = fullfile(cfg.paths.outputDir, '_prior_sweep_extracts');
% For final-only resume mode, set cfg.execution.finalOnlyFromPreviousRun = true
% and point this to a completed run folder containing:
%   sea_state_representatives.csv
%   all_ocean_candidates.csv
%   nonlinear_screen_ocean_weighted_summary.csv
cfg.paths.resumeFromOutputDir = ''; % e.g. fullfile(cfg.paths.outputBaseDir, 'run_YYYYMMDD_HHMMSS')

% Sea-state QC and binning.
cfg.sea.acceptedQcFlags = [1 2];        % good and probably-good data
cfg.sea.HsRange_m = [0.05 25];
cfg.sea.TzRange_s = [2 25];
cfg.sea.HsBinEdges_m = [0 0.5 1:1:16 20 25];
cfg.sea.TzBinEdges_s = [2:1:16 18 20 25];
cfg.sea.nRepresentativeStates = 10;
cfg.sea.nTopFrequencyBins = 5;
cfg.sea.nTopEnergyBins = 5;
cfg.sea.nExtremeBins = 3;
cfg.sea.minExtremeBinProbability = 0.001;

% Wave synthesis. The file contains Hs/Tz sea-state statistics, not raw
% heave. Use synthetic spectra and the wave-follower assumption.
cfg.wave.spectrumType = "bretschneider";   % "bretschneider" or "jonswap"
cfg.wave.gammaJonswap = 3.3;
cfg.wave.Tp_over_Tz = 1.286;               % configurable; used to infer Tp from Tz
cfg.wave.fMin_Hz = 0.025;
cfg.wave.fMax_Hz = 0.50;
cfg.wave.nFreq = 900;
cfg.wave.baseMotionScale = 1.0;            % y_base = scale * eta or RAO-filtered eta
cfg.wave.baseMotionModel = "wave_follower";     % "wave_follower" or "lowpass_rao"
cfg.wave.buoyHeaveFn_Hz = 0.50;           % only used for lowpass_rao sensitivity runs
cfg.wave.buoyHeaveZeta = 0.30;            % only used for lowpass_rao sensitivity runs
% The selected wave/base-motion model is written into all result tables so
% wave-follower and assumed-RAO sensitivity runs can be compared safely.
cfg.wave.removeMean = true;
cfg.wave.rescaleToHs = true;               % rescale synthetic record to target base-motion variance

% Broad cheap spectral screen.
cfg.sweep.nCoilsGrid  = [3 6 9 12 18 24];
cfg.sweep.massGrid_kg = [20 30 40];
cfg.sweep.fnGrid_Hz   = [0.10 0.125 0.15 0.167 0.20 0.25];
cfg.sweep.RloadGrid_spectral_Ohm = logspace(log10(4), log10(180), 10);
cfg.scenarios = struct( ...
    'name',  {'baseline', 'modest_combined'}, ...
    'FcMul', {1.00,       0.25}, ...
    'emMul', {1.00,       1.50});

% Spectral-screen approximations. These are only for candidate triage.
cfg.screen.Kemf_ref_3coil_Vs_per_m = 14.34;
cfg.screen.qpp_from_qrms_factor = 5.5;     % conservative irregular-wave peak-to-peak estimate for screening
% Shortlist strategy. Do not hard-delete large-stroke candidates, but do
% not allow huge-rod high-power designs to dominate the nonlinear budget.
% The quota rows are selected after choosing the best load per design.
cfg.screen.keepTopN = 24;                 % used only if quota shortlist is disabled
cfg.screen.keepPerScenario = 8;           % used only if quota shortlist is disabled
cfg.screen.keepOldAnchorsPerSource = 5;
cfg.screen.useRodLengthQuotaShortlist = true;
cfg.screen.rodLengthQuotaEdges_m = [0 1.80 2.50 4.00 inf];
cfg.screen.rodLengthQuotaCounts = [15 10 10 5];
cfg.screen.rodLengthQuotaLabels = [ ...
    "packaged_le_1p8m", ...
    "near_1p8_to_2p5m", ...
    "aggressive_2p5_to_4m", ...
    "very_large_gt_4m"];
cfg.screen.keepTopUnconstrained = 5;      % always include a few highest-power references

% Nonlinear screen: fixed load from spectral screen, two seeds.
cfg.nonlinearScreen.dt_s = 0.006;
cfg.nonlinearScreen.evalTime_s = 192;
cfg.nonlinearScreen.warmupTime_s = 96;
cfg.nonlinearScreen.nSeeds = 2;
cfg.nonlinearScreen.useLoadSearch = false;
cfg.nonlinearScreen.R_load_range_Ohm = logspace(log10(6), log10(120), 5);

% Final rerun: top few candidates, more seeds, load search. Disabled by
% default for the first ocean-screen run; enable after the screen looks sane.
cfg.final.runFinalRerun = false;
cfg.final.nTopCandidates = 8;
cfg.final.dt_s = 0.005;
cfg.final.evalTime_s = 384;
cfg.final.warmupTime_s = 192;
cfg.final.nSeeds = 3;
cfg.final.useLoadSearch = true;
cfg.final.R_load_range_Ohm = logspace(log10(4), log10(180), 9);

% Extreme imposed-base stroke/current sanity check. These cases are not
% included in the annual/ocean-weighted power estimate. They are pass/fail
% stress cases for the strongest candidates from the nonlinear screen.
cfg.extreme.runExtremeCheck = true;
cfg.extreme.nTopCandidates = 8;
cfg.extreme.Hs_m = [11.3 13.3 14.9];
cfg.extreme.Tz_s = [8.0 9.5 11.0];
cfg.extreme.useFullHsTzGrid = true;          % true = test every Hs/Tz combination
cfg.extreme.dt_s = 0.006;
cfg.extreme.evalTime_s = 192;
cfg.extreme.warmupTime_s = 96;
cfg.extreme.nSeeds = 2;
cfg.extreme.useLoadSearch = false;
cfg.extreme.R_load_range_Ohm = cfg.nonlinearScreen.R_load_range_Ohm;

% Limits and geometry.
cfg.limits.packagingLimit_m = 1.80;
cfg.limits.targetPower_W = 10.0;
cfg.limits.maxCoilCurrent_A = 5.0;
cfg.design.coilPitch_m = 0.030;
cfg.design.coilActiveLength_m = 0.027;
cfg.design.endMargin_m = 0.05;
cfg.design.k3_N_per_m3 = 0.0;
cfg.design.foldCoilOffsetsForPeriodicPde = true;
cfg.design.prototypeNCoils = 3;
cfg.design.prototypeCarriageLength_m = 0.14;
cfg.design.nonActiveStructureMargin_m = ...
    cfg.design.prototypeCarriageLength_m - ...
    (cfg.design.coilActiveLength_m + (cfg.design.prototypeNCoils - 1)*cfg.design.coilPitch_m);

cfg.coil.turnsPerCoil = 800;
cfg.coil.coilID_mm = 29.2;
cfg.coil.coilOD_mm = 45.8;
cfg.coil.coilActiveLength_mm = 27.0;
cfg.coil.coilRadialLayers = 16;
cfg.coil.coilAxialTurnsPerLayer = 50;
cfg.coil.magneticPeriod_m = 0.060;

% Validated baseline values. JSON files override these where possible.
cfg.validated.Rcoil_per_branch_Ohm = 10.2;
cfg.validated.Rshunt_Ohm = 0.2;
cfg.validated.RleadContact_Ohm = 0.0;
cfg.validated.emScaleFactor = 0.951718469606969;
cfg.validated.coilConnection_default = 'parallel_exact';
cfg.validated.pdeModelMode = 'periodic_window';
cfg.validated.c_visc_Ns_per_m = 3.40;
cfg.validated.Fc_N = 0.95;
cfg.validated.m_ref_kg = 6.5;
cfg.validated.carriageLength_ref_m = 0.14;

% Execution.
cfg.execution.useParallel = true;
cfg.execution.numWorkers = 8;
cfg.execution.prebuildPdeCaches = true;
cfg.execution.randomBaseSeed = 42177;
cfg.execution.figureDPI = 200;
% Resume switch. Leave false for a full ocean sweep. Set true only after a
% previous run has completed the nonlinear screen and you want to run the
% expensive final rerun without repeating Stages 0--4.
cfg.execution.finalOnlyFromPreviousRun = false;
end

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
%%                         SEA-STATE PROCESSING                          %%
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
    % If QC flags are absent, rely on numeric range filtering only.
end

valid = qcOK & isfinite(Hs) & isfinite(Tz) & ...
    Hs >= cfg.sea.HsRange_m(1) & Hs <= cfg.sea.HsRange_m(2) & ...
    Tz >= cfg.sea.TzRange_s(1) & Tz <= cfg.sea.TzRange_s(2);

% Some Copernicus files use QC=0 for no QC performed. If the strict filter
% is unexpectedly empty, fall back to numeric filtering rather than failing.
if nnz(valid) < 100
    valid = isfinite(Hs) & isfinite(Tz) & ...
        Hs >= cfg.sea.HsRange_m(1) & Hs <= cfg.sea.HsRange_m(2) & ...
        Tz >= cfg.sea.TzRange_s(1) & Tz <= cfg.sea.TzRange_s(2);
end

Hs = Hs(valid);
Tz = Tz(valid);
timeDays = timeDays(valid);
timeUTC = datetime(1950,1,1,0,0,0,'TimeZone','UTC') + days(timeDays);
monthNum = month(timeUTC);
season = strings(size(Hs));
season(ismember(monthNum, [12 1 2])) = "winter";
season(ismember(monthNum, [3 4 5]))  = "spring";
season(ismember(monthNum, [6 7 8]))  = "summer";
season(ismember(monthNum, [9 10 11])) = "autumn";

T = table(timeUTC(:), Hs(:), Tz(:), monthNum(:), season(:), ...
    'VariableNames', {'timeUTC','Hs_m','Tz_s','month','season'});
end

function x = replace_fill_values(ncPath, varName, x)
try
    fv = double(ncreadatt(ncPath, varName, '_FillValue'));
    x(abs(x - fv) < abs(fv)*1e-6) = NaN;
catch
end
x(abs(x) > 1e20) = NaN;
end

function [binT, repT] = build_representative_sea_states(cfg, seaRaw)
Hs = seaRaw.Hs_m;
Tz = seaRaw.Tz_s;
HsBin = discretize(Hs, cfg.sea.HsBinEdges_m);
TzBin = discretize(Tz, cfg.sea.TzBinEdges_s);
valid = ~isnan(HsBin) & ~isnan(TzBin);
HsBin = HsBin(valid);
TzBin = TzBin(valid);

nHs = numel(cfg.sea.HsBinEdges_m) - 1;
nTz = numel(cfg.sea.TzBinEdges_s) - 1;
lin = sub2ind([nHs nTz], HsBin, TzBin);
[counts, ~, g] = unique(lin);
countVals = accumarray(g, 1);
[hb, tb] = ind2sub([nHs nTz], counts);

HsCenter = 0.5*(cfg.sea.HsBinEdges_m(hb).' + cfg.sea.HsBinEdges_m(hb+1).');
TzCenter = 0.5*(cfg.sea.TzBinEdges_s(tb).' + cfg.sea.TzBinEdges_s(tb+1).');
prob = countVals ./ sum(countVals);
energyProxy = prob .* (HsCenter.^2) .* TzCenter;

binT = table((1:numel(countVals)).', hb(:), tb(:), HsCenter(:), TzCenter(:), ...
    countVals(:), prob(:), energyProxy(:), ...
    'VariableNames', {'bin_id','Hs_bin_index','Tz_bin_index','Hs_center_m','Tz_center_s', ...
    'count','probability','energy_proxy'});
binT = sortrows(binT, 'probability', 'descend');

% Candidate representatives from frequency, energy proxy, and extremes.
idx = [];
[~, ixFreq] = sort(binT.probability, 'descend');
idx = [idx; ixFreq(1:min(cfg.sea.nTopFrequencyBins, numel(ixFreq)))]; %#ok<AGROW>
[~, ixEnergy] = sort(binT.energy_proxy, 'descend');
idx = [idx; ixEnergy(1:min(cfg.sea.nTopEnergyBins, numel(ixEnergy)))]; %#ok<AGROW>
extremeMask = binT.probability >= cfg.sea.minExtremeBinProbability;
extremeCand = find(extremeMask);
[~, ixExtremeLocal] = sort(binT.Hs_center_m(extremeCand), 'descend');
extremeIdx = extremeCand(ixExtremeLocal(1:min(cfg.sea.nExtremeBins, numel(ixExtremeLocal))));
idx = [idx; extremeIdx(:)]; %#ok<AGROW>
idx = unique(idx, 'stable');

% If too many candidates, rank by combined normalized score.
if numel(idx) > cfg.sea.nRepresentativeStates
    sub = binT(idx, :);
    pScore = normalize01(sub.probability);
    eScore = normalize01(sub.energy_proxy);
    hScore = normalize01(sub.Hs_center_m);
    score = pScore + eScore + 0.25*hScore;
    [~, ord] = sort(score, 'descend');
    idx = idx(ord(1:cfg.sea.nRepresentativeStates));
end

% If too few, fill with remaining high-probability bins.
if numel(idx) < cfg.sea.nRepresentativeStates
    allIdx = (1:height(binT)).';
    add = setdiff(allIdx, idx, 'stable');
    idx = [idx; add(1:min(cfg.sea.nRepresentativeStates-numel(idx), numel(add)))];
end

sel = binT(idx, :);
scaleHs = max(std(binT.Hs_center_m), 0.5);
scaleTz = max(std(binT.Tz_center_s), 1.0);
D = zeros(height(binT), height(sel));
for j = 1:height(sel)
    D(:,j) = ((binT.Hs_center_m - sel.Hs_center_m(j))./scaleHs).^2 + ...
             ((binT.Tz_center_s - sel.Tz_center_s(j))./scaleTz).^2;
end
[~, nearest] = min(D, [], 2);

repRows = cell(height(sel),1);
for j = 1:height(sel)
    m = nearest == j;
    w = binT.probability(m);
    if sum(w) <= 0
        HsRep = sel.Hs_center_m(j);
        TzRep = sel.Tz_center_s(j);
        repWeight = sel.probability(j);
    else
        HsRep = sum(w .* binT.Hs_center_m(m)) / sum(w);
        TzRep = sum(w .* binT.Tz_center_s(m)) / sum(w);
        repWeight = sum(w);
    end
    repRows{j} = struct( ...
        'sea_state_id', sprintf('SS%02d', j), ...
        'Hs_m', HsRep, ...
        'Tz_s', TzRep, ...
        'Tp_s', cfg.wave.Tp_over_Tz * TzRep, ...
        'rep_weight', repWeight, ...
        'source_bin_id', sel.bin_id(j), ...
        'source_bin_probability', sel.probability(j), ...
        'assigned_bin_count', nnz(m), ...
        'assigned_probability_sum', repWeight);
end
repT = struct2table(vertcat(repRows{:}));
repT.rep_weight = repT.rep_weight ./ sum(repT.rep_weight);
repT = sortrows(repT, {'Hs_m','Tz_s'});
repT.sea_state_id = string(arrayfun(@(i) sprintf('SS%02d', i), (1:height(repT)).', 'UniformOutput', false));
end

function y = normalize01(x)
x = double(x);
if max(x) > min(x)
    y = (x - min(x)) ./ (max(x) - min(x));
else
    y = zeros(size(x));
end
end

%% ===================================================================== %%
%%                         SPECTRAL SCREEN                               %%
%% ===================================================================== %%
function T = run_spectral_screen(cfg, seaStates)
seaSpec = precompute_sea_state_spectra(cfg, seaStates);
nC = numel(cfg.sweep.nCoilsGrid);
nM = numel(cfg.sweep.massGrid_kg);
nF = numel(cfg.sweep.fnGrid_Hz);
nS = numel(cfg.scenarios);
nR = numel(cfg.sweep.RloadGrid_spectral_Ohm);
nTot = nC*nM*nF*nS*nR;
rows = cell(nTot, 1);

idx = 0;
for iC = 1:nC
    for iM = 1:nM
        for iF = 1:nF
            for iS = 1:nS
                for iR = 1:nR
                    idx = idx + 1;
                    nCoils = cfg.sweep.nCoilsGrid(iC);
                    mass_kg = cfg.sweep.massGrid_kg(iM);
                    fn_Hz = cfg.sweep.fnGrid_Hz(iF);
                    sc = cfg.scenarios(iS);
                    Rload = cfg.sweep.RloadGrid_spectral_Ohm(iR);
                    rows{idx} = spectral_metric_for_design_load(cfg, seaStates, seaSpec, ...
                        nCoils, mass_kg, fn_Hz, sc, Rload, idx, nTot);
                end
            end
        end
    end
end
T = struct2table(vertcat(rows{:}));
T = sortrows(T, 'ocean_weighted_power_est_W', 'descend');
end

function seaSpec = precompute_sea_state_spectra(cfg, seaStates)
f = linspace(cfg.wave.fMin_Hz, cfg.wave.fMax_Hz, cfg.wave.nFreq).';
Sbase = zeros(numel(f), height(seaStates));
for iSea = 1:height(seaStates)
    Hs = seaStates.Hs_m(iSea);
    Tp = cfg.wave.Tp_over_Tz * seaStates.Tz_s(iSea);
    Seta = wave_spectrum_density(cfg, f, Hs, Tp);
    Seta = rescale_spectrum_to_Hs(f, Seta, Hs);
    Sbase(:, iSea) = base_motion_spectrum(cfg, f, Seta);
end
seaSpec = struct();
seaSpec.f = f;
seaSpec.w = 2*pi*f;
seaSpec.Sbase = Sbase;
end

function row = spectral_metric_for_design_load(cfg, seaStates, seaSpec, nCoils, mass_kg, fn_Hz, scenario, Rload, idx, nTot)
f = seaSpec.f; %#ok<NASGU>
w = seaSpec.w;
k = mass_kg * (2*pi*fn_Hz)^2;
carriageLength_m = carriage_length_from_ncoils(cfg, nCoils);
availableStroke_m = cfg.limits.packagingLimit_m - carriageLength_m - 2*cfg.design.endMargin_m;

% Crude electrical approximation used only for screening.
nScale = double(nCoils) / cfg.design.prototypeNCoils;
Kemf = cfg.screen.Kemf_ref_3coil_Vs_per_m * nScale * scenario.emMul;
Rcoil_eff = cfg.validated.Rcoil_per_branch_Ohm / max(nScale, eps);
Rseries = Rload + cfg.validated.Rshunt_Ohm + cfg.validated.RleadContact_Ohm + Rcoil_eff;
c_em_total = Kemf^2 / max(Rseries, 1e-9);
load_fraction = Rload / max(Rseries, 1e-9);
c_em_load = c_em_total * load_fraction;

Psum = 0;
qppMax = 0;
vrmsWeighted = 0;
for iSea = 1:height(seaStates)
    Tz = seaStates.Tz_s(iSea);
    Sbase = seaSpec.Sbase(:, iSea);

    % First pass without Coulomb-equivalent damping.
    c0 = cfg.validated.c_visc_Ns_per_m + c_em_total;
    Hq0 = (mass_kg .* w.^2) ./ (k - mass_kg.*w.^2 + 1i*c0.*w);
    qRms0 = sqrt(max(trapz(f, abs(Hq0).^2 .* Sbase), 0));
    qpp0 = cfg.screen.qpp_from_qrms_factor * qRms0;
    Xamp = max(0.5*qpp0, 1e-4);
    omegaRef = 2*pi / max(Tz, 1e-6);
    cCoul = 4 * (cfg.validated.Fc_N * scenario.FcMul) / (pi * omegaRef * Xamp);

    % Second pass with rough Coulomb equivalent damping.
    c = cfg.validated.c_visc_Ns_per_m + c_em_total + cCoul;
    Hq = (mass_kg .* w.^2) ./ (k - mass_kg.*w.^2 + 1i*c.*w);
    vRms = sqrt(max(trapz(f, (w.^2) .* abs(Hq).^2 .* Sbase), 0));
    qRms = sqrt(max(trapz(f, abs(Hq).^2 .* Sbase), 0));
    qpp = cfg.screen.qpp_from_qrms_factor * qRms;
    P = c_em_load * vRms^2;

    Psum = Psum + seaStates.rep_weight(iSea) * P;
    vrmsWeighted = vrmsWeighted + seaStates.rep_weight(iSea) * vRms;
    qppMax = max(qppMax, qpp);
end

row = struct();
row.spectral_index = idx;
row.spectral_nTotal = nTot;
row.source = "spectral_grid";
row.wave_model = string(cfg.wave.baseMotionModel);
row.buoy_rao_fn_Hz = double(cfg.wave.buoyHeaveFn_Hz);
row.buoy_rao_zeta = double(cfg.wave.buoyHeaveZeta);
row.wave_fMin_Hz = double(cfg.wave.fMin_Hz);
row.wave_fMax_Hz = double(cfg.wave.fMax_Hz);
row.wave_spectrum_type = string(cfg.wave.spectrumType);
row.scenario = string(scenario.name);
row.nCoils = double(nCoils);
row.mass_kg = double(mass_kg);
row.fn_target_Hz = double(fn_Hz);
row.carriageLength_m = carriageLength_m;
row.FcMul = double(scenario.FcMul);
row.emMul = double(scenario.emMul);
row.R_load_est_Ohm = double(Rload);
row.ocean_weighted_power_est_W = Psum;
row.weighted_vrel_rms_est_mps = vrmsWeighted;
row.max_qpp_est_m = qppMax;
row.availableStroke_m = availableStroke_m;
row.stroke_util_est = qppMax / max(availableStroke_m, eps);
row.Lrod_required_est_m = carriageLength_m + qppMax + 2*cfg.design.endMargin_m;
row.rod_margin_est_m = cfg.limits.packagingLimit_m - row.Lrod_required_est_m;
row.c_em_total_est_Ns_per_m = c_em_total;
row.c_em_load_est_Ns_per_m = c_em_load;
end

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

function Sbase = base_motion_spectrum(cfg, f, Seta)
% Map surface-elevation spectrum to imposed base-motion spectrum.
% Default is wave follower: y_base = eta. The optional lowpass_rao mode is
% an assumed heave-response sensitivity, not a validated buoy model.
model = lower(string(cfg.wave.baseMotionModel));
if model == "lowpass_rao"
    H = buoy_heave_rao_abs(cfg, f);
    Sbase = (H.^2) .* Seta;
else
    Sbase = Seta;
end
Sbase = (cfg.wave.baseMotionScale.^2) .* Sbase;
end

function Habs = buoy_heave_rao_abs(cfg, f)
w = 2*pi*f(:);
wn = 2*pi*cfg.wave.buoyHeaveFn_Hz;
zeta = cfg.wave.buoyHeaveZeta;
H = (wn.^2) ./ (wn.^2 - w.^2 + 1i*(2*zeta*wn).*w);
Habs = abs(H);
Habs(~isfinite(Habs)) = 0;
end

function Tbest = select_best_spectral_loads(Tspec)
keys = compose('%s_N%d_M%.6g_FN%.6g_Fc%.6g_EM%.6g', string(Tspec.scenario), ...
    Tspec.nCoils, Tspec.mass_kg, Tspec.fn_target_Hz, Tspec.FcMul, Tspec.emMul);
[G, keyVals] = findgroups(keys);
rows = cell(max(G),1);
for g = 1:max(G)
    idx = find(G == g);
    [~, imax] = max(Tspec.ocean_weighted_power_est_W(idx));
    rows{g} = Tspec(idx(imax), :);
end
Tbest = vertcat(rows{:});
Tbest.design_key = keyVals;
Tbest = sortrows(Tbest, 'ocean_weighted_power_est_W', 'descend');
end

function Tcand = build_candidates_from_spectral_screen(cfg, TspecBest)
T = TspecBest;
rows = {};

if isfield(cfg.screen, 'useRodLengthQuotaShortlist') && cfg.screen.useRodLengthQuotaShortlist
    % Quota-based shortlist: keep good packaged candidates and a limited
    % number of large-stroke high-power references. This prevents the
    % nonlinear budget from being consumed entirely by impossible rod lengths.
    edges = cfg.screen.rodLengthQuotaEdges_m;
    counts = cfg.screen.rodLengthQuotaCounts;
    labels = cfg.screen.rodLengthQuotaLabels;

    for ib = 1:numel(counts)
        lo = edges(ib);
        hi = edges(ib+1);
        if ib == 1
            mask = T.Lrod_required_est_m <= hi;
        else
            mask = T.Lrod_required_est_m > lo & T.Lrod_required_est_m <= hi;
        end
        Tb = sortrows(T(mask,:), 'ocean_weighted_power_est_W', 'descend');
        nKeep = min(counts(ib), height(Tb));
        for i = 1:nKeep
            sourceLabel = string(sprintf('spectral_%s', char(labels(ib))));
            rows{end+1,1} = candidate_row_from_spectral(cfg, Tb(i,:), sourceLabel, labels(ib)); %#ok<AGROW>
        end
    end

    % Always retain a few highest-power unconstrained references. These are
    % useful to quantify the power/stroke trade-off, but duplicates are removed
    % below so they do not increase the candidate count if already selected.
    Tu = sortrows(T, 'ocean_weighted_power_est_W', 'descend');
    nUncon = min(cfg.screen.keepTopUnconstrained, height(Tu));
    for i = 1:nUncon
        rows{end+1,1} = candidate_row_from_spectral(cfg, Tu(i,:), ...
            "spectral_unconstrained_top", "unconstrained_top"); %#ok<AGROW>
    end
else
    % Original simple strategy: global top plus per-scenario top.
    Tglobal = sortrows(T, 'ocean_weighted_power_est_W', 'descend');
    for i = 1:min(cfg.screen.keepTopN, height(Tglobal))
        rows{end+1,1} = candidate_row_from_spectral(cfg, Tglobal(i,:), "spectral_top", "global_top"); %#ok<AGROW>
    end
    scens = unique(T.scenario, 'stable');
    for s = 1:numel(scens)
        Ts = sortrows(T(T.scenario == scens(s), :), 'ocean_weighted_power_est_W', 'descend');
        for i = 1:min(cfg.screen.keepPerScenario, height(Ts))
            rows{end+1,1} = candidate_row_from_spectral(cfg, Ts(i,:), "spectral_per_scenario", "per_scenario"); %#ok<AGROW>
        end
    end
end

if isempty(rows)
    Tcand = empty_candidate_table();
else
    Tcand = struct2table(vertcat(rows{:}));
    Tcand = dedupe_candidate_table(Tcand);
    Tcand = sortrows(Tcand, 'screen_power_est_W', 'descend');
    Tcand.candidateID = string(arrayfun(@(i) sprintf('OC%03d', i), (1:height(Tcand)).', 'UniformOutput', false));
end
end

function row = candidate_row_from_spectral(cfg, Trow, sourceLabel, shortlistClass)
if nargin < 4
    shortlistClass = "unspecified";
end
row = struct();
row.candidateID = "";
row.source = string(sourceLabel);
row.scenario = string(Trow.scenario);
row.nCoils = double(Trow.nCoils);
row.mass_kg = double(Trow.mass_kg);
row.fn_target_Hz = double(Trow.fn_target_Hz);
row.carriageLength_m = double(Trow.carriageLength_m);
row.FcMul = double(Trow.FcMul);
row.emMul = double(Trow.emMul);
row.c_visc_Ns_per_m = cfg.validated.c_visc_Ns_per_m;
row.Fc_N = cfg.validated.Fc_N * row.FcMul;
row.R_load_hint_Ohm = double(Trow.R_load_est_Ohm);
row.screen_power_est_W = double(Trow.ocean_weighted_power_est_W);
row.screen_stroke_util_est = double(Trow.stroke_util_est);
row.screen_rod_margin_est_m = double(Trow.rod_margin_est_m);
row.screen_Lrod_required_est_m = double(Trow.Lrod_required_est_m);
row.screen_availableStroke_est_m = double(Trow.availableStroke_m);
row.screen_shortlist_class = string(shortlistClass);
end

function Tsum = summarize_candidate_shortlist(Tcand)
if isempty(Tcand)
    Tsum = table();
    return;
end
classes = unique(Tcand.screen_shortlist_class, 'stable');
rows = cell(numel(classes), 1);
for i = 1:numel(classes)
    mask = Tcand.screen_shortlist_class == classes(i);
    rows{i} = struct( ...
        'screen_shortlist_class', classes(i), ...
        'n_candidates', sum(mask), ...
        'best_screen_power_est_W', max(Tcand.screen_power_est_W(mask), [], 'omitnan'), ...
        'min_screen_Lrod_required_est_m', min(Tcand.screen_Lrod_required_est_m(mask), [], 'omitnan'), ...
        'max_screen_Lrod_required_est_m', max(Tcand.screen_Lrod_required_est_m(mask), [], 'omitnan'));
end
Tsum = struct2table(vertcat(rows{:}));
end

%% ===================================================================== %%
%%                       PRIOR ANCHOR CANDIDATES                         %%
%% ===================================================================== %%
function Told = read_prior_anchor_candidates(cfg)
rows = {};
priorSpecs = { ...
    'v1', '01_S1_linked_mass_sinusoid', 'top_scaled_candidates.csv'; ...
    'v2', '02_S2_independent_mass_sinusoid', 'final_candidates_long_reruns.csv'; ...
    'v3', '03_S3_long_period_sinusoid', 'final_candidates_long_reruns.csv'};

if ~exist(cfg.paths.priorExtractDir, 'dir'); mkdir(cfg.paths.priorExtractDir); end

for i = 1:size(priorSpecs,1)
    tag = priorSpecs{i,1};
    folderName = priorSpecs{i,2};
    csvName = priorSpecs{i,3};
    folderPath = fullfile(cfg.paths.scriptDir, '..', 'results', folderName);
    csvPath = fullfile(folderPath, csvName);

    if ~isfile(csvPath)
        zipPath = fullfile(cfg.paths.scriptDir, '..', 'results', [folderName '.zip']);
        if isfile(zipPath)
            extractPath = fullfile(cfg.paths.priorExtractDir, folderName);
            if ~exist(extractPath, 'dir')
                unzip(zipPath, cfg.paths.priorExtractDir);
            end
            csvPath = fullfile(cfg.paths.priorExtractDir, folderName, csvName);
        end
    end

    if ~isfile(csvPath)
        continue;
    end

    T = readtable(csvPath, 'TextType', 'string');
    if isempty(T); continue; end
    if ismember('Pavail_mean_W', T.Properties.VariableNames)
        T = sortrows(T, 'Pavail_mean_W', 'descend');
    elseif ismember('ocean_weighted_power_W', T.Properties.VariableNames)
        T = sortrows(T, 'ocean_weighted_power_W', 'descend');
    end
    nKeep = min(cfg.screen.keepOldAnchorsPerSource, height(T));
    for j = 1:nKeep
        rows{end+1,1} = candidate_row_from_prior(cfg, T(j,:), tag); %#ok<AGROW>
    end
end

if isempty(rows)
    Told = empty_candidate_table();
else
    Told = struct2table(vertcat(rows{:}));
    Told = dedupe_candidate_table(Told);
    Told.candidateID = string(arrayfun(@(i) sprintf('ANCH%03d', i), (1:height(Told)).', 'UniformOutput', false));
end
end

function row = candidate_row_from_prior(cfg, Trow, tag)
row = struct();
row.candidateID = "";
row.source = string(['prior_' tag]);
row.scenario = get_table_string(Trow, 'scenario', string(['prior_' tag]));
row.nCoils = get_table_double(Trow, 'nCoils', 3);
row.mass_kg = get_table_double_any(Trow, {'mass_kg','m_kg'}, 20);
row.fn_target_Hz = get_table_double(Trow, 'fn_target_Hz', 0.167);
row.carriageLength_m = get_table_double(Trow, 'carriageLength_m', carriage_length_from_ncoils(cfg, row.nCoils));
row.FcMul = get_table_double(Trow, 'FcMul', NaN);
row.emMul = get_table_double(Trow, 'emMul', NaN);
row.c_visc_Ns_per_m = get_table_double(Trow, 'c_visc_Ns_per_m', cfg.validated.c_visc_Ns_per_m);
row.Fc_N = get_table_double(Trow, 'Fc_N', NaN);
if isnan(row.Fc_N)
    row.Fc_N = get_table_double(Trow, 'Fc_N_input', cfg.validated.Fc_N);
end
if isnan(row.FcMul) || ~isfinite(row.FcMul)
    row.FcMul = row.Fc_N / cfg.validated.Fc_N;
end
if isnan(row.emMul) || ~isfinite(row.emMul)
    emScale = get_table_double(Trow, 'emScaleFactor', cfg.validated.emScaleFactor);
    row.emMul = emScale / cfg.validated.emScaleFactor;
end
row.R_load_hint_Ohm = get_table_double_any(Trow, {'R_load_opt_Ohm','R_load_Ohm'}, 20);
row.screen_power_est_W = get_table_double(Trow, 'Pavail_mean_W', NaN);
row.screen_stroke_util_est = NaN;
row.screen_rod_margin_est_m = get_table_double_any(Trow, {'rod_margin_m'}, NaN);
row.screen_Lrod_required_est_m = get_table_double_any(Trow, {'Lrod_required_m','requiredRodLength_m','rodLengthRequired_m'}, NaN);
row.screen_availableStroke_est_m = NaN;
row.screen_shortlist_class = "prior_anchor";
end

function Tall = combine_and_deduplicate_candidates(cfg, Tnew, Told) %#ok<INUSD>
if isempty(Tnew); Tall = Told; return; end
if isempty(Told); Tall = Tnew; return; end
Tall = [Tnew; Told];
Tall = dedupe_candidate_table(Tall);
Tall.candidateID = string(arrayfun(@(i) sprintf('OC%03d', i), (1:height(Tall)).', 'UniformOutput', false));
end

function T = dedupe_candidate_table(T)
if isempty(T); return; end
key = compose('N%d_M%.3f_FN%.5f_Fc%.4f_EM%.4f', ...
    T.nCoils, T.mass_kg, T.fn_target_Hz, T.FcMul, T.emMul);
[~, ia] = unique(key, 'stable');
T = T(ia, :);
end

function T = empty_candidate_table()
T = table();
T.candidateID = string.empty(0,1);
T.source = string.empty(0,1);
T.scenario = string.empty(0,1);
T.nCoils = zeros(0,1);
T.mass_kg = zeros(0,1);
T.fn_target_Hz = zeros(0,1);
T.carriageLength_m = zeros(0,1);
T.FcMul = zeros(0,1);
T.emMul = zeros(0,1);
T.c_visc_Ns_per_m = zeros(0,1);
T.Fc_N = zeros(0,1);
T.R_load_hint_Ohm = zeros(0,1);
T.screen_power_est_W = zeros(0,1);
T.screen_stroke_util_est = zeros(0,1);
T.screen_rod_margin_est_m = zeros(0,1);
T.screen_Lrod_required_est_m = zeros(0,1);
T.screen_availableStroke_est_m = zeros(0,1);
T.screen_shortlist_class = string.empty(0,1);
end

%% ===================================================================== %%
%%                      NONLINEAR TIME-DOMAIN STAGES                     %%
%% ===================================================================== %%
function Tout = run_nonlinear_stage(cfg, Tcand, seaStates, stageName)
if isempty(Tcand)
    Tout = table();
    return;
end

nSeeds = get_stage_setting(cfg, stageName, 'nSeeds');
waveCache = build_wave_cache_for_stage(cfg, seaStates, stageName, nSeeds);
log_msg(cfg, sprintf('%s wave cache built: %d sea states x %d seeds = %d records', ...
    upper(stageName), height(seaStates), nSeeds, numel(waveCache)), true);

allRows = {};
for iCand = 1:height(Tcand)
    cand = table2struct(Tcand(iCand,:));
    candTic = tic;
    log_msg(cfg, sprintf('%s candidate %d/%d: %s | source=%s | N=%d, m=%.1f kg, fn=%.3f Hz', ...
        upper(stageName), iCand, height(Tcand), char(cand.candidateID), char(cand.source), ...
        cand.nCoils, cand.mass_kg, cand.fn_target_Hz), true);

    nSea = height(seaStates);
    nCases = nSea * nSeeds;
    rows = cell(nCases, 1);
    caseIndex = 0;
    caseList = zeros(nCases, 2);
    for iSea = 1:nSea
        for iSeed = 1:nSeeds
            caseIndex = caseIndex + 1;
            caseList(caseIndex,:) = [iSea, iSeed];
        end
    end

    usePool = cfg.execution.useParallel && parallel_available();
    if usePool
        ensure_parallel_pool(cfg);
        parfor ii = 1:nCases
            iSea = caseList(ii,1);
            iSeed = caseList(ii,2);
            rows{ii} = run_one_ocean_nonlinear_case(cfg, cand, seaStates(iSea,:), iSea, iSeed, nSeeds, stageName, waveCache{iSea,iSeed});
        end
    else
        for ii = 1:nCases
            iSea = caseList(ii,1);
            iSeed = caseList(ii,2);
            rows{ii} = run_one_ocean_nonlinear_case(cfg, cand, seaStates(iSea,:), iSea, iSeed, nSeeds, stageName, waveCache{iSea,iSeed});
        end
    end

    Tc = struct2table(vertcat(rows{:}));
    allRows{end+1,1} = Tc; %#ok<AGROW>
    if stageName == "final"
        append_table(cfg.paths.finalRerunCsv, Tc);
    elseif stageName == "extreme"
        append_table(cfg.paths.extremeCheckCsv, Tc);
    else
        append_table(cfg.paths.nonlinearScreenCsv, Tc);
    end
    bestP = max(Tc.Pavail_mean_W, [], 'omitnan');
    log_msg(cfg, sprintf('  Finished %s in %s. Rows=%d, best single-state P=%.3f W', ...
        char(cand.candidateID), format_duration(toc(candTic)), height(Tc), bestP), true);
end

Tout = vertcat_tables(allRows);
end

function waveCache = build_wave_cache_for_stage(cfg, seaStates, stageName, nSeeds)
stage = get_stage_cfg(cfg, stageName);
nSea = height(seaStates);
waveCache = cell(nSea, nSeeds);
cacheTic = tic;
for iSea = 1:nSea
    for iSeed = 1:nSeeds
        seed = wave_seed_for_case(cfg, stageName, iSea, iSeed);
        [t, y] = synthesize_irregular_base_motion(cfg, seaStates.Hs_m(iSea), seaStates.Tz_s(iSea), ...
            stage.warmupTime_s, stage.evalTime_s, stage.dt_s, seed);
        waveCache{iSea, iSeed} = struct('t_s', t, 'y_m', y, 'seed', seed);
    end
end
log_msg(cfg, sprintf('Built %s wave cache in %s.', char(stageName), format_duration(toc(cacheTic))), true);
end

function seed = wave_seed_for_case(cfg, stageName, iSea, iSeed)
% Same sea state and seed index now use the same wave for every candidate.
% This removes repeated synthesis and gives cleaner candidate comparisons.
seed = cfg.execution.randomBaseSeed + stage_seed_offset(stageName) + 100000*iSea + 1000*iSeed;
end

function offset = stage_seed_offset(stageName)
if stageName == "final"
    offset = 20000000;
elseif stageName == "extreme"
    offset = 10000000;
else
    offset = 0;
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

    opt = make_opt_ocean(cfg, design, cand.emMul, stage);
    r = simulate_scaled_harvester(design, excitation, opt);
    row = result_row_from_sim(cfg, r, cand, seaStateRow, iSea, iSeed, nSeeds, stageName, seed);
catch ME
    row = failed_result_row(cfg, cand, seaStateRow, iSea, iSeed, nSeeds, stageName, ME.message);
end
end

function [t, eta] = synthesize_irregular_base_motion(cfg, Hs, Tz, warmupTime_s, evalTime_s, dt_s, seed)
rng(double(seed), 'twister');
Ttotal = warmupTime_s + evalTime_s;
t = (-warmupTime_s : dt_s : evalTime_s).';
f = linspace(cfg.wave.fMin_Hz, cfg.wave.fMax_Hz, cfg.wave.nFreq).';
Tp = cfg.wave.Tp_over_Tz * Tz;
Seta = wave_spectrum_density(cfg, f, Hs, Tp);
Seta = rescale_spectrum_to_Hs(f, Seta, Hs);
Sbase = base_motion_spectrum(cfg, f, Seta);
df = mean(diff(f));
amp = sqrt(2*Sbase*df);
phase = 2*pi*rand(size(f));
eta = zeros(size(t));
% Loop over frequencies to avoid creating a large dense matrix.
for k = 1:numel(f)
    eta = eta + amp(k) .* cos(2*pi*f(k).*t + phase(k));
end
if cfg.wave.removeMean
    eta = eta - mean(eta, 'omitnan');
end
if cfg.wave.rescaleToHs
    sig = std(eta(t >= 0), 'omitnan');
    targetSig = sqrt(max(trapz(f, Sbase), 0));
    if isfinite(sig) && sig > 0 && isfinite(targetSig) && targetSig > 0
        eta = eta .* (targetSig / sig);
    end
end
% Ensure the generated signal covers the simulator's requested time span.
if t(1) > -warmupTime_s || t(end) < evalTime_s || Ttotal <= 0
    error('Generated wave time vector is invalid.');
end
end

function design = make_design_from_candidate(cfg, cand)
design = struct();
design.nCoils = double(cand.nCoils);
design.fn_target_Hz = double(cand.fn_target_Hz);
design.m_kg = double(cand.mass_kg);
design.carriageLength_m = double(cand.carriageLength_m);
design.endMargin_m = cfg.design.endMargin_m;
design.k3_N_per_m3 = cfg.design.k3_N_per_m3;
design.c_visc_Ns_per_m = double(cand.c_visc_Ns_per_m);
design.Fc_N = double(cand.Fc_N);
design.Fc_scaling_rule = 'none';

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

function opt = make_opt_ocean(cfg, design, emMul, stage)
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
% Prevent simulate_scaled_harvester from silently overwriting emMul.
opt.emCalibrationJsonPath = fullfile(cfg.paths.outputDir, '__do_not_reapply_em_calibration__.json');

opt.pdeFieldDir = cfg.paths.pdeFieldDir;
opt.pdeFieldCsvPath = fullfile(cfg.paths.pdeFieldDir, 'field_PDE_case_A_coil_window.csv');
opt.pdeFieldJsonPath = fullfile(cfg.paths.pdeFieldDir, 'field_PDE_case_A_coil_window.json');
opt.pdeCacheFolder = fullfile(cfg.paths.pdeCacheFolder, sprintf('cache_N%02d', round(double(design.nCoils))));
if ~exist(opt.pdeCacheFolder, 'dir'); mkdir(opt.pdeCacheFolder); end
opt.pdeLookupPointsPerPeriod = 1200;
opt.forceRebuildPdeLookup = false;

opt.packagingLimit_m = cfg.limits.packagingLimit_m;
opt.targetPower_W = cfg.limits.targetPower_W;
opt.maxCoilCurrent_A = cfg.limits.maxCoilCurrent_A;
opt.m_ref_kg = cfg.validated.m_ref_kg;
opt.carriageLength_ref_m = cfg.validated.carriageLength_ref_m;
opt.Fc_ref_N = design.Fc_N;
opt.figureDPI = cfg.execution.figureDPI;
end

function row = result_row_from_sim(cfg, r, cand, seaStateRow, iSea, iSeed, nSeeds, stageName, seed)
availableStroke = cfg.limits.packagingLimit_m - cand.carriageLength_m - 2*cfg.design.endMargin_m;
row = struct();
row.stage = string(stageName);
row.status = string(r.status);
row.message = string(r.message);
row.candidateID = string(cand.candidateID);
row.source = string(cand.source);
row.wave_model = string(cfg.wave.baseMotionModel);
row.buoy_rao_fn_Hz = double(cfg.wave.buoyHeaveFn_Hz);
row.buoy_rao_zeta = double(cfg.wave.buoyHeaveZeta);
row.wave_fMin_Hz = double(cfg.wave.fMin_Hz);
row.wave_fMax_Hz = double(cfg.wave.fMax_Hz);
row.wave_spectrum_type = string(cfg.wave.spectrumType);
row.scenario = string(cand.scenario);
row.nCoils = double(cand.nCoils);
row.mass_kg = double(cand.mass_kg);
row.fn_target_Hz = double(cand.fn_target_Hz);
row.carriageLength_m = double(cand.carriageLength_m);
row.FcMul = double(cand.FcMul);
row.emMul = double(cand.emMul);
row.Fc_N = double(cand.Fc_N);
row.c_visc_Ns_per_m = double(cand.c_visc_Ns_per_m);
row.R_load_hint_Ohm = double(cand.R_load_hint_Ohm);
row.R_load_Ohm = double(r.R_load_Ohm);
row.R_load_opt_Ohm = double(r.R_load_opt_Ohm);
row.sea_state_id = string(seaStateRow.sea_state_id);
row.sea_state_index = double(iSea);
row.Hs_m = double(seaStateRow.Hs_m);
row.Tz_s = double(seaStateRow.Tz_s);
row.Tp_s = double(seaStateRow.Tp_s);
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
row.availableStroke_m = availableStroke;
row.stroke_utilisation = double(r.qPeakToPeak_m) / max(availableStroke, eps);
row.Lrod_required_m = double(r.Lrod_required_m);
row.rod_margin_m = cfg.limits.packagingLimit_m - double(r.Lrod_required_m);
row.qStopViolation = logical(r.qStopViolation);
row.rodLengthFeasible = logical(r.rodLengthFeasible);
row.currentFeasible = logical(r.currentFeasible);
row.feasible = logical(r.feasible);
row.meetsTargetPower = logical(r.meetsTargetPower);
row.c_em_eff_Ns_per_m = double(r.c_em_eff_Ns_per_m);
row.zeta_eff = double(r.zeta_eff);
end

function row = failed_result_row(cfg, cand, seaStateRow, iSea, iSeed, nSeeds, stageName, message)
availableStroke = cfg.limits.packagingLimit_m - cand.carriageLength_m - 2*cfg.design.endMargin_m;
row = struct();
row.stage = string(stageName);
row.status = "failed";
row.message = string(message);
row.candidateID = string(cand.candidateID);
row.source = string(cand.source);
row.wave_model = string(cfg.wave.baseMotionModel);
row.buoy_rao_fn_Hz = double(cfg.wave.buoyHeaveFn_Hz);
row.buoy_rao_zeta = double(cfg.wave.buoyHeaveZeta);
row.wave_fMin_Hz = double(cfg.wave.fMin_Hz);
row.wave_fMax_Hz = double(cfg.wave.fMax_Hz);
row.wave_spectrum_type = string(cfg.wave.spectrumType);
row.scenario = string(cand.scenario);
row.nCoils = double(cand.nCoils);
row.mass_kg = double(cand.mass_kg);
row.fn_target_Hz = double(cand.fn_target_Hz);
row.carriageLength_m = double(cand.carriageLength_m);
row.FcMul = double(cand.FcMul);
row.emMul = double(cand.emMul);
row.Fc_N = double(cand.Fc_N);
row.c_visc_Ns_per_m = double(cand.c_visc_Ns_per_m);
row.R_load_hint_Ohm = double(cand.R_load_hint_Ohm);
row.R_load_Ohm = NaN;
row.R_load_opt_Ohm = NaN;
row.sea_state_id = string(seaStateRow.sea_state_id);
row.sea_state_index = double(iSea);
row.Hs_m = double(seaStateRow.Hs_m);
row.Tz_s = double(seaStateRow.Tz_s);
row.Tp_s = double(seaStateRow.Tp_s);
row.rep_weight = double(seaStateRow.rep_weight);
row.seed_index = double(iSeed);
row.nSeeds = double(nSeeds);
row.wave_seed = NaN;
row.row_weight = double(seaStateRow.rep_weight) / double(nSeeds);
row.Pavail_mean_W = NaN;
row.Pbypass_mean_W = NaN;
row.Vload_rms_V = NaN;
row.Iload_rms_A = NaN;
row.Iload_peak_A = NaN;
row.Icoil_rms_A_max = NaN;
row.q_pp_m = NaN;
row.q_min_m = NaN;
row.q_max_m = NaN;
row.availableStroke_m = availableStroke;
row.stroke_utilisation = NaN;
row.Lrod_required_m = NaN;
row.rod_margin_m = NaN;
row.qStopViolation = false;
row.rodLengthFeasible = false;
row.currentFeasible = false;
row.feasible = false;
row.meetsTargetPower = false;
row.c_em_eff_Ns_per_m = NaN;
row.zeta_eff = NaN;
end


function val = get_first_table_value(T, name, defaultVal)
if istable(T) && any(strcmp(T.Properties.VariableNames, name)) && height(T) >= 1
    v = T.(name);
    if ~isempty(v)
        val = v(1);
        return;
    end
end
val = defaultVal;
end

function Tagg = aggregate_ocean_results(cfg, T, stageName) %#ok<INUSD>
if isempty(T)
    Tagg = table();
    return;
end
valid = T.status == "ok" | T.status == "no_feasible_load";
Tvalid = T(valid, :);
if isempty(Tvalid)
    Tagg = table(); return;
end
[G, ids] = findgroups(Tvalid.candidateID);
rows = cell(max(G),1);
for g = 1:max(G)
    A = Tvalid(G == g, :);
    w = A.row_weight;
    w(~isfinite(w)) = 0;
    if sum(w) > 0
        w = w ./ sum(w);
    end
    rows{g} = struct( ...
        'stage', string(stageName), ...
        'candidateID', string(ids(g)), ...
        'source', A.source(1), ...
        'wave_model', get_first_table_value(A, 'wave_model', string('unknown')), ...
        'buoy_rao_fn_Hz', get_first_table_value(A, 'buoy_rao_fn_Hz', NaN), ...
        'buoy_rao_zeta', get_first_table_value(A, 'buoy_rao_zeta', NaN), ...
        'wave_fMin_Hz', get_first_table_value(A, 'wave_fMin_Hz', NaN), ...
        'wave_fMax_Hz', get_first_table_value(A, 'wave_fMax_Hz', NaN), ...
        'wave_spectrum_type', get_first_table_value(A, 'wave_spectrum_type', string('unknown')), ...
        'scenario', A.scenario(1), ...
        'nCoils', A.nCoils(1), ...
        'mass_kg', A.mass_kg(1), ...
        'fn_target_Hz', A.fn_target_Hz(1), ...
        'carriageLength_m', A.carriageLength_m(1), ...
        'FcMul', A.FcMul(1), ...
        'emMul', A.emMul(1), ...
        'R_load_hint_Ohm', A.R_load_hint_Ohm(1), ...
        'ocean_weighted_power_W', sum(w .* A.Pavail_mean_W, 'omitnan'), ...
        'ocean_weighted_bypass_power_W', sum(w .* A.Pbypass_mean_W, 'omitnan'), ...
        'annual_energy_kWh', sum(w .* A.Pavail_mean_W, 'omitnan') * 8760 / 1000, ...
        'max_single_state_power_W', max(A.Pavail_mean_W, [], 'omitnan'), ...
        'max_q_pp_m', max(A.q_pp_m, [], 'omitnan'), ...
        'max_stroke_utilisation', max(A.stroke_utilisation, [], 'omitnan'), ...
        'min_rod_margin_m', min(A.rod_margin_m, [], 'omitnan'), ...
        'max_Icoil_rms_A', max(A.Icoil_rms_A_max, [], 'omitnan'), ...
        'max_Iload_peak_A', max(A.Iload_peak_A, [], 'omitnan'), ...
        'weighted_stroke_violation_probability', sum(w .* double(A.qStopViolation), 'omitnan'), ...
        'weighted_current_violation_probability', sum(w .* double(~A.currentFeasible), 'omitnan'), ...
        'all_rows_feasible', all(A.feasible), ...
        'any_stroke_violation', any(A.qStopViolation), ...
        'any_current_violation', any(~A.currentFeasible), ...
        'n_rows', height(A));
end
Tagg = struct2table(vertcat(rows{:}));
Tagg = sortrows(Tagg, 'ocean_weighted_power_W', 'descend');
end

function Textreme = build_extreme_sea_states(cfg)
HsInput = cfg.extreme.Hs_m(:);
TzInput = cfg.extreme.Tz_s(:);

if isfield(cfg.extreme, 'useFullHsTzGrid') && cfg.extreme.useFullHsTzGrid
    [HH, TT] = ndgrid(HsInput, TzInput);
    Hs = HH(:);
    Tz = TT(:);
else
    Hs = HsInput;
    Tz = TzInput;
    if numel(Hs) ~= numel(Tz)
        error('cfg.extreme.Hs_m and cfg.extreme.Tz_s must have the same length unless cfg.extreme.useFullHsTzGrid = true.');
    end
end

n = numel(Hs);
ids = strings(n,1);
for i = 1:n
    ids(i) = sprintf('EX%02d_Hs%.1f_Tz%.1f', i, Hs(i), Tz(i));
end
Textreme = table(ids, Hs, Tz, cfg.wave.Tp_over_Tz .* Tz, ones(n,1)./n, ...
    'VariableNames', {'sea_state_id','Hs_m','Tz_s','Tp_s','rep_weight'});
end

function TextremeCand = select_extreme_check_candidates(cfg, TnlAgg, TallCand)
if isempty(TnlAgg)
    TextremeCand = empty_candidate_table(); return;
end
Tsort = sortrows(TnlAgg, 'ocean_weighted_power_W', 'descend');
ids = Tsort.candidateID(1:min(cfg.extreme.nTopCandidates, height(Tsort)));
mask = ismember(TallCand.candidateID, ids);
TextremeCand = TallCand(mask, :);
[~, loc] = ismember(ids, TextremeCand.candidateID);
loc = loc(loc > 0);
TextremeCand = TextremeCand(loc, :);
end

function TfinalCand = select_final_rerun_candidates(cfg, TnlAgg, TallCand)
if isempty(TnlAgg)
    TfinalCand = empty_candidate_table(); return;
end
Tsort = sortrows(TnlAgg, 'ocean_weighted_power_W', 'descend');
ids = Tsort.candidateID(1:min(cfg.final.nTopCandidates, height(Tsort)));
mask = ismember(TallCand.candidateID, ids);
TfinalCand = TallCand(mask, :);
% Preserve ranking order.
[~, loc] = ismember(ids, TfinalCand.candidateID);
loc = loc(loc > 0);
TfinalCand = TfinalCand(loc, :);
end

function stage = get_stage_cfg(cfg, stageName)
if stageName == "final"
    stage = cfg.final;
elseif stageName == "extreme"
    stage = cfg.extreme;
else
    stage = cfg.nonlinearScreen;
end
end

function val = get_stage_setting(cfg, stageName, field)
stage = get_stage_cfg(cfg, stageName);
val = stage.(field);
end

function [seaRaw, seaBins, seaStates, Tspec, TnewCand, ToldCand, TallCand, Tnl, TnlAgg, Textreme, TextremeAgg] = load_final_only_resume_inputs(cfg)
prevDir = string(cfg.paths.resumeFromOutputDir);
if strlength(prevDir) == 0
    error(['cfg.execution.finalOnlyFromPreviousRun is true, but cfg.paths.resumeFromOutputDir is empty. ' ...
           'Point it to the completed output run folder.']);
end
prevDir = char(prevDir);
if ~exist(prevDir, 'dir')
    error('Resume folder does not exist: %s', prevDir);
end

seaStatesPath = fullfile(prevDir, 'sea_state_representatives.csv');
TallCandPath  = fullfile(prevDir, 'all_ocean_candidates.csv');
TnlAggPath    = fullfile(prevDir, 'nonlinear_screen_ocean_weighted_summary.csv');
assert_file_exists(seaStatesPath, 'Missing required resume file: sea_state_representatives.csv');
assert_file_exists(TallCandPath,  'Missing required resume file: all_ocean_candidates.csv');
assert_file_exists(TnlAggPath,    'Missing required resume file: nonlinear_screen_ocean_weighted_summary.csv');

seaStates = readtable(seaStatesPath, 'TextType', 'string');
TallCand  = readtable(TallCandPath,  'TextType', 'string');
TnlAgg    = readtable(TnlAggPath,    'TextType', 'string');

% Optional files are loaded only for summary bookkeeping and traceability.
seaRaw   = read_optional_table(fullfile(prevDir, 'sea_state_raw_qc_filtered.csv'));
seaBins  = read_optional_table(fullfile(prevDir, 'sea_state_occurrence_bins.csv'));
Tspec    = read_optional_table(fullfile(prevDir, 'spectral_screen_all_loads.csv'));
TnewCand = read_optional_table(fullfile(prevDir, 'new_candidates_from_spectral_screen.csv'));
ToldCand = read_optional_table(fullfile(prevDir, 'prior_anchor_candidates.csv'));
Tnl      = read_optional_table(fullfile(prevDir, 'nonlinear_screen_results.csv'));
Textreme = read_optional_table(fullfile(prevDir, 'extreme_check_results.csv'));
TextremeAgg = read_optional_table(fullfile(prevDir, 'extreme_check_summary.csv'));

copy_resume_file_if_present(prevDir, cfg.paths.outputDir, 'sea_state_representatives.csv');
copy_resume_file_if_present(prevDir, cfg.paths.outputDir, 'all_ocean_candidates.csv');
copy_resume_file_if_present(prevDir, cfg.paths.outputDir, 'nonlinear_screen_ocean_weighted_summary.csv');
write_text_file(fullfile(cfg.paths.outputDir, 'resume_source.txt'), sprintf('Final-only resume source:\n%s\n', prevDir));
end

function T = read_optional_table(path)
if isfile(path)
    T = readtable(path, 'TextType', 'string');
else
    T = table();
end
end

function copy_resume_file_if_present(srcDir, dstDir, fileName)
src = fullfile(srcDir, fileName);
if isfile(src)
    copyfile(src, fullfile(dstDir, ['resume_' fileName]));
end
end

%% ===================================================================== %%
%%                      PDE CACHE WARM-UP                                %%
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
        stage = cfg.nonlinearScreen;
        stage.dt_s = 0.02;
        stage.evalTime_s = 1.0;
        stage.warmupTime_s = 0.0;
        opt = make_opt_ocean(cfg, design, cand.emMul, stage);
        opt.nWarmupPeriods = 0;
        opt.nSimPeriods = 0.25;
        simulate_scaled_harvester(design, excitation, opt);
    catch ME
        warning('PDE cache prebuild failed for nCoils=%g: %s', n, ME.message);
    end
end
end

%% ===================================================================== %%
%%                             HELPERS                                   %%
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
if isstruct(s) && isfield(s, field) && ~isempty(s.(field))
    val = s.(field);
else
    val = defaultVal;
end
end

function val = get_table_double(T, name, defaultVal)
if ismember(name, T.Properties.VariableNames)
    x = T.(name);
    if iscell(x); x = x{1}; end
    if isstring(x) || ischar(x); x = str2double(x); end
    val = double(x(1));
    if ~isfinite(val); val = defaultVal; end
else
    val = defaultVal;
end
end

function val = get_table_double_any(T, names, defaultVal)
val = defaultVal;
for i = 1:numel(names)
    if ismember(names{i}, T.Properties.VariableNames)
        val = get_table_double(T, names{i}, defaultVal);
        return;
    end
end
end

function val = get_table_string(T, name, defaultVal)
if ismember(name, T.Properties.VariableNames)
    x = T.(name);
    if iscell(x); x = x{1}; end
    val = string(x(1));
else
    val = string(defaultVal);
end
end

function id = candidate_numeric_id(candidateID)
s = char(string(candidateID));
d = regexp(s, '\d+', 'match');
if isempty(d)
    id = sum(double(s));
else
    id = str2double(d{end});
end
if ~isfinite(id); id = 0; end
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

function append_table(path, T)
if isempty(T); return; end
if isfile(path)
    writetable(T, path, 'WriteMode', 'append', 'WriteVariableNames', false);
else
    writetable(T, path);
end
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
fprintf('\n========== OCEAN-WEIGHTED SCALED DESIGN SWEEP v4 ==========' );
fprintf('\nScript folder    : %s', cfg.paths.scriptDir);
fprintf('\nOutput folder    : %s', cfg.paths.outputDir);
fprintf('\nWave NetCDF      : %s', cfg.paths.waveNcPath);
fprintf('\nPDE field folder : %s', cfg.paths.pdeFieldDir);
fprintf('\nBase motion model: %s', string(cfg.wave.baseMotionModel));
fprintf('\nBase motion scale: %.3g', cfg.wave.baseMotionScale);
fprintf('\nFrequency band   : %.3f to %.3f Hz', cfg.wave.fMin_Hz, cfg.wave.fMax_Hz);
fprintf('\nSpectrum type    : %s', string(cfg.wave.spectrumType));
fprintf('\nFinal-only resume: %d', cfg.execution.finalOnlyFromPreviousRun);
fprintf('\nValidated emScale: %.5g', cfg.validated.emScaleFactor);
fprintf('\nValidated Rcoil  : %.3f Ohm', cfg.validated.Rcoil_per_branch_Ohm);
fprintf('\nValidated Fc     : %.3f N', cfg.validated.Fc_N);
fprintf('\nValidated c_visc : %.3f N s/m', cfg.validated.c_visc_Ns_per_m);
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
