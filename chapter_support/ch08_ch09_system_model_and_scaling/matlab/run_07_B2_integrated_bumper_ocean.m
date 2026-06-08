function run_07_B2_integrated_bumper_ocean()
%% run_07_B2_integrated_bumper_ocean.m
% =====================================================================
% Controlled-stroke ocean sweep with integrated end-stop bumpers.
%
% Purpose:
%   Evaluates scaled candidates with bumper dynamics included directly in
%   the nonlinear time-domain simulation instead of as a post-processing
%   diagnostic.
%
% Main modelling choices:
%   - Base motion uses the wave-follower assumption by default.
%   - Package length is protected and bucketed, with 1.8 m as the main
%     thesis constraint and relaxed practical checks at longer package
%     lengths.
%   - Moving carriage mass is capped at 40 kg in the main search.
%   - Stop location is derived from package length, carriage length, end
%     margin, and allowed bumper compression.
%   - Bumper stiffness is specified through a design force at maximum
%     compression.
%   - Load is first screened spectrally, then refined with the bumper
%     dynamics active.
%   - RAO is evaluated as a post-selection sensitivity check.
%
% Required repository-relative files:
%   simulator/old_versions/simulate_scaled_harvester_v7.m
%   simulator/helpers/
%   ../data/pde_fields/field_PDE_case_A_coil_window.csv/json
%   ../data/sea_state/AR_TS_MO_Surtseyjardufl.nc
%
% Output folder:
%   ../results/07_B2_integrated_bumper_ocean/run_YYYYMMDD_HHMMSS/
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
if exist(helpersDir, 'dir'); addpath(helpersDir, '-begin'); end

cfg = default_config_v7(scriptDir);
if ~exist(cfg.paths.outputDir, 'dir'); mkdir(cfg.paths.outputDir); end
cfg.paths.runtimeLogPath = fullfile(cfg.paths.outputDir, 'runtime_log.txt');

assert_file_exists(fullfile(scriptDir, 'simulator', 'old_versions', 'simulate_scaled_harvester_v7.m'), ...
    'simulate_scaled_harvester_v7.m not found at simulator/old_versions/simulate_scaled_harvester_v7.m.');
assert_file_exists(cfg.paths.waveNcPath, 'Wave NetCDF file not found. Update cfg.paths.waveNcPath.');
assert_file_exists(fullfile(cfg.paths.pdeFieldDir, 'field_PDE_case_A_coil_window.csv'), ...
    'PDE field CSV not found. Update cfg.paths.pdeFieldDir.');
assert_file_exists(fullfile(cfg.paths.pdeFieldDir, 'field_PDE_case_A_coil_window.json'), ...
    'PDE field JSON not found. Update cfg.paths.pdeFieldDir.');

cfg = inherit_calibration_if_available(cfg);
cfg = validate_config_v7(cfg);
write_text_file(fullfile(cfg.paths.outputDir, 'sweep_v7_config.json'), jsonencode(cfg, 'PrettyPrint', true));

log_msg(cfg, '========== SCALED DESIGN OCEAN SWEEP v7 START ==========', true);
print_header(cfg);

%% Stage R: sanity checks
st = tic;
Tsan = bumper_sanity_table(cfg);
writetable(Tsan, fullfile(cfg.paths.outputDir, 'bumper_sanity_checks.csv'));
if any(~Tsan.passed)
    warning('One or more bumper sanity checks failed. Inspect bumper_sanity_checks.csv.');
end
stageTimes.sanity_s = toc(st);

%% Stage 0: sea states
st = tic;
log_msg(cfg, '========== STAGE 0: SEA-STATE PROCESSING ==========', true);
seaRaw = read_surtseyjardufl_nc(cfg);
writetable(seaRaw, fullfile(cfg.paths.outputDir, 'sea_state_raw_qc_filtered.csv'));
[seaBins, seaStates] = build_representative_sea_states(cfg, seaRaw);
seaStates = mark_operational_sea_states_v7(cfg, seaStates);
writetable(seaBins, fullfile(cfg.paths.outputDir, 'sea_state_occurrence_bins.csv'));
writetable(seaStates, fullfile(cfg.paths.outputDir, 'sea_state_representatives.csv'));

% Operational stages should be ranked using weights normalized over the
% operational subset, not diluted by stress states retained for reporting.
seaOper = seaStates(seaStates.is_operational, :);
if ~isempty(seaOper)
    if ismember('operational_weight', seaOper.Properties.VariableNames) && sum(seaOper.operational_weight, 'omitnan') > 0
        seaOper.rep_weight = seaOper.operational_weight;
    else
        seaOper.rep_weight = seaOper.rep_weight ./ sum(seaOper.rep_weight, 'omitnan');
    end
end
seaScreen = select_screen_sea_states_v7(cfg, seaOper);
writetable(seaOper, fullfile(cfg.paths.outputDir, 'sea_state_operational_subset.csv'));
writetable(seaScreen, fullfile(cfg.paths.outputDir, 'sea_state_quick_screen_subset.csv'));
log_msg(cfg, sprintf('QC-filtered samples: %d | reps: %d | operational: %d | screen subset: %d', ...
    height(seaRaw), height(seaStates), height(seaOper), height(seaScreen)), true);
stageTimes.sea_states_s = toc(st);

%% Stage 1: spectral screen
st = tic;
log_msg(cfg, '========== STAGE 1: WAVE-FOLLOWER SPECTRAL SCREEN ==========', true);
Tspec = run_spectral_screen_v7(cfg, seaOper);
writetable(Tspec, fullfile(cfg.paths.outputDir, 'spectral_screen_all_loads.csv'));
TspecTopLoads = select_top_spectral_loads_per_design(Tspec, cfg.screen.nLoadHintsPerDesign);
writetable(TspecTopLoads, fullfile(cfg.paths.outputDir, 'spectral_top_loads_per_design.csv'));
TcandBase = select_base_candidates_by_package_class(cfg, TspecTopLoads);
writetable(TcandBase, fullfile(cfg.paths.outputDir, 'candidate_base_from_spectral.csv'));
writetable(candidate_class_summary(TcandBase), fullfile(cfg.paths.outputDir, 'candidate_class_summary.csv'));
log_msg(cfg, sprintf('Spectral rows: %d | top-load rows: %d | base candidates: %d', ...
    height(Tspec), height(TspecTopLoads), height(TcandBase)), true);
stageTimes.spectral_screen_s = toc(st);

if cfg.execution.prebuildPdeCaches
    prebuild_pde_caches(cfg, unique(TcandBase.nCoils));
end

%% Stage 2: package-derived bumper grid screen
st = tic;
log_msg(cfg, '========== STAGE 2: PACKAGE-DERIVED BUMPER SCREEN ==========', true);
TcandBumper = expand_bumper_candidates_v7(cfg, TcandBase);
writetable(TcandBumper, fullfile(cfg.paths.outputDir, 'candidate_bumper_grid.csv'));
log_msg(cfg, sprintf('Bumper candidate variants: %d', height(TcandBumper)), true);
Tbump = run_time_domain_stage(cfg, TcandBumper, seaScreen, cfg.stage.bumperScreen, "bumper_screen");
writetable(Tbump, fullfile(cfg.paths.outputDir, 'bumper_screen_per_seastate.csv'));
TbumpAgg = aggregate_stage_v7(cfg, Tbump, "bumper_screen");
writetable(TbumpAgg, fullfile(cfg.paths.outputDir, 'bumper_screen_summary.csv'));
writetable(best_per_package_v7(cfg, TbumpAgg), fullfile(cfg.paths.outputDir, 'best_per_package_after_bumper_screen.csv'));
log_msg(cfg, sprintf('Bumper screen rows: %d | aggregate rows: %d', height(Tbump), height(TbumpAgg)), true);
stageTimes.bumper_screen_s = toc(st);

%% Stage 3: load refinement with bumpers active
st = tic;
log_msg(cfg, '========== STAGE 3: LOAD REFINEMENT WITH BUMPERS ACTIVE ==========', true);
TloadCand = build_load_refinement_candidates_v7(cfg, TbumpAgg, TcandBumper);
writetable(TloadCand, fullfile(cfg.paths.outputDir, 'load_refinement_candidates.csv'));
Tload = run_time_domain_stage(cfg, TloadCand, seaOper, cfg.stage.loadRefine, "load_refine");
writetable(Tload, fullfile(cfg.paths.outputDir, 'load_refinement_per_seastate.csv'));
TloadAgg = aggregate_stage_v7(cfg, Tload, "load_refine");
writetable(TloadAgg, fullfile(cfg.paths.outputDir, 'load_refinement_summary.csv'));
writetable(best_per_package_v7(cfg, TloadAgg), fullfile(cfg.paths.outputDir, 'best_per_package_after_load_refinement.csv'));
log_msg(cfg, sprintf('Load-refinement rows: %d | aggregate rows: %d', height(Tload), height(TloadAgg)), true);
stageTimes.load_refinement_s = toc(st);

%% Stage 4: final all-state rerun
st = tic;
log_msg(cfg, '========== STAGE 4: FINAL ALL-SEA-STATE RERUN ==========', true);
TfinalCand = select_final_candidates_v7(cfg, TloadAgg, TloadCand);
writetable(TfinalCand, fullfile(cfg.paths.outputDir, 'final_candidates.csv'));
Tfinal = run_time_domain_stage(cfg, TfinalCand, seaStates, cfg.stage.final, "final");
writetable(Tfinal, fullfile(cfg.paths.outputDir, 'final_per_seastate.csv'));
TfinalAgg = aggregate_stage_v7(cfg, Tfinal, "final");
writetable(TfinalAgg, fullfile(cfg.paths.outputDir, 'final_summary.csv'));
writetable(best_per_package_v7(cfg, TfinalAgg), fullfile(cfg.paths.outputDir, 'best_per_package_limit.csv'));
writetable(pareto_by_package_v7(TfinalAgg), fullfile(cfg.paths.outputDir, 'pareto_frontier_by_package.csv'));
log_msg(cfg, sprintf('Final candidates: %d | final rows: %d', height(TfinalCand), height(Tfinal)), true);
stageTimes.final_rerun_s = toc(st);

%% Stage 5: stress / survival check
st = tic;
if cfg.stage.stress.run
    log_msg(cfg, '========== STAGE 5: STRESS / SURVIVAL CHECK ==========', true);
    TstressStates = build_stress_states_v7();
    TstressCand = select_top_for_followup_v7(cfg, TfinalAgg, TfinalCand, cfg.stage.stress.nCandidates);
    Tstress = run_time_domain_stage(cfg, TstressCand, TstressStates, cfg.stage.stress, "stress");
    writetable(Tstress, fullfile(cfg.paths.outputDir, 'stress_check_per_seastate.csv'));
    TstressAgg = aggregate_stage_v7(cfg, Tstress, "stress");
    writetable(TstressAgg, fullfile(cfg.paths.outputDir, 'stress_check_summary.csv'));
    log_msg(cfg, sprintf('Stress rows: %d', height(Tstress)), true);
else
    log_msg(cfg, 'Stress check skipped.', true);
end
stageTimes.stress_check_s = toc(st);

%% Stage 6: RAO sensitivity on final candidates only
st = tic;
if cfg.stage.rao.run
    log_msg(cfg, '========== STAGE 6: RAO SENSITIVITY ==========', true);
    TraoCandBase = select_top_for_followup_v7(cfg, TfinalAgg, TfinalCand, cfg.stage.rao.nCandidates);
    TraoCand = expand_rao_variants_v7(cfg, TraoCandBase);
    writetable(TraoCand, fullfile(cfg.paths.outputDir, 'rao_sensitivity_candidates.csv'));
    Trao = run_time_domain_stage(cfg, TraoCand, seaStates, cfg.stage.rao, "rao_sensitivity");
    writetable(Trao, fullfile(cfg.paths.outputDir, 'rao_sensitivity_per_seastate.csv'));
    TraoAgg = aggregate_stage_v7(cfg, Trao, "rao_sensitivity");
    writetable(TraoAgg, fullfile(cfg.paths.outputDir, 'rao_sensitivity_summary.csv'));
    log_msg(cfg, sprintf('RAO rows: %d', height(Trao)), true);
else
    log_msg(cfg, 'RAO sensitivity skipped.', true);
end
stageTimes.rao_sensitivity_s = toc(st);

%% Wrap up
stageTimes.total_s = toc(scriptStart);
write_text_file(fullfile(cfg.paths.outputDir, 'runtime_summary.txt'), runtime_summary_text(stageTimes));
summary = struct();
summary.outputDir = cfg.paths.outputDir;
summary.stageTimes = stageTimes;
if exist('TfinalAgg','var') && ~isempty(TfinalAgg)
    summary.bestWeightedPower_W = max(TfinalAgg.ocean_weighted_power_W, [], 'omitnan');
    summary.bestPerPackage = table2struct(best_per_package_v7(cfg, TfinalAgg));
end
write_text_file(fullfile(cfg.paths.outputDir, 'sweep_v7_summary.json'), jsonencode(summary, 'PrettyPrint', true));
log_msg(cfg, sprintf('========== v7 FINISHED in %s ==========', format_duration(stageTimes.total_s)), true);
log_msg(cfg, ['Output folder: ' cfg.paths.outputDir], true);
end

%% =====================================================================
%% CONFIGURATION
%% =====================================================================
function cfg = default_config_v7(scriptDir)
cfg = struct();

cfg.paths.scriptDir = scriptDir;
cfg.paths.outputBaseDir = fullfile(scriptDir, '..', 'results', '07_B2_integrated_bumper_ocean');
cfg.paths.outputDir = fullfile(cfg.paths.outputBaseDir, ['run_' datestr(now, 'yyyymmdd_HHMMSS')]);
cfg.paths.waveNcPath = fullfile(scriptDir, '..', 'data', 'sea_state', 'AR_TS_MO_Surtseyjardufl.nc');
cfg.paths.pdeFieldDir = fullfile(scriptDir, '..', 'data', 'pde_fields');
cfg.paths.pdeCacheFolder = fullfile(cfg.paths.outputDir, 'pde_cache');
cfg.paths.emCalibrationJson = fullfile(scriptDir, '..', 'results', '00_model_calibration', '01_em_replay', 'em_replay_calibration.json');
cfg.paths.coupledSummaryJson = fullfile(scriptDir, '..', 'results', '00_model_calibration', '02_coupled_validation_final_cycle_resolved', 'coupled_validation_summary.json');

cfg.sea.acceptedQcFlags = [1 2];
cfg.sea.HsRange_m = [0.05 25];
cfg.sea.TzRange_s = [2 25];
cfg.sea.HsBinEdges_m = [0 0.5 1:1:16 20 25];
cfg.sea.TzBinEdges_s = [2:1:16 18 20 25];
cfg.sea.nRepresentativeStates = 10;
cfg.sea.nTopFrequencyBins = 5;
cfg.sea.nTopEnergyBins = 5;
cfg.sea.nExtremeBins = 3;
cfg.sea.minExtremeBinProbability = 0.001;
cfg.sea.operationalMaxHs_m = 4.0;
cfg.sea.operationalHsLimit_m = cfg.sea.operationalMaxHs_m;  % backward-compatible alias
cfg.sea.minOperationalStates = 4;
cfg.sea.quickScreenStates = 3;

cfg.wave.spectrumType = "bretschneider";
cfg.wave.gammaJonswap = 3.3;
cfg.wave.Tp_over_Tz = 1.286;
cfg.wave.fMin_Hz = 0.025;
cfg.wave.fMax_Hz = 0.50;
cfg.wave.nFreq = 900;
cfg.wave.baseMotionScale = 1.0;
cfg.wave.removeMean = true;
cfg.wave.rescaleToHs = true;

% RAO is not used in main optimisation. These fields exist only for the
% post-selection sensitivity stage.
cfg.buoy.diameter_m = 0.40;
cfg.buoy.addedMassCoeff_Ca = 1.0;
cfg.buoy.zeta = 0.40;
cfg.buoy.water_density_kg_per_m3 = 1025;
cfg.buoy.g_m_per_s2 = 9.81;

cfg.design.buoyStructuralMass_kg = 20.0;
cfg.design.coilPitch_m = 0.030;
cfg.design.coilActiveLength_m = 0.027;
cfg.design.endMargin_m = 0.05;
cfg.design.prototypeNCoils = 3;
cfg.design.prototypeCarriageLength_m = 0.14;
cfg.design.nonActiveStructureMargin_m = cfg.design.prototypeCarriageLength_m - ...
    (cfg.design.coilActiveLength_m + (cfg.design.prototypeNCoils - 1)*cfg.design.coilPitch_m);
cfg.design.foldCoilOffsetsForPeriodicPde = true;

cfg.coil.turnsPerCoil = 800;
cfg.coil.coilID_mm = 29.2;
cfg.coil.coilOD_mm = 45.8;
cfg.coil.coilActiveLength_mm = 27.0;
cfg.coil.coilRadialLayers = 16;
cfg.coil.coilAxialTurnsPerLayer = 50;
cfg.coil.magneticPeriod_m = 0.060;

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

cfg.limits.targetPower_W = 10.0;
cfg.limits.maxCoilCurrent_A = 5.0;
cfg.limits.packageLimits_m = [1.80 2.00 2.25 2.50 2.75];
cfg.limits.referencePackage_m = 1.80;

cfg.sweep.nCoilsGrid = [3 6 9 12 15];
cfg.sweep.movingMassGrid_kg = [10 15 20 25 30 35 40];
cfg.sweep.fnGrid_Hz = [0.30 0.35 0.40 0.45 0.50 0.55 0.60 0.70];
cfg.sweep.RloadGrid_Ohm = [1.5 2.2 3.3 4.7 6.8 10 15 22 33 47 68 100 150];

cfg.scenarios = struct( ...
    'name',  {'baseline', 'improved_guidance', 'low_friction'}, ...
    'FcMul', { 1.00,      0.50,                0.25}, ...
    'emMul', { 1.00,      1.00,                1.00});

cfg.screen.Kemf_ref_3coil_Vs_per_m = 14.34;
cfg.screen.qpp_from_qrms_factor = 5.5;
cfg.screen.nLoadHintsPerDesign = 2;
cfg.screen.packageClassEdges_m = [0 1.80 2.00 2.25 2.50 2.75 inf];
cfg.screen.packageClassLabels = ["strict_1p8m", "pkg_1p8_2p0", "pkg_2p0_2p25", ...
    "pkg_2p25_2p5", "pkg_2p5_2p75", "pkg_gt_2p75"];
cfg.screen.packageClassCounts = [8 8 8 6 5 0];
cfg.screen.keepTopUnconstrained = 0;

cfg.bumper.xBumpMaxGrid_m = [0.075 0.10 0.15];
cfg.bumper.FstopDesignGrid_N = [500 1000 2000];
cfg.bumper.stopExponentGrid = [1.0 2.0];
cfg.bumper.stopZetaGrid = [0.15];
cfg.bumper.minQStop_m = 0.03;
cfg.bumper.maxStopForce_N = 4000;
cfg.bumper.maxMainStopForce_N = 2000;
cfg.bumper.maxAccel_mps2 = 6*9.81;
cfg.bumper.maxContactFraction = 0.25;

cfg.stage.bumperScreen.dt_s = 0.006;
cfg.stage.bumperScreen.evalTime_s = 160;
cfg.stage.bumperScreen.warmupTime_s = 80;
cfg.stage.bumperScreen.nSeeds = 1;
cfg.stage.bumperScreen.baseModel = "wave_follower";
cfg.stage.bumperScreen.useParallel = true;

cfg.stage.loadRefine.dt_s = 0.006;
cfg.stage.loadRefine.evalTime_s = 256;
cfg.stage.loadRefine.warmupTime_s = 128;
cfg.stage.loadRefine.nSeeds = 2;
cfg.stage.loadRefine.baseModel = "wave_follower";
cfg.stage.loadRefine.useParallel = true;
cfg.stage.loadRefine.RloadMultipliers = [0.5 0.7 0.85 1.0 1.2 1.5 2.0];
cfg.stage.loadRefine.keepPerPackageClass = [8 8 8 6 5 0];

cfg.stage.final.dt_s = 0.005;
cfg.stage.final.evalTime_s = 400;
cfg.stage.final.warmupTime_s = 200;
cfg.stage.final.nSeeds = 5;
cfg.stage.final.baseModel = "wave_follower";
cfg.stage.final.useParallel = true;
cfg.stage.final.keepPerPackageClass = 5;
cfg.stage.final.nTopForFollowup = 10;

cfg.stage.stress.run = true;
cfg.stage.stress.dt_s = 0.006;
cfg.stage.stress.evalTime_s = 192;
cfg.stage.stress.warmupTime_s = 96;
cfg.stage.stress.nSeeds = 2;
cfg.stage.stress.baseModel = "wave_follower";
cfg.stage.stress.useParallel = true;
cfg.stage.stress.nCandidates = 8;

cfg.stage.rao.run = true;
cfg.stage.rao.dt_s = 0.005;
cfg.stage.rao.evalTime_s = 384;
cfg.stage.rao.warmupTime_s = 192;
cfg.stage.rao.nSeeds = 3;
cfg.stage.rao.baseModel = "rao_by_candidate";
cfg.stage.rao.useParallel = true;
cfg.stage.rao.nCandidates = 8;
cfg.stage.rao.variants = struct( ...
    'label', {"wave_follower", "rao_D0p40_zeta0p40", "rao_D0p40_zeta0p30", "rao_D0p40_zeta0p20"}, ...
    'model', {"wave_follower", "cylinder_2nd_order", "cylinder_2nd_order", "cylinder_2nd_order"}, ...
    'zeta',  {NaN,             0.40,                  0.30,                  0.20});

cfg.execution.useParallel = true;
cfg.execution.numWorkers = 8;
cfg.execution.prebuildPdeCaches = true;
cfg.execution.randomBaseSeed = 47281;
cfg.execution.figureDPI = 200;
cfg.execution.simulator = 'simulate_scaled_harvester_v7';
end

function cfg = validate_config_v7(cfg)
% Keep all package-class arrays synchronized with the package limits.
% This prevents indexing errors if packageLimits_m or the class buckets are shortened.
assert(numel(cfg.screen.packageClassEdges_m) == numel(cfg.screen.packageClassLabels) + 1, ...
    'cfg.screen.packageClassEdges_m must have exactly one more entry than cfg.screen.packageClassLabels.');
assert(numel(cfg.screen.packageClassCounts) == numel(cfg.screen.packageClassLabels), ...
    'cfg.screen.packageClassCounts must match cfg.screen.packageClassLabels.');
if ~isscalar(cfg.stage.loadRefine.keepPerPackageClass)
    assert(numel(cfg.stage.loadRefine.keepPerPackageClass) == numel(cfg.screen.packageClassLabels), ...
        'cfg.stage.loadRefine.keepPerPackageClass must be scalar or match cfg.screen.packageClassLabels.');
end
assert(all(diff(cfg.limits.packageLimits_m) > 0), ...
    'cfg.limits.packageLimits_m must be strictly increasing.');
assert(max(cfg.limits.packageLimits_m) <= max(cfg.screen.packageClassEdges_m(isfinite(cfg.screen.packageClassEdges_m))), ...
    'Largest package limit must be covered by cfg.screen.packageClassEdges_m.');
assert(all(cfg.bumper.stopZetaGrid > 0), ...
    'cfg.bumper.stopZetaGrid must contain positive damping ratios.');
end

function cfg = inherit_calibration_if_available(cfg)
J = read_json_if_exists(cfg.paths.emCalibrationJson);
if isfield(J, 'Rcoil_per_branch_Ohm'); cfg.validated.Rcoil_per_branch_Ohm = J.Rcoil_per_branch_Ohm; end
if isfield(J, 'Rshunt_Ohm'); cfg.validated.Rshunt_Ohm = J.Rshunt_Ohm; end
if isfield(J, 'RleadContact_Ohm'); cfg.validated.RleadContact_Ohm = J.RleadContact_Ohm; end
if isfield(J, 'emScaleFactor'); cfg.validated.emScaleFactor = J.emScaleFactor; end
if isfield(J, 'coilConnection'); cfg.validated.coilConnection_default = char(J.coilConnection); end
if isfield(J, 'pdeModelMode'); cfg.validated.pdeModelMode = char(J.pdeModelMode); end
C = read_json_if_exists(cfg.paths.coupledSummaryJson);
if isfield(C, 'c_visc_Ns_per_m'); cfg.validated.c_visc_Ns_per_m = C.c_visc_Ns_per_m; end
if isfield(C, 'Fc_N'); cfg.validated.Fc_N = C.Fc_N; end
if isfield(C, 'm_kg'); cfg.validated.m_ref_kg = C.m_kg; end
end

%% =====================================================================
%% SEA STATE PROCESSING
%% =====================================================================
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

% Some Copernicus files use QC=0 for no QC performed. If the strict QC
% filter is unexpectedly empty, fall back to numeric filtering rather than
% silently building an unrepresentative sea-state set.
if nnz(valid) < 100
    valid = isfinite(Hs) & isfinite(Tz) & ...
        Hs >= cfg.sea.HsRange_m(1) & Hs <= cfg.sea.HsRange_m(2) & ...
        Tz >= cfg.sea.TzRange_s(1) & Tz <= cfg.sea.TzRange_s(2);
end

Hs = Hs(valid); Hs = Hs(:);
Tz = Tz(valid); Tz = Tz(:);
timeDays = timeDays(valid); timeDays = timeDays(:);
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
    info = ncinfo(ncPath, varName);
    for k = 1:numel(info.Attributes)
        a = info.Attributes(k);
        if any(strcmpi(a.Name, {'_FillValue','missing_value'}))
            fv = double(a.Value);
            x(abs(x - fv) < eps(max(abs(fv),1))) = NaN;
        end
    end
catch
end
end

function [binT, repT] = build_representative_sea_states(cfg, seaRaw)
% v5-compatible representative-state selection:
%   1) bin the measured Hs/Tz population,
%   2) choose candidates from frequent, energy-important, and extreme bins,
%   3) assign every populated bin to the nearest selected representative so
%      the representative weights cover the whole measured distribution.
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

if numel(idx) > cfg.sea.nRepresentativeStates
    sub = binT(idx, :);
    pScore = normalize01_v7(sub.probability);
    eScore = normalize01_v7(sub.energy_proxy);
    hScore = normalize01_v7(sub.Hs_center_m);
    score = pScore + eScore + 0.25*hScore;
    [~, ord] = sort(score, 'descend');
    idx = idx(ord(1:cfg.sea.nRepresentativeStates));
end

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

function y = normalize01_v7(x)
x = double(x);
if max(x) > min(x)
    y = (x - min(x)) ./ (max(x) - min(x));
else
    y = zeros(size(x));
end
end

function repT = mark_operational_sea_states_v7(cfg, repT)
repT.is_operational = repT.Hs_m <= cfg.sea.operationalMaxHs_m;
if sum(repT.is_operational) < cfg.sea.minOperationalStates
    [~, ord] = sort(repT.Hs_m, 'ascend');
    repT.is_operational(:) = false;
    repT.is_operational(ord(1:min(cfg.sea.minOperationalStates, height(repT)))) = true;
end
repT.class = strings(height(repT),1);
repT.class(repT.is_operational) = "operational";
repT.class(~repT.is_operational) = "stress";
repT.operational_weight = zeros(height(repT),1);
w = repT.rep_weight .* double(repT.is_operational);
if sum(w) > 0
    repT.operational_weight = w ./ sum(w);
end
end

function Tscreen = select_screen_sea_states_v7(cfg, operationalSeaStates)
T = sortrows(operationalSeaStates, {'Hs_m','Tz_s'}, {'ascend','ascend'});
if isempty(T)
    Tscreen = operationalSeaStates;
    return;
end
nKeep = min(cfg.sea.quickScreenStates, height(T));
if nKeep == 1
    idx = 1;
elseif nKeep == 2
    idx = unique(round(linspace(1, height(T), 2)), 'stable');
else
    idx = unique(round(linspace(1, height(T), nKeep)), 'stable');
    while numel(idx) < nKeep
        add = setdiff(1:height(T), idx, 'stable');
        idx = [idx(:); add(1)]; %#ok<AGROW>
    end
end
Tscreen = T(idx, :);
Tscreen.rep_weight = Tscreen.rep_weight ./ sum(Tscreen.rep_weight, 'omitnan');
end

%% =====================================================================
%% SPECTRAL SCREEN
%% =====================================================================
function T = run_spectral_screen_v7(cfg, seaOper)
f = linspace(cfg.wave.fMin_Hz, cfg.wave.fMax_Hz, cfg.wave.nFreq).';
w = 2*pi*f;
nSea = height(seaOper);
Seta = zeros(numel(f), nSea);
for iSea = 1:nSea
    Seta(:,iSea) = sea_spectrum(cfg, f, seaOper.Hs_m(iSea), cfg.wave.Tp_over_Tz*seaOper.Tz_s(iSea));
end
rows = {};
idx = 0;
for nCoils = cfg.sweep.nCoilsGrid
    carriageLength = carriage_length_from_ncoils(cfg, nCoils);
    nScale = nCoils / cfg.design.prototypeNCoils;
    for m = cfg.sweep.movingMassGrid_kg
        totalMass = m + cfg.design.buoyStructuralMass_kg;
        for fn = cfg.sweep.fnGrid_Hz
            kEff = m * (2*pi*fn)^2;
            for iSc = 1:numel(cfg.scenarios)
                sc = cfg.scenarios(iSc);
                Kemf = cfg.screen.Kemf_ref_3coil_Vs_per_m * nScale * sc.emMul;
                RcoilEff = cfg.validated.Rcoil_per_branch_Ohm / max(nScale, eps);
                for Rload = cfg.sweep.RloadGrid_Ohm
                    Rseries = Rload + cfg.validated.Rshunt_Ohm + cfg.validated.RleadContact_Ohm + RcoilEff;
                    cEmTotal = Kemf^2 / max(Rseries, 1e-9);
                    loadFrac = Rload / max(Rseries, 1e-9);
                    cEmLoad = cEmTotal * loadFrac;
                    Psum = 0; qppMax = 0;
                    for iSea = 1:nSea
                        Sbase = Seta(:,iSea) * cfg.wave.baseMotionScale^2; % wave follower
                        c0 = cfg.validated.c_visc_Ns_per_m + cEmTotal;
                        Hq0 = (m*w.^2) ./ (kEff - m*w.^2 + 1i*c0*w);
                        qRms0 = sqrt(max(trapz(f, abs(Hq0).^2 .* Sbase), 0));
                        Xamp = max(0.5*cfg.screen.qpp_from_qrms_factor*qRms0, 1e-4);
                        omegaRef = 2*pi/max(seaOper.Tz_s(iSea), 1e-6);
                        cCoul = 4*(cfg.validated.Fc_N*sc.FcMul)/(pi*omegaRef*Xamp);
                        c = cfg.validated.c_visc_Ns_per_m + cEmTotal + cCoul;
                        Hq = (m*w.^2) ./ (kEff - m*w.^2 + 1i*c*w);
                        vRms = sqrt(max(trapz(f, w.^2 .* abs(Hq).^2 .* Sbase), 0));
                        qRms = sqrt(max(trapz(f, abs(Hq).^2 .* Sbase), 0));
                        qpp = cfg.screen.qpp_from_qrms_factor * qRms;
                        P = cEmLoad * vRms^2;
                        Psum = Psum + seaOper.rep_weight(iSea)*P;
                        qppMax = max(qppMax, qpp);
                    end
                    idx = idx + 1;
                    rows{idx,1} = struct('spectral_index', idx, 'scenario', string(sc.name), ...
                        'nCoils', double(nCoils), 'movingMass_kg', double(m), ...
                        'totalBuoyMass_kg', double(totalMass), 'movingMassFraction', double(m/totalMass), ...
                        'fn_target_Hz', double(fn), 'FcMul', double(sc.FcMul), 'emMul', double(sc.emMul), ...
                        'R_load_est_Ohm', double(Rload), 'ocean_weighted_power_est_W', double(Psum), ...
                        'max_qpp_est_m', double(qppMax), 'carriageLength_m', double(carriageLength), ...
                        'Lrod_required_est_m', double(carriageLength + qppMax + 2*cfg.design.endMargin_m)); %#ok<AGROW>
                end
            end
        end
    end
end
T = sortrows(struct2table(vertcat(rows{:})), 'ocean_weighted_power_est_W', 'descend');
end

function S = sea_spectrum(cfg, f, Hs, Tp)
f = f(:);
if cfg.wave.spectrumType == "jonswap"
    fp = 1/Tp;
    sigma = 0.07*ones(size(f)); sigma(f>fp) = 0.09;
    alpha = 0.076*(Hs^2*fp^4)^0.22; % only used before rescale
    g = 9.81;
    S = alpha*g^2*(2*pi)^(-4).*f.^(-5).*exp(-1.25*(fp./f).^4) .* ...
        cfg.wave.gammaJonswap.^exp(-((f-fp).^2)./(2*sigma.^2*fp^2));
else
    fp = 1/Tp;
    S = (5/16)*Hs^2*fp^4 .* f.^(-5) .* exp(-5/4*(fp./f).^4);
end
S(~isfinite(S)) = 0;
S(f<=0) = 0;
m0 = trapz(f, S);
if m0 > 0
    S = S * ((Hs/4)^2 / m0);
end
end

function Tbest = select_top_spectral_loads_per_design(Tspec, nLoadHints)
keys = compose('%s_N%d_M%.3f_FN%.3f_Fc%.3f_EM%.3f', Tspec.scenario, Tspec.nCoils, ...
    Tspec.movingMass_kg, Tspec.fn_target_Hz, Tspec.FcMul, Tspec.emMul);
[G, ~] = findgroups(keys);
rows = {};
for g = 1:max(G)
    Tg = sortrows(Tspec(G==g,:), 'ocean_weighted_power_est_W', 'descend');
    n = min(nLoadHints, height(Tg));
    for i = 1:n; rows{end+1,1} = Tg(i,:); end %#ok<AGROW>
end
Tbest = sortrows(vertcat(rows{:}), 'ocean_weighted_power_est_W', 'descend');
end

function Tcand = select_base_candidates_by_package_class(cfg, Tspec)
rows = {};
for ib = 1:numel(cfg.screen.packageClassLabels)
    lo = cfg.screen.packageClassEdges_m(ib);
    hi = cfg.screen.packageClassEdges_m(ib+1);
    if ib == 1
        mask = Tspec.Lrod_required_est_m <= hi;
    else
        mask = Tspec.Lrod_required_est_m > lo & Tspec.Lrod_required_est_m <= hi;
    end
    Tb = sortrows(Tspec(mask,:), 'ocean_weighted_power_est_W', 'descend');
    n = min(cfg.screen.packageClassCounts(ib), height(Tb));
    for i = 1:n
        rows{end+1,1} = base_candidate_from_spectral(cfg, Tb(i,:), cfg.screen.packageClassLabels(ib)); %#ok<AGROW>
    end
end
Tg = sortrows(Tspec, 'ocean_weighted_power_est_W', 'descend');
for i = 1:min(cfg.screen.keepTopUnconstrained, height(Tg))
    rows{end+1,1} = base_candidate_from_spectral(cfg, Tg(i,:), "global_top"); %#ok<AGROW>
end
if isempty(rows); Tcand = table(); return; end
Tcand = struct2table(vertcat(rows{:}));
key = compose('%s_N%d_M%.3f_FN%.3f_R%.3f_Fc%.3f_EM%.3f', Tcand.scenario, Tcand.nCoils, ...
    Tcand.movingMass_kg, Tcand.fn_target_Hz, Tcand.R_load_hint_Ohm, Tcand.FcMul, Tcand.emMul);
[~, ia] = unique(key, 'stable');
Tcand = Tcand(ia,:);
Tcand.candidateID = string(arrayfun(@(i) sprintf('B%04d', i), (1:height(Tcand)).', 'UniformOutput', false));
end

function row = base_candidate_from_spectral(cfg, Trow, classLabel)
row = struct();
row.candidateID = "";
row.source = "spectral_screen";
row.screen_class = string(classLabel);
row.variant_label = "base";
row.scenario = string(Trow.scenario);
row.nCoils = double(Trow.nCoils);
row.movingMass_kg = double(Trow.movingMass_kg);
row.totalBuoyMass_kg = double(Trow.totalBuoyMass_kg);
row.movingMassFraction = double(Trow.movingMassFraction);
row.fn_target_Hz = double(Trow.fn_target_Hz);
row.carriageLength_m = double(Trow.carriageLength_m);
row.FcMul = double(Trow.FcMul);
row.emMul = double(Trow.emMul);
row.Fc_N = cfg.validated.Fc_N * row.FcMul;
row.c_visc_Ns_per_m = cfg.validated.c_visc_Ns_per_m;
row.R_load_hint_Ohm = double(Trow.R_load_est_Ohm);
row.screen_power_est_W = double(Trow.ocean_weighted_power_est_W);
row.screen_Lrod_required_est_m = double(Trow.Lrod_required_est_m);
row.package_limit_m = NaN;
row.q_hard_limit_m = NaN;
row.x_bump_max_m = NaN;
row.F_stop_design_N = NaN;
row.stop_zeta = NaN;
row.k_stop_N_per_m = 0;
row.q_stop_m = 0;
row.n_stop_exponent = 2;
row.c_stop_Ns_per_m = 0;
row.rao_label = "wave_follower";
row.rao_model = "wave_follower";
row.rao_zeta = NaN;
end

%% =====================================================================
%% BUMPER CANDIDATES AND SELECTION
%% =====================================================================
function Tcand = expand_bumper_candidates_v7(cfg, Tbase)
if isempty(Tbase); Tcand = table(); return; end
rows = {};
for i = 1:height(Tbase)
    b = table2struct(Tbase(i,:));
    for Lpkg = cfg.limits.packageLimits_m
        qHard = 0.5*(Lpkg - b.carriageLength_m - 2*cfg.design.endMargin_m);
        if qHard <= cfg.bumper.minQStop_m; continue; end
        for xb = cfg.bumper.xBumpMaxGrid_m
            qStop = qHard - xb;
            if qStop < cfg.bumper.minQStop_m; continue; end
            for Fdes = cfg.bumper.FstopDesignGrid_N
                for nExp = cfg.bumper.stopExponentGrid
                    kStop = Fdes / max(xb^nExp, eps);
                    kt = nExp*kStop*max(xb,eps)^(nExp-1);
                    for zeta = cfg.bumper.stopZetaGrid
                        cStop = 2*zeta*sqrt(b.movingMass_kg*max(kt,eps));
                        r = b;
                        r.source = "package_bumper_grid";
                        r.package_limit_m = Lpkg;
                        r.q_hard_limit_m = qHard;
                        r.x_bump_max_m = xb;
                        r.F_stop_design_N = Fdes;
                        r.stop_zeta = zeta;
                        r.k_stop_N_per_m = kStop;
                        r.q_stop_m = qStop;
                        r.n_stop_exponent = nExp;
                        r.c_stop_Ns_per_m = cStop;
                        r.screen_class = package_class_label(cfg, Lpkg);
                        r.variant_label = sprintf('pkg%.2f_x%.3f_F%.0f_n%.1f_z%.2f_R%.2f', ...
                            Lpkg, xb, Fdes, nExp, zeta, r.R_load_hint_Ohm);
                        rows{end+1,1} = r; %#ok<AGROW>
                    end
                end
            end
        end
    end
end
if isempty(rows); Tcand = table(); return; end
Tcand = struct2table(vertcat(rows{:}));
key = compose('N%d_M%.2f_FN%.3f_S%s_R%.3f_P%.2f_X%.3f_F%.0f_N%.1f_Z%.2f', ...
    Tcand.nCoils, Tcand.movingMass_kg, Tcand.fn_target_Hz, Tcand.scenario, ...
    Tcand.R_load_hint_Ohm, Tcand.package_limit_m, Tcand.x_bump_max_m, ...
    Tcand.F_stop_design_N, Tcand.n_stop_exponent, Tcand.stop_zeta);
[~, ia] = unique(key, 'stable');
Tcand = Tcand(ia,:);
Tcand = sortrows(Tcand, {'package_limit_m','screen_power_est_W'}, {'ascend','descend'});
Tcand.candidateID = string(arrayfun(@(i) sprintf('V7%05d', i), (1:height(Tcand)).', 'UniformOutput', false));
end

function TloadCand = build_load_refinement_candidates_v7(cfg, TbumpAgg, TcandBumper)
if isempty(TbumpAgg); TloadCand = table(); return; end
T = sort_for_controlled_power(cfg, TbumpAgg);
rows = {};
classes = cfg.screen.packageClassLabels;
for ic = 1:numel(classes)
    cls = classes(ic);
    Tc = T(T.package_class == cls, :);
    nKeep = min(cfg.stage.loadRefine.keepPerPackageClass(min(ic, numel(cfg.stage.loadRefine.keepPerPackageClass))), height(Tc));
    for j = 1:nKeep
        id = Tc.candidateID(j);
        base = TcandBumper(TcandBumper.candidateID == id, :);
        if isempty(base); continue; end
        b = table2struct(base(1,:));
        Rlist = unique(round(b.R_load_hint_Ohm .* cfg.stage.loadRefine.RloadMultipliers, 4));
        Rlist = Rlist(Rlist >= 1.0 & Rlist <= 220);
        for R = Rlist(:).'
            r = b;
            r.R_load_hint_Ohm = R;
            r.source = "load_refinement";
            r.variant_label = sprintf('%s_load%.2f', char(b.variant_label), R);
            rows{end+1,1} = r; %#ok<AGROW>
        end
    end
end
if isempty(rows); TloadCand = table(); return; end
TloadCand = struct2table(vertcat(rows{:}));
key = compose('%s_R%.4f', TloadCand.candidateID, TloadCand.R_load_hint_Ohm);
[~, ia] = unique(key, 'stable');
TloadCand = TloadCand(ia,:);
TloadCand.candidateID = string(arrayfun(@(i) sprintf('LR%05d', i), (1:height(TloadCand)).', 'UniformOutput', false));
end

function Tfinal = select_final_candidates_v7(cfg, TloadAgg, TloadCand)
if isempty(TloadAgg); Tfinal = table(); return; end
T = sort_for_controlled_power(cfg, TloadAgg);
rows = {};
for cls = cfg.screen.packageClassLabels
    Tc = T(T.package_class == cls, :);
    n = min(cfg.stage.final.keepPerPackageClass, height(Tc));
    for i = 1:n
        id = Tc.candidateID(i);
        R = Tc.R_load_hint_Ohm(i);
        row = TloadCand(TloadCand.candidateID == id & abs(TloadCand.R_load_hint_Ohm - R) < 1e-9, :);
        if ~isempty(row); rows{end+1,1} = row(1,:); end %#ok<AGROW>
    end
end
if isempty(rows); Tfinal = table(); return; end
Tfinal = vertcat(rows{:});
if height(Tfinal) > 40; Tfinal = Tfinal(1:40,:); end
end

function Ttop = select_top_for_followup_v7(cfg, Tagg, Tcand, n)
if isempty(Tagg) || isempty(Tcand); Ttop = table(); return; end
T = sort_for_controlled_power(cfg, Tagg);
ids = T.candidateID(1:min(n,height(T)));
Ttop = Tcand(ismember(Tcand.candidateID, ids), :);
end

function Trao = expand_rao_variants_v7(cfg, Tbase)
rows = {};
for i = 1:height(Tbase)
    b = table2struct(Tbase(i,:));
    for iv = 1:numel(cfg.stage.rao.variants)
        v = cfg.stage.rao.variants(iv);
        r = b;
        r.rao_label = string(v.label);
        r.rao_model = string(v.model);
        r.rao_zeta = double(v.zeta);
        r.variant_label = sprintf('%s_%s', char(b.variant_label), char(v.label));
        rows{end+1,1} = r; %#ok<AGROW>
    end
end
Trao = struct2table(vertcat(rows{:}));
Trao.candidateID = string(arrayfun(@(i) sprintf('RAO%04d', i), (1:height(Trao)).', 'UniformOutput', false));
end

%% =====================================================================
%% TIME DOMAIN SIMULATION
%% =====================================================================
function Tout = run_time_domain_stage(cfg, Tcand, seaStates, stage, stageName)
if isempty(Tcand); Tout = table(); return; end
nCand = height(Tcand);
nSea = height(seaStates);
nSeeds = stage.nSeeds;
jobs = build_job_list_v7(nCand, nSea, nSeeds);
nJobs = size(jobs,1);

candList = cell(nCand,1);
for i = 1:nCand
    candList{i} = table2struct(Tcand(i,:));
end
seaList = cell(nSea,1);
for i = 1:nSea
    seaList{i} = seaStates(i,:);
end

% For the wave-follower stages the stochastic base motion depends only on
% sea state, seed, and stage timing. This cache builds each sea/seed trace
% once and broadcasts it to the workers while preserving the same seed logic
% used by the direct per-candidate simulation path.
baseCache = precompute_stage_base_cache_v7(cfg, Tcand, seaStates, stage, stageName, nSeeds);
if ~isempty(baseCache)
    log_msg(cfg, sprintf('%s base-motion cache: %d sea states x %d seeds precomputed', ...
        upper(char(stageName)), nSea, nSeeds), true);
end

usePool = cfg.execution.useParallel && stage.useParallel && parallel_available();
if usePool
    pool = ensure_parallel_pool(cfg);
    usePool = ~isempty(pool);
end
log_msg(cfg, sprintf('%s stage: %d candidates x %d sea states x %d seeds = %d simulations. Parallel=%d', ...
    upper(char(stageName)), nCand, nSea, nSeeds, nJobs, usePool), true);

rows = cell(nJobs,1);
progressEvery = max(1, round(double(getfield_default(stage, 'progressEvery', max(25, ceil(nJobs/100))))));
stageTic = tic;
completedJobs = 0;

if usePool
    dq = parallel.pool.DataQueue;
    progressListener = afterEach(dq, @(~) progress_update()); %#ok<NASGU>
    parfor ij = 1:nJobs
        iCand = jobs(ij,1);
        iSea  = jobs(ij,2);
        iSeed = jobs(ij,3);
        rows{ij} = run_one_case_v7(cfg, candList{iCand}, seaList{iSea}, iSea, iSeed, nSeeds, stage, stageName, baseCache);
        send(dq, ij);
    end
else
    for ij = 1:nJobs
        iCand = jobs(ij,1);
        iSea  = jobs(ij,2);
        iSeed = jobs(ij,3);
        if iSea == 1 && iSeed == 1
            cand = candList{iCand};
            log_msg(cfg, sprintf('%s candidate %d/%d: %s | pkg %.2f m | N=%d m=%.0f fn=%.2f R=%.2f Fstop=%.0f', ...
                upper(char(stageName)), iCand, nCand, char(cand.candidateID), cand.package_limit_m, ...
                cand.nCoils, cand.movingMass_kg, cand.fn_target_Hz, cand.R_load_hint_Ohm, cand.F_stop_design_N), true);
        end
        rows{ij} = run_one_case_v7(cfg, candList{iCand}, seaList{iSea}, iSea, iSeed, nSeeds, stage, stageName, baseCache);
        progress_update();
    end
end
Tout = struct2table(vertcat(rows{:}));

    function progress_update()
        completedJobs = completedJobs + 1;
        if completedJobs == 1 || mod(completedJobs, progressEvery) == 0 || completedJobs == nJobs
            elapsed_s = toc(stageTic);
            jobs_per_min = 60 * completedJobs / max(elapsed_s, eps);
            eta_min = (nJobs - completedJobs) / max(jobs_per_min, eps);
            log_msg(cfg, sprintf('%s progress: %d/%d (%.1f%%) | %.1f jobs/min | ETA %.1f min', ...
                upper(char(stageName)), completedJobs, nJobs, 100*completedJobs/nJobs, jobs_per_min, eta_min), true);
        end
    end
end

function jobs = build_job_list_v7(nCand, nSea, nSeeds)
jobs = zeros(nCand*nSea*nSeeds,3);
k = 0;
for iCand = 1:nCand
    for iSea = 1:nSea
        for iSeed = 1:nSeeds
            k = k + 1;
            jobs(k,:) = [iCand iSea iSeed];
        end
    end
end
end

function baseCache = precompute_stage_base_cache_v7(cfg, Tcand, seaStates, stage, stageName, nSeeds)
baseCache = {};
canReuse = true;
if isfield(stage, 'baseModel') && string(stage.baseModel) == "rao_by_candidate"
    canReuse = false;
end
if ismember('rao_model', Tcand.Properties.VariableNames)
    canReuse = canReuse && all(string(Tcand.rao_model) == "wave_follower");
end
if ~canReuse || isempty(Tcand) || isempty(seaStates)
    return;
end

% The candidate argument is ignored for wave_follower synthesis, but the
% function signature accepts it. Keep a real candidate struct for compatibility.
cand0 = table2struct(Tcand(1,:));
baseCache = cell(height(seaStates), nSeeds);
for iSea = 1:height(seaStates)
    seaRow = seaStates(iSea,:);
    for iSeed = 1:nSeeds
        seed = cfg.execution.randomBaseSeed + stage_seed_offset(stageName) + 100000*iSea + 1000*iSeed;
        [t, y] = synthesize_base_motion_v7(cfg, seaRow.Hs_m, seaRow.Tz_s, ...
            stage.warmupTime_s, stage.evalTime_s, stage.dt_s, seed, cand0);
        baseCache{iSea,iSeed} = struct('t_s', t, 'y_m', y, 'seed', seed);
    end
end
end

function row = run_one_case_v7(cfg, cand, seaRow, iSea, iSeed, nSeeds, stage, stageName, baseCache)
try
    seed = cfg.execution.randomBaseSeed + stage_seed_offset(stageName) + 100000*iSea + 1000*iSeed;
    if nargin >= 10 && ~isempty(baseCache)
        bc = baseCache{iSea, iSeed};
        t = bc.t_s;
        y = bc.y_m;
        seed = bc.seed;
    else
        [t, y] = synthesize_base_motion_v7(cfg, seaRow.Hs_m, seaRow.Tz_s, stage.warmupTime_s, ...
            stage.evalTime_s, stage.dt_s, seed, cand);
    end
    design = make_design_v7(cfg, cand);
    excitation = struct('mode','timeseries', 't_s',t, 'y_m',y, 'period_s',stage.evalTime_s, ...
        'R_load_search',false, 'R_load_Ohm',cand.R_load_hint_Ohm);
    opt = make_opt_v7(cfg, design, cand.emMul, stage, cand.package_limit_m);
    r = feval(cfg.execution.simulator, design, excitation, opt);
    row = result_row_v7(cfg, r, cand, seaRow, iSea, iSeed, nSeeds, stageName, seed);
catch ME
    row = failed_row_v7(cfg, cand, seaRow, iSea, iSeed, nSeeds, stageName, ME.message);
end
end

function design = make_design_v7(cfg, cand)
design = struct();
design.nCoils = double(cand.nCoils);
design.fn_target_Hz = double(cand.fn_target_Hz);
design.m_kg = double(cand.movingMass_kg);
design.carriageLength_m = double(cand.carriageLength_m);
design.endMargin_m = cfg.design.endMargin_m;
design.k3_N_per_m3 = 0.0;
design.c_visc_Ns_per_m = double(cand.c_visc_Ns_per_m);
design.Fc_N = double(cand.Fc_N);
design.Fc_scaling_rule = 'none';
design.k_stop_N_per_m = double(cand.k_stop_N_per_m);
design.q_stop_m = double(cand.q_stop_m);
design.n_stop_exponent = double(cand.n_stop_exponent);
design.c_stop_Ns_per_m = double(cand.c_stop_Ns_per_m);
design.q_hard_limit_m = double(cand.q_hard_limit_m);
design.x_bump_max_m = double(cand.x_bump_max_m);
design.F_stop_design_N = double(cand.F_stop_design_N);
design.package_limit_m = double(cand.package_limit_m);
design.turnsPerCoil = cfg.coil.turnsPerCoil;
design.coilID_mm = cfg.coil.coilID_mm;
design.coilOD_mm = cfg.coil.coilOD_mm;
design.coilActiveLength_mm = cfg.coil.coilActiveLength_mm;
design.coilRadialLayers = cfg.coil.coilRadialLayers;
design.coilAxialTurnsPerLayer = cfg.coil.coilAxialTurnsPerLayer;
design.magneticPeriod_m = cfg.coil.magneticPeriod_m;
design.coilPitch_m = cfg.design.coilPitch_m;
offsets = make_coil_offsets_local(design.nCoils, cfg.design.coilPitch_m);
design.coilCenterOffsets_unfolded_m = offsets;
design.coilCenterOffsets_m = offsets;
if cfg.design.foldCoilOffsetsForPeriodicPde && strcmpi(cfg.validated.pdeModelMode, 'periodic_window')
    design.coilCenterOffsets_m = fold_offsets_to_period_local(offsets, cfg.coil.magneticPeriod_m);
end
design.coilPolarity = make_alternating_polarity_local(design.nCoils);
end

function opt = make_opt_v7(cfg, design, emMul, stage, packageLimit)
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
opt.packagingLimit_m = packageLimit;
opt.targetPower_W = cfg.limits.targetPower_W;
opt.maxCoilCurrent_A = cfg.limits.maxCoilCurrent_A;
opt.m_ref_kg = cfg.validated.m_ref_kg;
opt.carriageLength_ref_m = cfg.validated.carriageLength_ref_m;
opt.Fc_ref_N = design.Fc_N;
opt.figureDPI = cfg.execution.figureDPI;
end

function [t, y] = synthesize_base_motion_v7(cfg, Hs, Tz, warmupTime_s, evalTime_s, dt_s, seed, cand)
rng(double(seed), 'twister');
t = (-warmupTime_s : dt_s : evalTime_s).';
f = linspace(cfg.wave.fMin_Hz, cfg.wave.fMax_Hz, cfg.wave.nFreq).';
Tp = cfg.wave.Tp_over_Tz*Tz;
Seta = sea_spectrum(cfg, f, Hs, Tp);
H = ones(size(f));
if isfield(cand, 'rao_model') && string(cand.rao_model) == "cylinder_2nd_order"
    zeta = cand.rao_zeta;
    if ~isfinite(zeta); zeta = cfg.buoy.zeta; end
    H = cylinder_heave_rao(cfg, f, cand.totalBuoyMass_kg, zeta);
end
Sbase = abs(H).^2 .* Seta * cfg.wave.baseMotionScale^2;
phase = 2*pi*rand(size(f)) + angle(H);
df = mean(diff(f));
amp = sqrt(2*Sbase*df);
y = zeros(size(t));
for k = 1:numel(f)
    y = y + amp(k).*cos(2*pi*f(k).*t + phase(k));
end
if cfg.wave.removeMean; y = y - mean(y, 'omitnan'); end
if cfg.wave.rescaleToHs
    sig = std(y(t>=0), 'omitnan');
    targetSig = sqrt(max(trapz(f, Sbase),0));
    if sig > 0 && targetSig > 0; y = y * (targetSig/sig); end
end
end

function H = cylinder_heave_rao(cfg, f, M_buoy, zeta)
D = cfg.buoy.diameter_m;
Aw = pi*(D/2)^2;
rho = cfg.buoy.water_density_kg_per_m3;
g = cfg.buoy.g_m_per_s2;
kh = rho*g*Aw;
draft = M_buoy/(rho*Aw);
Ma = cfg.buoy.addedMassCoeff_Ca*rho*Aw*draft;
Meff = M_buoy + Ma;
B = 2*zeta*sqrt(kh*Meff);
w = 2*pi*f(:);
H = kh ./ (kh - Meff*w.^2 + 1i*B*w);
H(~isfinite(H)) = 0;
end

%% =====================================================================
%% RESULT ROWS AND AGGREGATION
%% =====================================================================
function row = result_row_v7(cfg, r, cand, sea, iSea, iSeed, nSeeds, stageName, seed)
row = common_row_v7(cfg, cand, sea, iSea, iSeed, nSeeds, stageName);
row.status = string(r.status);
row.message = string(r.message);
row.wave_seed = double(seed);
row.R_load_Ohm = double(r.R_load_Ohm);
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
row.currentFeasible = logical(r.currentFeasible);
row.rodLengthFeasible = logical(r.rodLengthFeasible);
row.feasible = logical(r.feasible);
row.c_em_eff_Ns_per_m = double(r.c_em_eff_Ns_per_m);
row.zeta_eff = double(r.zeta_eff);
row.a_carriage_peak_mps2 = double(getfield_default(r, 'a_carriage_peak_mps2', NaN));
if isfield(r, 'stops')
    row.stop_contact_fraction = double(getfield_default(r.stops, 'time_fraction_in_contact', 0));
    row.stop_contact_events = double(getfield_default(r.stops, 'contact_events', 0));
    row.x_bump_peak_m = double(getfield_default(r.stops, 'max_penetration_m', 0));
    row.bottomed_out = logical(getfield_default(r.stops, 'bottomed_out', false));
    row.F_stop_peak_N = double(getfield_default(r.stops, 'F_stop_peak_N', 0));
    row.F_stop_rms_N = double(getfield_default(r.stops, 'F_stop_rms_N', 0));
    row.stop_spring_energy_peak_J = double(getfield_default(r.stops, 'stop_spring_energy_peak_J', 0));
    row.stop_damping_energy_J = double(getfield_default(r.stops, 'stop_damping_energy_J', 0));
    row.stop_damping_mean_power_W = double(getfield_default(r.stops, 'stop_damping_mean_power_W', 0));
    row.stop_energy_per_contact_J = double(getfield_default(r.stops, 'stop_energy_per_contact_J', 0));
else
    row.stop_contact_fraction = 0; row.stop_contact_events = 0; row.x_bump_peak_m = 0;
    row.bottomed_out = false; row.F_stop_peak_N = 0; row.F_stop_rms_N = 0;
    row.stop_spring_energy_peak_J = 0; row.stop_damping_energy_J = 0;
    row.stop_damping_mean_power_W = 0; row.stop_energy_per_contact_J = 0;
end
row.controlled_feasible = row.currentFeasible && ~row.bottomed_out && ...
    row.F_stop_peak_N <= cfg.bumper.maxStopForce_N && ...
    (isnan(row.a_carriage_peak_mps2) || row.a_carriage_peak_mps2 <= cfg.bumper.maxAccel_mps2) && ...
    row.stop_contact_fraction <= cfg.bumper.maxContactFraction;
end

function row = failed_row_v7(cfg, cand, sea, iSea, iSeed, nSeeds, stageName, msg)
row = common_row_v7(cfg, cand, sea, iSea, iSeed, nSeeds, stageName);
row.status = "failed"; row.message = string(msg); row.wave_seed = NaN; row.R_load_Ohm = NaN;
row.Pavail_mean_W = NaN; row.Pbypass_mean_W = NaN; row.Vload_rms_V = NaN;
row.Iload_rms_A = NaN; row.Iload_peak_A = NaN; row.Icoil_rms_A_max = NaN;
row.q_pp_m = NaN; row.q_min_m = NaN; row.q_max_m = NaN; row.Lrod_required_m = NaN;
row.currentFeasible = false; row.rodLengthFeasible = false; row.feasible = false;
row.c_em_eff_Ns_per_m = NaN; row.zeta_eff = NaN; row.a_carriage_peak_mps2 = NaN;
row.stop_contact_fraction = NaN; row.stop_contact_events = NaN; row.x_bump_peak_m = NaN;
row.bottomed_out = true; row.F_stop_peak_N = NaN; row.F_stop_rms_N = NaN;
row.stop_spring_energy_peak_J = NaN; row.stop_damping_energy_J = NaN;
row.stop_damping_mean_power_W = NaN; row.stop_energy_per_contact_J = NaN;
row.controlled_feasible = false;
end

function row = common_row_v7(cfg, cand, sea, iSea, iSeed, nSeeds, stageName)
row = struct();
row.stage = string(stageName);
row.candidateID = string(cand.candidateID);
row.source = string(cand.source);
row.screen_class = string(cand.screen_class);
row.variant_label = string(cand.variant_label);
row.scenario = string(cand.scenario);
row.nCoils = double(cand.nCoils);
row.movingMass_kg = double(cand.movingMass_kg);
row.totalBuoyMass_kg = double(cand.totalBuoyMass_kg);
row.movingMassFraction = double(cand.movingMassFraction);
row.fn_target_Hz = double(cand.fn_target_Hz);
row.FcMul = double(cand.FcMul);
row.emMul = double(cand.emMul);
row.Fc_N = double(cand.Fc_N);
row.c_visc_Ns_per_m = double(cand.c_visc_Ns_per_m);
row.carriageLength_m = double(cand.carriageLength_m);
row.package_limit_m = double(cand.package_limit_m);
row.q_hard_limit_m = double(cand.q_hard_limit_m);
row.q_stop_m = double(cand.q_stop_m);
row.x_bump_max_m = double(cand.x_bump_max_m);
row.F_stop_design_N = double(cand.F_stop_design_N);
row.k_stop_coeff = double(cand.k_stop_N_per_m);
row.n_stop_exponent = double(cand.n_stop_exponent);
row.stop_zeta = double(cand.stop_zeta);
row.c_stop_Ns_per_m = double(cand.c_stop_Ns_per_m);
row.R_load_hint_Ohm = double(cand.R_load_hint_Ohm);
row.rao_label = string(cand.rao_label);
row.rao_model = string(cand.rao_model);
row.rao_zeta = double(cand.rao_zeta);
row.sea_state_id = string(sea.sea_state_id);
row.sea_state_index = double(iSea);
row.Hs_m = double(sea.Hs_m);
row.Tz_s = double(sea.Tz_s);
row.Tp_s = double(sea.Tp_s);
row.sea_class = string(sea.class);
row.rep_weight = double(sea.rep_weight);
row.seed_index = double(iSeed);
row.nSeeds = double(nSeeds);
row.row_weight = double(sea.rep_weight)/double(nSeeds);
end

function Tagg = aggregate_stage_v7(cfg, T, stageName)
if isempty(T); Tagg = table(); return; end

% Keep every attempted simulation in the aggregation.  Earlier versions
% discarded failed rows before forming the weighted mean, which could make a
% candidate look artificially good if it only failed in difficult sea states.
T.status = string(T.status);
keys = strcat(T.candidateID, '|', T.variant_label);
[G, keyVals] = findgroups(keys);
rows = cell(max(G),1);
for g = 1:max(G)
    A = T(G==g,:);
    % Preserve the previous script convention: simulator rows with
    % status=="no_feasible_load" are still attempted/usable rows.  The
    % aggregation fix is aimed at rows that were not successfully attempted
    % by the simulator wrapper, e.g. caught exceptions with status=="failed".
    okMask = A.status == "ok" | A.status == "no_feasible_load";
    nonOkMask = ~okMask;
    Aok = A(okMask,:);

    w = A.row_weight;
    w(~isfinite(w)) = 0;
    if sum(w) > 0
        wn = w/sum(w);
    else
        wn = w;
    end

    % Treat failed required simulations as zero contribution to the
    % weighted power instead of silently renormalising over successful rows.
    Pavail = A.Pavail_mean_W;
    Pbypass = A.Pbypass_mean_W;
    Pavail(nonOkMask | ~isfinite(Pavail)) = 0;
    Pbypass(nonOkMask | ~isfinite(Pbypass)) = 0;

    row = struct();
    row.stage = string(stageName);
    row.group_key = string(keyVals(g));
    fields = {'candidateID','source','screen_class','variant_label','scenario','rao_label','rao_model'};
    for k = 1:numel(fields); row.(fields{k}) = string(A.(fields{k})(1)); end
    nums = {'nCoils','movingMass_kg','totalBuoyMass_kg','movingMassFraction','fn_target_Hz','FcMul','emMul', ...
        'Fc_N','c_visc_Ns_per_m','carriageLength_m','package_limit_m','q_hard_limit_m','q_stop_m', ...
        'x_bump_max_m','F_stop_design_N','k_stop_coeff','n_stop_exponent','stop_zeta','c_stop_Ns_per_m', ...
        'R_load_hint_Ohm','rao_zeta'};
    for k = 1:numel(nums); row.(nums{k}) = A.(nums{k})(1); end

    row.n_rows = height(A);
    row.n_ok = sum(okMask);
    row.n_non_ok = sum(nonOkMask);
    row.non_ok_weight = sum(wn(nonOkMask));
    row.all_required_simulations_ok = row.n_non_ok == 0;
    row.n_sea_states = numel(unique(A.sea_state_id));
    row.n_seeds = numel(unique(A.seed_index));
    row.status_summary = strjoin(unique(A.status), ',');

    row.ocean_weighted_power_W = sum(wn .* Pavail, 'omitnan');
    row.ocean_weighted_bypass_power_W = sum(wn .* Pbypass, 'omitnan');
    row.annual_energy_kWh = row.ocean_weighted_power_W*8760/1000;
    row.max_single_state_power_W = max_omitnan_scalar_v7(Aok.Pavail_mean_W);
    row.max_q_pp_m = max_omitnan_scalar_v7(Aok.q_pp_m);
    row.Lrod_required_max_m = max_omitnan_scalar_v7(Aok.Lrod_required_m);
    row.max_Icoil_rms_A = max_omitnan_scalar_v7(Aok.Icoil_rms_A_max);
    row.max_Iload_peak_A = max_omitnan_scalar_v7(Aok.Iload_peak_A);
    row.max_a_carriage_peak_mps2 = max_omitnan_scalar_v7(Aok.a_carriage_peak_mps2);
    row.max_stop_contact_fraction = max_omitnan_scalar_v7(Aok.stop_contact_fraction);
    row.max_stop_contact_events = max_omitnan_scalar_v7(Aok.stop_contact_events);
    row.max_x_bump_peak_m = max_omitnan_scalar_v7(Aok.x_bump_peak_m);
    row.bottomed_out_any = any(A.bottomed_out);
    row.max_F_stop_peak_N = max_omitnan_scalar_v7(Aok.F_stop_peak_N);
    row.max_F_stop_rms_N = max_omitnan_scalar_v7(Aok.F_stop_rms_N);
    row.max_stop_spring_energy_peak_J = max_omitnan_scalar_v7(Aok.stop_spring_energy_peak_J);
    row.sum_stop_damping_energy_J = sum(Aok.stop_damping_energy_J, 'omitnan');
    row.max_stop_damping_mean_power_W = max_omitnan_scalar_v7(Aok.stop_damping_mean_power_W);
    row.max_stop_energy_per_contact_J = max_omitnan_scalar_v7(Aok.stop_energy_per_contact_J);

    row.current_feasible_all = row.all_required_simulations_ok && all(Aok.Icoil_rms_A_max <= cfg.limits.maxCoilCurrent_A);
    row.force_feasible_all = row.all_required_simulations_ok && row.max_F_stop_peak_N <= cfg.bumper.maxStopForce_N;
    row.accel_feasible_all = row.all_required_simulations_ok && ...
        (isnan(row.max_a_carriage_peak_mps2) || row.max_a_carriage_peak_mps2 <= cfg.bumper.maxAccel_mps2);
    row.contact_feasible_all = row.all_required_simulations_ok && row.max_stop_contact_fraction <= cfg.bumper.maxContactFraction;
    row.bottomout_feasible_all = row.all_required_simulations_ok && ~row.bottomed_out_any;
    row.controlled_feasible = row.current_feasible_all && row.force_feasible_all && ...
        row.accel_feasible_all && row.contact_feasible_all && row.bottomout_feasible_all;
    row.package_class = package_class_label(cfg, row.package_limit_m);
    rows{g} = row;
end
Tagg = sortrows(struct2table(vertcat(rows{:})), {'controlled_feasible','package_limit_m','ocean_weighted_power_W'}, {'descend','ascend','descend'});
end

function x = max_omitnan_scalar_v7(v)
if isempty(v)
    x = NaN;
    return;
end
v = v(isfinite(v));
if isempty(v)
    x = NaN;
else
    x = max(v);
end
end

function T = sort_for_controlled_power(cfg, T) %#ok<INUSD>
if isempty(T); return; end
T = sortrows(T, {'controlled_feasible','ocean_weighted_power_W'}, {'descend','descend'});
end

function Tbest = best_per_package_v7(cfg, T)
if isempty(T); Tbest = table(); return; end
rows = {};
for L = cfg.limits.packageLimits_m
    Tc = T(T.package_limit_m <= L & T.controlled_feasible, :);
    if isempty(Tc)
        rows{end+1,1} = struct('package_limit_m', L, 'candidateID', "none", 'ocean_weighted_power_W', NaN, ...
            'max_single_state_power_W', NaN, 'nCoils', NaN, 'movingMass_kg', NaN, 'fn_target_Hz', NaN, ...
            'R_load_hint_Ohm', NaN, 'F_stop_design_N', NaN, 'x_bump_max_m', NaN, 'max_F_stop_peak_N', NaN, ...
            'max_a_carriage_peak_mps2', NaN, 'max_stop_contact_fraction', NaN); %#ok<AGROW>
    else
        Tc = sortrows(Tc, 'ocean_weighted_power_W', 'descend');
        a = table2struct(Tc(1,:));
        rows{end+1,1} = struct('package_limit_m', L, 'candidateID', string(a.candidateID), ...
            'ocean_weighted_power_W', a.ocean_weighted_power_W, 'max_single_state_power_W', a.max_single_state_power_W, ...
            'nCoils', a.nCoils, 'movingMass_kg', a.movingMass_kg, 'fn_target_Hz', a.fn_target_Hz, ...
            'R_load_hint_Ohm', a.R_load_hint_Ohm, 'F_stop_design_N', a.F_stop_design_N, ...
            'x_bump_max_m', a.x_bump_max_m, 'max_F_stop_peak_N', a.max_F_stop_peak_N, ...
            'max_a_carriage_peak_mps2', a.max_a_carriage_peak_mps2, ...
            'max_stop_contact_fraction', a.max_stop_contact_fraction); %#ok<AGROW>
    end
end
Tbest = struct2table(vertcat(rows{:}));
end

function Tp = pareto_by_package_v7(T)
if isempty(T); Tp = table(); return; end
T = sortrows(T, {'package_limit_m','ocean_weighted_power_W'}, {'ascend','descend'});
keep = false(height(T),1); bestP = -Inf;
for i = 1:height(T)
    if T.controlled_feasible(i) && T.ocean_weighted_power_W(i) > bestP
        keep(i) = true; bestP = T.ocean_weighted_power_W(i);
    end
end
Tp = T(keep,:);
end

%% =====================================================================
%% STRESS STATES AND DIAGNOSTICS
%% =====================================================================
function T = build_stress_states_v7()
HsVals = [8 10 12]; TzVals = [8.5 9.5 11.0];
rows = {}; k = 0;
for Hs = HsVals
    for Tz = TzVals
        k = k + 1;
        rows{k,1} = struct('sea_state_id', sprintf('EX%02d_Hs%.1f_Tz%.1f', k, Hs, Tz), ...
            'Hs_m', Hs, 'Tz_s', Tz, 'Tp_s', 1.286*Tz, 'original_probability', NaN, ...
            'rep_weight', 1/9, 'class', "stress_extreme"); %#ok<AGROW>
    end
end
T = struct2table(vertcat(rows{:}));
end

function T = bumper_sanity_table(cfg)
rows = {}; k = 0;
for xb = cfg.bumper.xBumpMaxGrid_m
    for Fdes = cfg.bumper.FstopDesignGrid_N
        for nExp = cfg.bumper.stopExponentGrid
            k = k + 1;
            kStop = Fdes / xb^nExp;
            Fcalc = kStop*xb^nExp;
            Ecalc = kStop*xb^(nExp+1)/(nExp+1);
            rows{k,1} = struct('x_bump_max_m', xb, 'F_design_N', Fdes, 'n_exponent', nExp, ...
                'k_stop_coeff', kStop, 'F_at_x_bump_max_N', Fcalc, ...
                'spring_energy_at_x_J', Ecalc, 'force_error_N', Fcalc-Fdes, ...
                'passed', abs(Fcalc-Fdes) < 1e-9*max(Fdes,1)); %#ok<AGROW>
        end
    end
end
T = struct2table(vertcat(rows{:}));
end

%% =====================================================================
%% SMALL HELPERS
%% =====================================================================
function L = carriage_length_from_ncoils(cfg, nCoils)
activeSpan = cfg.design.coilActiveLength_m + (nCoils - 1)*cfg.design.coilPitch_m;
L = activeSpan + cfg.design.nonActiveStructureMargin_m;
end

function lbl = package_class_label(cfg, L)
edges = cfg.screen.packageClassEdges_m;
labels = cfg.screen.packageClassLabels;
ix = find(L <= edges(2:end), 1, 'first');
if isempty(ix); lbl = labels(end); else; lbl = labels(ix); end
end

function T = candidate_class_summary(Tcand)
if isempty(Tcand); T = table(); return; end
classes = unique(Tcand.screen_class, 'stable');
rows = {};
for i = 1:numel(classes)
    m = Tcand.screen_class == classes(i);
    rows{i,1} = struct('screen_class', classes(i), 'n_candidates', sum(m), ...
        'best_screen_power_W', max(Tcand.screen_power_est_W(m), [], 'omitnan'), ...
        'min_screen_Lrod_required_m', min(Tcand.screen_Lrod_required_est_m(m), [], 'omitnan'), ...
        'max_screen_Lrod_required_m', max(Tcand.screen_Lrod_required_est_m(m), [], 'omitnan')); %#ok<AGROW>
end
T = struct2table(vertcat(rows{:}));
end

function offsets = make_coil_offsets_local(nCoils, pitch)
idx = (0:nCoils-1) - (nCoils-1)/2;
offsets = idx(:).' * pitch;
end

function pol = make_alternating_polarity_local(nCoils)
pol = ones(1,nCoils);
for i = 1:nCoils
    if mod(i,2)==0; pol(i) = -1; end
end
end

function folded = fold_offsets_to_period_local(offsets, period)
folded = mod(offsets + period/2, period) - period/2;
end

function offset = stage_seed_offset(stageName)
switch char(stageName)
    case 'bumper_screen'; offset = 10000000;
    case 'load_refine'; offset = 20000000;
    case 'final'; offset = 30000000;
    case 'stress'; offset = 40000000;
    case 'rao_sensitivity'; offset = 50000000;
    otherwise; offset = 0;
end
end

function prebuild_pde_caches(cfg, nCoilsList)
for nCoils = reshape(nCoilsList,1,[])
    try
        d = struct();
        d.nCoils = nCoils; d.m_kg = 10; d.fn_target_Hz = 0.5;
        d.carriageLength_m = carriage_length_from_ncoils(cfg, nCoils);
        d.endMargin_m = cfg.design.endMargin_m;
        d.c_visc_Ns_per_m = cfg.validated.c_visc_Ns_per_m; d.Fc_N = cfg.validated.Fc_N;
        d.k_stop_N_per_m = 0; d.q_stop_m = 0; d.n_stop_exponent = 2; d.c_stop_Ns_per_m = 0;
        d.q_hard_limit_m = 0.8; d.x_bump_max_m = 0; d.F_stop_design_N = 0; d.package_limit_m = 1.8;
        d.turnsPerCoil = cfg.coil.turnsPerCoil; d.coilID_mm = cfg.coil.coilID_mm; d.coilOD_mm = cfg.coil.coilOD_mm;
        d.coilActiveLength_mm = cfg.coil.coilActiveLength_mm; d.coilRadialLayers = cfg.coil.coilRadialLayers;
        d.coilAxialTurnsPerLayer = cfg.coil.coilAxialTurnsPerLayer; d.magneticPeriod_m = cfg.coil.magneticPeriod_m;
        d.coilPitch_m = cfg.design.coilPitch_m; d.coilCenterOffsets_unfolded_m = make_coil_offsets_local(nCoils, cfg.design.coilPitch_m);
        d.coilCenterOffsets_m = fold_offsets_to_period_local(d.coilCenterOffsets_unfolded_m, cfg.coil.magneticPeriod_m);
        d.coilPolarity = make_alternating_polarity_local(nCoils);
        opt = make_opt_v7(cfg, d, 1.0, cfg.stage.bumperScreen, 1.8);
        p = struct('dummy',1); %#ok<NASGU>
        % Call simulator with a trivial short sine to trigger helper cache.
        exc = struct('mode','sinusoid','A_base_m',0.001,'T_base_s',4,'R_load_Ohm',10,'R_load_search',false);
        opt.nWarmupPeriods = 0; opt.nSimPeriods = 0.05; opt.dt_s = 0.01;
        feval(cfg.execution.simulator, d, exc, opt);
    catch ME
        fprintf('PDE cache warmup skipped/failed for N=%d: %s\n', nCoils, ME.message);
    end
end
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
pool = [];
try
    targetWorkers = max(1, round(double(cfg.execution.numWorkers)));
    p = gcp('nocreate');
    if isempty(p)
        try
            pool = parpool('Processes', targetWorkers);
        catch
            pool = parpool(targetWorkers);
        end
    else
        pool = p;
        if p.NumWorkers ~= targetWorkers
            warning(['Existing parallel pool has %d workers while cfg.execution.numWorkers is %d. ' ...
                'Using the existing pool to avoid deleting work in progress. Delete the pool before starting ' ...
                'the script if you want a different worker count.'], p.NumWorkers, targetWorkers);
        end
    end
catch ME
    warning('Could not start parallel pool; running serially. Reason: %s', ME.message);
    pool = [];
end
end

function J = read_json_if_exists(path)
J = struct();
if ~isfile(path); return; end
try
    J = jsondecode(fileread(path));
catch
    J = struct();
end
end

function v = getfield_default(s, name, defaultVal)
if isstruct(s) && isfield(s, name) && ~isempty(s.(name))
    v = s.(name);
else
    v = defaultVal;
end
end

function assert_file_exists(path, msg)
if ~isfile(path); error('%s\nMissing path: %s', msg, path); end
end

function write_text_file(path, txt)
fid = fopen(path, 'w');
if fid < 0; error('Could not open %s for writing.', path); end
fwrite(fid, txt); fclose(fid);
end

function log_msg(cfg, msg, echo)
if nargin < 3; echo = true; end
line = sprintf('[%s] %s', datestr(now, 'yyyy-mm-dd HH:MM:SS'), msg);
if echo; fprintf('%s\n', line); end
try
    fid = fopen(cfg.paths.runtimeLogPath, 'a');
    fprintf(fid, '%s\n', line);
    fclose(fid);
catch
end
end

function txt = runtime_summary_text(stageTimes)
fields = fieldnames(stageTimes);
lines = strings(numel(fields),1);
for i = 1:numel(fields)
    lines(i) = sprintf('%s: %s', fields{i}, format_duration(stageTimes.(fields{i})));
end
txt = strjoin(lines, newline);
end

function s = format_duration(sec)
if ~isfinite(sec); s = 'NaN'; return; end
h = floor(sec/3600); m = floor((sec-3600*h)/60); ss = sec - 3600*h - 60*m;
s = sprintf('%02dh %02dm %05.2fs', h, m, ss);
end

function print_header(cfg)
fprintf('\n========== OCEAN CONTROLLED-STROKE SWEEP v7 ==========\n');
fprintf('Script folder        : %s\n', cfg.paths.scriptDir);
fprintf('Output folder        : %s\n', cfg.paths.outputDir);
fprintf('Wave NetCDF          : %s\n', cfg.paths.waveNcPath);
fprintf('Main base model      : wave_follower\n');
fprintf('Package limits [m]   : %s\n', mat2str(cfg.limits.packageLimits_m));
fprintf('Moving masses [kg]   : %s\n', mat2str(cfg.sweep.movingMassGrid_kg));
fprintf('Load grid [ohm]      : %s\n', mat2str(cfg.sweep.RloadGrid_Ohm));
fprintf('Bumper x_max [m]     : %s\n', mat2str(cfg.bumper.xBumpMaxGrid_m));
fprintf('Bumper F_design [N]  : %s\n', mat2str(cfg.bumper.FstopDesignGrid_N));
fprintf('======================================================\n\n');
end
