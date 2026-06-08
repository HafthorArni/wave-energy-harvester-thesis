function run_03_S3_long_period_sinusoid()
%% run_03_S3_long_period_sinusoid.m
% =====================================================================
% Long-period sinusoidal scaling sweep for Chapter 8.
%
% Purpose:
%   Catalogue scaled harvester designs under slower prescribed sinusoidal
%   base motion. This remains an imposed-base diagnostic sweep, not an
%   ocean-wave or buoy-RAO simulation.
%
% Excitation cases:
%   A_base = 0.375 m, T_base = 6 s
%   A_base = 0.500 m, T_base = 8 s
%
% Workflow:
%   1) For every excitation case and technology scenario, run a structural
%      screen over coil count, moving mass, and target natural frequency.
%   2) Write each screen case to disk as it finishes.
%   3) Select long-rerun candidates from the screen results.
%   4) Re-run the selected candidates with a denser load grid and longer
%      integration.
%
% Required repository-relative files:
%   simulator/old_versions/simulate_scaled_harvester.m
%   simulator/helpers/
%   ../data/pde_fields/
%   ../results/00_model_calibration/01_em_replay/em_replay_calibration.json
%   ../results/00_model_calibration/02_coupled_validation_final_cycle_resolved/coupled_validation_summary.json
%
% Output folder:
%   ../results/03_S3_long_period_sinusoid/run_YYYYMMDD_HHMMSS/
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

cfg = default_config_v3(scriptDir);

% ---- File checks ----
assert_file_exists(fullfile(scriptDir, 'simulator', 'old_versions', 'simulate_scaled_harvester.m'), ...
    'simulate_scaled_harvester.m not found at simulator/old_versions/simulate_scaled_harvester.m.');
assert_file_exists(cfg.paths.emCalibrationJson, ...
    'Run model_calibration/run_02_replay_em_validation.m first.');
assert_file_exists(cfg.paths.coupledSummaryJson, ...
    ['Run validate_coupled_model.m first or copy ' ...
     'model_calibration/run_03_validate_coupled_model.m first.']);

emCalib = read_json_file(cfg.paths.emCalibrationJson);
cvCalib = read_json_file(cfg.paths.coupledSummaryJson);
cfg     = inherit_validated_parameters(cfg, emCalib, cvCalib);

outDir = cfg.paths.outputDir;
if ~exist(outDir, 'dir'); mkdir(outDir); end

cfg.paths.runtimeLogPath = fullfile(outDir, 'runtime_log.txt');
cfg.paths.screenAllCsv   = fullfile(outDir, 'screen_all_results_incremental.csv');
cfg.paths.candidateCsv   = fullfile(outDir, 'long_candidates_all_incremental.csv');
cfg.paths.longAllCsv     = fullfile(outDir, 'long_all_results_incremental.csv');
cfg.paths.caseSummaryCsv = fullfile(outDir, 'case_summary_incremental.csv');

write_text_file(fullfile(outDir, 'sweep_v3_config.json'), ...
    jsonencode(cfg, 'PrettyPrint', true));

log_msg(cfg, '========== SCALED DESIGN SWEEP v3 START ==========', true);
print_header_v3(cfg);
log_msg(cfg, sprintf('Output folder: %s', outDir), true);

% ---- Warm-up + PDE cache prebuild ----
warmTic = tic;
warm_up_and_prebuild(cfg);
warmElapsed = toc(warmTic);
log_msg(cfg, sprintf('Warm-up/cache stage finished in %s.', format_duration(warmElapsed)), true);

%% =================================================================== %%
%%   STAGE 1: SCREEN ALL EXCITATION x SCENARIO CASES                  %%
%% =================================================================== %%
log_msg(cfg, '========== STAGE 1: SCREEN SWEEP ==========', true);

screenTables = {};
candidateTables = {};
caseRows = {};
caseCounter = 0;
nExc = numel(cfg.excitationCases);
nSc  = numel(cfg.scenarios);
nCases = nExc * nSc;

for iExc = 1:nExc
    exc = cfg.excitationCases(iExc);
    for iSc = 1:nSc
        sc = cfg.scenarios(iSc);
        caseCounter = caseCounter + 1;
        caseTic = tic;

        log_msg(cfg, sprintf(['SCREEN CASE %02d/%02d: %s | %s | ' ...
            'A=%.3f m, T=%.3f s, f=%.4f Hz'], ...
            caseCounter, nCases, exc.label, sc.name, ...
            exc.A_base_m, exc.T_base_s, exc.f_force_Hz), true);

        Tscreen = run_screen_case(cfg, exc, sc);
        screenElapsed = toc(caseTic);

        screenFile = fullfile(outDir, sprintf('screen_%s_%s.csv', ...
            sanitize_filename(exc.label), sanitize_filename(sc.name)));
        writetable(Tscreen, screenFile);
        append_table(cfg.paths.screenAllCsv, Tscreen);
        screenTables{end+1,1} = Tscreen; %#ok<AGROW>

        Tcand = select_long_candidates_for_case(Tscreen, cfg);
        candFile = fullfile(outDir, sprintf('long_candidates_%s_%s.csv', ...
            sanitize_filename(exc.label), sanitize_filename(sc.name)));
        writetable(Tcand, candFile);
        append_table(cfg.paths.candidateCsv, Tcand);
        candidateTables{end+1,1} = Tcand; %#ok<AGROW>

        caseRow = build_case_summary_row(Tscreen, Tcand, exc, sc, ...
            'screen', screenElapsed, "screen_done");
        Tcase = struct2table(caseRow);
        append_table(cfg.paths.caseSummaryCsv, Tcase);
        caseRows{end+1,1} = Tcase; %#ok<AGROW>

        bestP = safe_max_power(Tscreen);
        nFive = sum(Tscreen.status == "ok" & Tscreen.Pavail_mean_W >= cfg.selection.powerFloor_W);
        log_msg(cfg, sprintf(['SCREEN CASE DONE: %s | %s in %s. ' ...
            'Rows=%d, candidates=%d, best screen P=%.3f W, rows >= %.1f W: %d'], ...
            exc.label, sc.name, format_duration(screenElapsed), height(Tscreen), ...
            height(Tcand), bestP, cfg.selection.powerFloor_W, nFive), true);
        log_msg(cfg, sprintf('  Wrote: %s', screenFile), false);
        log_msg(cfg, sprintf('  Wrote: %s', candFile), false);
    end
end

TallScreen = vertcat_tables(screenTables);
TallCand   = vertcat_tables(candidateTables);
writetable(TallScreen, fullfile(outDir, 'screen_all_results.csv'));
writetable(TallCand,   fullfile(outDir, 'long_candidates_all.csv'));

screenTotalElapsed = toc(scriptStart);
log_msg(cfg, sprintf('All screen cases finished after %s.', format_duration(screenTotalElapsed)), true);
log_msg(cfg, sprintf('Screen rows total: %d. Long candidates selected: %d.', ...
    height(TallScreen), height(TallCand)), true);

%% =================================================================== %%
%%   STAGE 2: LONG RE-RUN SELECTED CANDIDATES                          %%
%% =================================================================== %%
log_msg(cfg, '========== STAGE 2: LONG RE-RUNS ==========', true);

longTables = {};
longCaseCounter = 0;
for iExc = 1:nExc
    exc = cfg.excitationCases(iExc);
    for iSc = 1:nSc
        sc = cfg.scenarios(iSc);
        longCaseCounter = longCaseCounter + 1;

        cands = TallCand(TallCand.excitation_label == string(exc.label) & ...
                         TallCand.scenario == string(sc.name), :);
        if isempty(cands)
            log_msg(cfg, sprintf('LONG CASE %02d/%02d: %s | %s skipped; no candidates.', ...
                longCaseCounter, nCases, exc.label, sc.name), true);
            continue;
        end

        longTic = tic;
        log_msg(cfg, sprintf('LONG CASE %02d/%02d: %s | %s | candidates=%d', ...
            longCaseCounter, nCases, exc.label, sc.name, height(cands)), true);

        Tlong = run_long_candidates(cfg, exc, sc, cands);
        longElapsed = toc(longTic);

        longFile = fullfile(outDir, sprintf('long_%s_%s.csv', ...
            sanitize_filename(exc.label), sanitize_filename(sc.name)));
        writetable(Tlong, longFile);
        append_table(cfg.paths.longAllCsv, Tlong);
        longTables{end+1,1} = Tlong; %#ok<AGROW>

        caseRow = build_case_summary_row(Tlong, cands, exc, sc, ...
            'long', longElapsed, "long_done");
        Tcase = struct2table(caseRow);
        append_table(cfg.paths.caseSummaryCsv, Tcase);
        caseRows{end+1,1} = Tcase; %#ok<AGROW>

        bestP = safe_max_power(Tlong);
        nFive = sum(Tlong.status == "ok" & Tlong.Pavail_mean_W >= cfg.selection.powerFloor_W);
        log_msg(cfg, sprintf(['LONG CASE DONE: %s | %s in %s. ' ...
            'Rows=%d, best long P=%.3f W, rows >= %.1f W: %d'], ...
            exc.label, sc.name, format_duration(longElapsed), height(Tlong), ...
            bestP, cfg.selection.powerFloor_W, nFive), true);
        log_msg(cfg, sprintf('  Wrote: %s', longFile), false);
    end
end

TallLong = vertcat_tables(longTables);
if ~isempty(TallLong)
    writetable(TallLong, fullfile(outDir, 'long_all_results.csv'));
else
    TallLong = make_empty_result_table();
end

% Final candidate table: long results sorted by power.
if isempty(TallLong) || ~ismember('status', TallLong.Properties.VariableNames)
    finalT = table();
else
    finalMask = TallLong.status == "ok" & TallLong.feasible & isfinite(TallLong.Pavail_mean_W);
    finalT = sort_table_desc(TallLong(finalMask, :), 'Pavail_mean_W');
end
writetable(finalT, fullfile(outDir, 'final_candidates_long_reruns.csv'));

caseSummary = vertcat_tables(caseRows);
if ~isempty(caseSummary)
    writetable(caseSummary, fullfile(outDir, 'case_summary.csv'));
end

%% =================================================================== %%
%%   FINAL SUMMARY                                                      %%
%% =================================================================== %%
totalElapsed = toc(scriptStart);
summary = build_summary_v3(TallScreen, TallCand, TallLong, finalT, cfg, ...
    totalElapsed, warmElapsed);
write_text_file(fullfile(outDir, 'scaled_sweep_v3_summary.json'), ...
    jsonencode(summary, 'PrettyPrint', true));
write_runtime_summary_text(cfg, summary);

log_msg(cfg, '========== DONE ==========', true);
log_msg(cfg, sprintf('Outputs written to: %s', outDir), true);
log_msg(cfg, sprintf('Total runtime: %s', format_duration(totalElapsed)), true);
log_msg(cfg, sprintf('Screen rows: %d', height(TallScreen)), true);
log_msg(cfg, sprintf('Long candidate rows: %d', height(TallCand)), true);
log_msg(cfg, sprintf('Long result rows: %d', height(TallLong)), true);
if ~isempty(finalT)
    log_msg(cfg, sprintf('Best feasible long-rerun power: %.3f W', finalT.Pavail_mean_W(1)), true);
else
    log_msg(cfg, 'No feasible long-rerun candidates were found.', true);
end
end


%% ===================================================================== %%
%%                                CONFIG                                 %%
%% ===================================================================== %%
function cfg = default_config_v3(scriptDir)
cfg = struct();

cfg.paths.scriptDir = scriptDir;
cfg.paths.outputBaseDir = fullfile(scriptDir, '..', 'results', '03_S3_long_period_sinusoid');
cfg.paths.outputDir = fullfile(cfg.paths.outputBaseDir, ...
    ['run_' datestr(now, 'yyyymmdd_HHMMSS')]);
cfg.paths.emCalibrationJson = fullfile(scriptDir, '..', 'results', '00_model_calibration', '01_em_replay', 'em_replay_calibration.json');
cfg.paths.coupledSummaryJson = fullfile(scriptDir, '..', 'results', '00_model_calibration', '02_coupled_validation_final_cycle_resolved', 'coupled_validation_summary.json');
cfg.paths.pdeFieldDir = fullfile(scriptDir, '..', 'data', 'pde_fields');
cfg.paths.pdeCacheFolder = fullfile(cfg.paths.outputDir, 'pde_cache');

% Paired excitation cases only. Do not expand this as a full factorial grid.
cfg.excitationCases = struct( ...
    'label',      {'A0p375_T6p0', 'A0p500_T8p0'}, ...
    'mode',       {'sinusoid',    'sinusoid'}, ...
    'A_base_m',   {0.375,         0.500}, ...
    'T_base_s',   {6.0,           8.0}, ...
    'f_force_Hz', {1/6.0,         1/8.0});

% Technology scenarios.
cfg.scenarios = struct( ...
    'name',  {'baseline', 'low_friction', 'higher_EM', 'modest_combined'}, ...
    'FcMul', {1.00,       0.25,           1.00,        0.25}, ...
    'emMul', {1.00,       1.00,           1.50,        1.50});

% Catalogue design grid.
cfg.sweep.nCoilsGrid  = [3, 6, 9, 12, 18, 24];
cfg.sweep.massGrid_kg = [20, 30, 40];
cfg.sweep.fnRatioGrid = [0.75, 1.00, 1.25];
cfg.sweep.connection  = "parallel_exact";

% Load optimisation grids.
cfg.sweep.R_load_range_screen = logspace(log10(3), log10(150), 9);
cfg.sweep.R_load_range_long   = logspace(log10(4), log10(180), 19);

% Candidate selection per excitation/scenario case.
% This keeps the first run bounded while still retaining a catalogue of
% high-power and good-margin designs.
cfg.selection.powerFloor_W = 5.0;
cfg.selection.nTopPower = 2;
cfg.selection.nBestMarginAboveFloor = 2;
cfg.selection.nBestMarginRelative = 1;
cfg.selection.relativePowerForMargin = 0.50;  % margin pick must be >= 50% of case best
cfg.selection.maxCandidatesPerCase = 5;

% Numerics: screen vs long re-run.
cfg.numerics.dt_s = 0.002;
cfg.numerics.vSmooth_mps = 0.004;

cfg.numerics.screen_n_natural    = 2.5;
cfg.numerics.screen_n_force_min  = 2;
cfg.numerics.screen_nSimPeriods  = 5;

cfg.numerics.long_n_natural    = 5.0;
cfg.numerics.long_n_force_min  = 3;
cfg.numerics.long_nSimPeriods  = 16;

% Feasibility limits.
cfg.limits.packagingLimit_m = 1.80;
cfg.limits.targetPower_W = 10.0;
cfg.limits.maxCoilCurrent_A = 5.0;

% Fixed coil / carriage geometry family.
cfg.design.coilPitch_m = 0.030;
cfg.design.coilActiveLength_m = 0.027;
cfg.design.endMargin_m = 0.05;
cfg.design.k3_N_per_m3 = 0.0;
cfg.design.foldCoilOffsetsForPeriodicPde = true;
cfg.design.prototypeNCoils = 3;
cfg.design.prototypeCarriageLength_m = 0.14;
cfg.design.nonActiveStructureMargin_m = ...
    cfg.design.prototypeCarriageLength_m - ...
    (cfg.design.coilActiveLength_m + ...
     (cfg.design.prototypeNCoils - 1)*cfg.design.coilPitch_m);

cfg.coil.turnsPerCoil = 800;
cfg.coil.coilID_mm = 29.2;
cfg.coil.coilOD_mm = 45.8;
cfg.coil.coilActiveLength_mm = 27.0;
cfg.coil.coilRadialLayers = 16;
cfg.coil.coilAxialTurnsPerLayer = 50;
cfg.coil.magneticPeriod_m = 0.060;

% Execution.
cfg.execution.useParallel = true;
cfg.execution.numWorkers = 8;
cfg.execution.prebuildPdeCaches = true;
cfg.execution.figureDPI = 200;

% Validated baseline values. These are overwritten where possible by
% inherit_validated_parameters().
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
end


function cfg = inherit_validated_parameters(cfg, emCalib, cvCalib)
cfg.validated.Rcoil_per_branch_Ohm = getfield_default(emCalib, 'Rcoil_per_branch_Ohm', cfg.validated.Rcoil_per_branch_Ohm);
cfg.validated.Rshunt_Ohm           = getfield_default(emCalib, 'Rshunt_Ohm',           cfg.validated.Rshunt_Ohm);
cfg.validated.RleadContact_Ohm     = getfield_default(emCalib, 'RleadContact_Ohm',     cfg.validated.RleadContact_Ohm);
cfg.validated.emScaleFactor        = getfield_default(emCalib, 'emScaleFactor',        cfg.validated.emScaleFactor);
if isfield(emCalib, 'pdeModelMode'); cfg.validated.pdeModelMode = char(emCalib.pdeModelMode); end
cfg.validated.c_visc_Ns_per_m = getfield_default(cvCalib, 'c_visc_Ns_per_m', cfg.validated.c_visc_Ns_per_m);
cfg.validated.Fc_N            = getfield_default(cvCalib, 'Fc_N',            cfg.validated.Fc_N);
cfg.validated.m_ref_kg        = getfield_default(cvCalib, 'm_kg',            cfg.validated.m_ref_kg);
end


%% ===================================================================== %%
%%                       DESIGN / EXCITATION / OPT                       %%
%% ===================================================================== %%
function design = make_design(cfg, nCoils, fn_Hz, mass_kg, FcMul)
design = struct();
design.nCoils = double(nCoils);
design.fn_target_Hz = double(fn_Hz);
design.m_kg = double(mass_kg);
design.carriageLength_m = carriage_length_from_ncoils(cfg, nCoils);
design.endMargin_m = cfg.design.endMargin_m;
design.k3_N_per_m3 = cfg.design.k3_N_per_m3;

design.c_visc_Ns_per_m = cfg.validated.c_visc_Ns_per_m;
design.Fc_N            = cfg.validated.Fc_N * FcMul;
design.Fc_scaling_rule = 'none';

design.turnsPerCoil = cfg.coil.turnsPerCoil;
design.coilID_mm = cfg.coil.coilID_mm;
design.coilOD_mm = cfg.coil.coilOD_mm;
design.coilActiveLength_mm = cfg.coil.coilActiveLength_mm;
design.coilRadialLayers = cfg.coil.coilRadialLayers;
design.coilAxialTurnsPerLayer = cfg.coil.coilAxialTurnsPerLayer;
design.magneticPeriod_m = cfg.coil.magneticPeriod_m;
design.coilPitch_m = cfg.design.coilPitch_m;

offsetsUnfolded_m = make_coil_offsets(nCoils, cfg.design.coilPitch_m);
design.coilCenterOffsets_unfolded_m = offsetsUnfolded_m;
design.coilCenterOffsets_m = offsetsUnfolded_m;
if cfg.design.foldCoilOffsetsForPeriodicPde && ...
        strcmpi(cfg.validated.pdeModelMode, 'periodic_window')
    design.coilCenterOffsets_m = fold_offsets_to_period(offsetsUnfolded_m, ...
                                                        cfg.coil.magneticPeriod_m);
end
design.coilPolarity = make_alternating_polarity(nCoils);
end


function excitation = make_excitation(cfg, excCase, integrationMode)
excitation = struct();
excitation.mode = char(excCase.mode);
excitation.A_base_m = excCase.A_base_m;
excitation.T_base_s = excCase.T_base_s;
excitation.R_load_search = true;
switch lower(string(integrationMode))
    case "long"
        excitation.R_load_range_Ohm = cfg.sweep.R_load_range_long;
    otherwise
        excitation.R_load_range_Ohm = cfg.sweep.R_load_range_screen;
end
excitation.R_load_Ohm = excitation.R_load_range_Ohm( ...
    round(numel(excitation.R_load_range_Ohm)/2));
end


function opt = make_opt(cfg, excCase, design, emMul, integrationMode)
opt = struct();
opt.dt_s = cfg.numerics.dt_s;
opt.vSmooth_mps = cfg.numerics.vSmooth_mps;

fn_Hz = design.fn_target_Hz;
T_force = excCase.T_base_s;
if strcmpi(integrationMode, "long")
    n_natural   = cfg.numerics.long_n_natural;
    n_force_min = cfg.numerics.long_n_force_min;
    opt.nSimPeriods = cfg.numerics.long_nSimPeriods;
else
    n_natural   = cfg.numerics.screen_n_natural;
    n_force_min = cfg.numerics.screen_n_force_min;
    opt.nSimPeriods = cfg.numerics.screen_nSimPeriods;
end
n_warm_natural_units = ceil(n_natural / max(1e-6, fn_Hz * T_force));
opt.nWarmupPeriods = max(n_force_min, n_warm_natural_units);

opt.coilConnection = char(cfg.sweep.connection);
opt.pdeModelMode = char(cfg.validated.pdeModelMode);
opt.Rcoil_per_branch_Ohm = cfg.validated.Rcoil_per_branch_Ohm;
opt.Rshunt_Ohm = cfg.validated.Rshunt_Ohm;
opt.RleadContact_Ohm = cfg.validated.RleadContact_Ohm;
opt.emScaleFactor = cfg.validated.emScaleFactor * emMul;

% Disable JSON re-application so emMul actually sticks.
opt.emCalibrationJsonPath = fullfile(cfg.paths.outputDir, ...
    '__do_not_reapply_em_calibration__.json');

opt.pdeFieldDir = cfg.paths.pdeFieldDir;
opt.pdeFieldCsvPath = fullfile(cfg.paths.pdeFieldDir, 'field_PDE_case_A_coil_window.csv');
opt.pdeFieldJsonPath = fullfile(cfg.paths.pdeFieldDir, 'field_PDE_case_A_coil_window.json');

opt.pdeCacheFolder = fullfile(cfg.paths.pdeCacheFolder, ...
    sprintf('cache_N%02d', round(double(design.nCoils))));
if ~exist(opt.pdeCacheFolder, 'dir'); mkdir(opt.pdeCacheFolder); end

opt.pdeLookupPointsPerPeriod = 1200;
opt.forceRebuildPdeLookup = false;
if strcmpi(integrationMode, "long")
    opt.nLoadPoints = numel(cfg.sweep.R_load_range_long);
else
    opt.nLoadPoints = numel(cfg.sweep.R_load_range_screen);
end

opt.packagingLimit_m = cfg.limits.packagingLimit_m;
opt.targetPower_W = cfg.limits.targetPower_W;
opt.maxCoilCurrent_A = cfg.limits.maxCoilCurrent_A;

opt.m_ref_kg = cfg.validated.m_ref_kg;
opt.carriageLength_ref_m = cfg.validated.carriageLength_ref_m;
opt.Fc_ref_N = design.Fc_N;
opt.figureDPI = cfg.execution.figureDPI;
end


function L = carriage_length_from_ncoils(cfg, nCoils)
L = cfg.design.coilActiveLength_m + ...
    (double(nCoils) - 1) * cfg.design.coilPitch_m + ...
    cfg.design.nonActiveStructureMargin_m;
L = max(L, cfg.design.prototypeCarriageLength_m);
end


function offsets = make_coil_offsets(nCoils, pitch_m)
offsets = ((1:double(nCoils)) - (double(nCoils) + 1)/2) * pitch_m;
end


function folded = fold_offsets_to_period(offsets, period_m)
folded = offsets - period_m .* round(offsets ./ period_m);
folded(abs(folded) < 1e-12) = 0;
end


function polarity = make_alternating_polarity(nCoils)
polarity = ones(1, double(nCoils));
polarity(2:2:end) = -1;
end


%% ===================================================================== %%
%%                              SCREENING                                %%
%% ===================================================================== %%
function T = run_screen_case(cfg, excCase, scenario)
nC = numel(cfg.sweep.nCoilsGrid);
nM = numel(cfg.sweep.massGrid_kg);
nR = numel(cfg.sweep.fnRatioGrid);
nTot = nC*nM*nR;

[Cg, Mg, Rg] = ndgrid(1:nC, 1:nM, 1:nR);
rows = cell(nTot, 1);

usePool = cfg.execution.useParallel && parallel_available();
if usePool
    pool = ensure_parallel_pool(cfg);
    fprintf('  Screen parfor over %d design points with %d workers. Load points per design: %d\n', ...
        nTot, pool.NumWorkers, numel(cfg.sweep.R_load_range_screen));
    dq = parallel.pool.DataQueue;
    counter = struct('tot', nTot, 't0', tic, 'label', sprintf('%s | %s screen', excCase.label, scenario.name));
    afterEach(dq, @(~) progress_print(counter));
    parfor ii = 1:nTot
        nCoils  = cfg.sweep.nCoilsGrid(Cg(ii));
        mass_kg = cfg.sweep.massGrid_kg(Mg(ii));
        fnRatio = cfg.sweep.fnRatioGrid(Rg(ii));
        fn_Hz   = fnRatio * excCase.f_force_Hz;
        rows{ii} = run_one_design_point(cfg, excCase, scenario, nCoils, ...
            fn_Hz, fnRatio, mass_kg, scenario.FcMul, scenario.emMul, ...
            "screen", ii, nTot, "screen");
        send(dq, ii);
    end
else
    fprintf('  Screen serial over %d design points. Load points per design: %d\n', ...
        nTot, numel(cfg.sweep.R_load_range_screen));
    t0 = tic;
    for ii = 1:nTot
        nCoils  = cfg.sweep.nCoilsGrid(Cg(ii));
        mass_kg = cfg.sweep.massGrid_kg(Mg(ii));
        fnRatio = cfg.sweep.fnRatioGrid(Rg(ii));
        fn_Hz   = fnRatio * excCase.f_force_Hz;
        rows{ii} = run_one_design_point(cfg, excCase, scenario, nCoils, ...
            fn_Hz, fnRatio, mass_kg, scenario.FcMul, scenario.emMul, ...
            "screen", ii, nTot, "screen");
        if mod(ii, max(1, round(nTot/10))) == 0 || ii == nTot
            fprintf('    %4d / %4d after %.1f min\n', ii, nTot, toc(t0)/60);
        end
    end
end

T = struct2table([rows{:}].');
T = movevars(T, {'excitation_label','scenario','A_base_m','T_base_s','f_force_Hz'}, 'Before', 1);
end


%% ===================================================================== %%
%%                         CANDIDATE SELECTION                           %%
%% ===================================================================== %%
function candidates = select_long_candidates_for_case(T, cfg)
baseMask = T.status == "ok" & isfinite(T.Pavail_mean_W);
feasMask = baseMask & T.feasible;

if any(feasMask)
    Tok = T(feasMask, :);
else
    % Fallback: if feasibility filters remove everything, preserve the best
    % diagnostic cases rather than returning nothing.
    Tok = T(baseMask, :);
end

if isempty(Tok)
    candidates = T(false, :);
    return;
end

cands = T(false, :);

% 1) High-power candidates.
cands = [cands; take_top_by(Tok, 'Pavail_mean_W', cfg.selection.nTopPower, ...
    "top_power")]; %#ok<AGROW>

% 2) Good rod margin among designs producing at least about 5 W.
marginPool = Tok(Tok.Pavail_mean_W >= cfg.selection.powerFloor_W & ...
                 isfinite(Tok.rod_margin_m), :);
cands = [cands; take_top_by(marginPool, 'rod_margin_m', ...
    cfg.selection.nBestMarginAboveFloor, "best_margin_above_5W")]; %#ok<AGROW>

% 3) Good rod margin among designs that are at least a meaningful fraction
%    of the case-best power. This avoids selecting a trivially compact but
%    irrelevant low-power design.
bestP = max(Tok.Pavail_mean_W, [], 'omitnan');
relativePool = Tok(Tok.Pavail_mean_W >= cfg.selection.relativePowerForMargin * bestP & ...
                   isfinite(Tok.rod_margin_m), :);
cands = [cands; take_top_by(relativePool, 'rod_margin_m', ...
    cfg.selection.nBestMarginRelative, "best_margin_relative")]; %#ok<AGROW>

% 4) Fill any remaining slots with next-best power candidates.
cands = dedupe_candidate_rows(cands);
if height(cands) < cfg.selection.maxCandidatesPerCase
    fillN = cfg.selection.maxCandidatesPerCase - height(cands);
    cands = [cands; take_top_by(Tok, 'Pavail_mean_W', fillN + height(cands), ...
        "fill_top_power")]; %#ok<AGROW>
    cands = dedupe_candidate_rows(cands);
end

if height(cands) > cfg.selection.maxCandidatesPerCase
    cands = sort_table_desc(cands, 'Pavail_mean_W');
    cands = cands(1:cfg.selection.maxCandidatesPerCase, :);
end

candidates = cands;
end


function S = take_top_by(T, variableName, n, label)
if isempty(T) || n <= 0
    S = T(false, :);
    return;
end
T = T(isfinite(T.(variableName)), :);
if isempty(T)
    S = T(false, :);
    return;
end
T = sort_table_desc(T, variableName);
nTake = min(n, height(T));
S = T(1:nTake, :);
S.candidateSource = repmat(string(label), nTake, 1);
end


function T = dedupe_candidate_rows(T)
if isempty(T); return; end
key = strcat( ...
    T.excitation_label, "_", ...
    T.scenario, "_", ...
    string(T.nCoils), "_", ...
    string(T.mass_kg), "_", ...
    string(round(T.fn_ratio, 8)), "_", ...
    string(round(T.FcMul, 8)), "_", ...
    string(round(T.emMul, 8)));
[~, ia] = unique(key, 'stable');
T = T(ia, :);
end


%% ===================================================================== %%
%%                              LONG RUNS                                %%
%% ===================================================================== %%
function T = run_long_candidates(cfg, excCase, scenario, candidates)
nTot = height(candidates);
rows = cell(nTot, 1);

if cfg.execution.useParallel && parallel_available() && nTot > 1
    pool = ensure_parallel_pool(cfg);
    fprintf('  Long parfor over %d candidates with %d workers. Load points per candidate: %d\n', ...
        nTot, pool.NumWorkers, numel(cfg.sweep.R_load_range_long));
    dq = parallel.pool.DataQueue;
    counter = struct('tot', nTot, 't0', tic, 'label', sprintf('%s | %s long', excCase.label, scenario.name));
    afterEach(dq, @(~) progress_print(counter));
    parfor ii = 1:nTot
        c = candidates(ii, :);
        rows{ii} = run_one_design_point(cfg, excCase, scenario, c.nCoils, ...
            c.fn_target_Hz, c.fn_ratio, c.mass_kg, c.FcMul, c.emMul, ...
            "long", ii, nTot, "long");
        rows{ii}.candidateSource = c.candidateSource;
        send(dq, ii);
    end
else
    fprintf('  Long serial over %d candidates. Load points per candidate: %d\n', ...
        nTot, numel(cfg.sweep.R_load_range_long));
    t0 = tic;
    for ii = 1:nTot
        c = candidates(ii, :);
        rows{ii} = run_one_design_point(cfg, excCase, scenario, c.nCoils, ...
            c.fn_target_Hz, c.fn_ratio, c.mass_kg, c.FcMul, c.emMul, ...
            "long", ii, nTot, "long");
        rows{ii}.candidateSource = c.candidateSource;
        fprintf('    %4d / %4d after %.1f min\n', ii, nTot, toc(t0)/60);
    end
end

T = struct2table([rows{:}].');
T = movevars(T, {'excitation_label','scenario','A_base_m','T_base_s','f_force_Hz'}, 'Before', 1);
end


%% ===================================================================== %%
%%                          SHARED RUNNER                                %%
%% ===================================================================== %%
function row = run_one_design_point(cfg, excCase, scenario, nCoils, fn_Hz, fnRatio, ...
    mass_kg, FcMul, emMul, integrationMode, idx, nTot, stageTag)

design     = make_design(cfg, nCoils, fn_Hz, mass_kg, FcMul);
excitation = make_excitation(cfg, excCase, integrationMode);
opt        = make_opt(cfg, excCase, design, emMul, integrationMode);

runTic = tic;
try
    r = simulate_scaled_harvester(design, excitation, opt);
    runElapsed = toc(runTic);
    row = pack_result_row(r, design, excCase, scenario, fnRatio, FcMul, emMul, ...
        integrationMode, opt, idx, nTot, stageTag, runElapsed, "ok", "");
catch ME
    runElapsed = toc(runTic);
    row = pack_failed_row(design, excCase, scenario, fnRatio, FcMul, emMul, ...
        integrationMode, opt, idx, nTot, stageTag, runElapsed, ME.message);
end
end


function row = pack_result_row(r, design, excCase, scenario, fnRatio, FcMul, emMul, ...
    integrationMode, opt, idx, nTot, stageTag, runElapsed_s, status, msg)
row = base_result_row(design, excCase, scenario, fnRatio, FcMul, emMul, ...
    integrationMode, opt, idx, nTot, stageTag, runElapsed_s, status, msg);

row.Pavail_mean_W   = r.Pavail_mean_W;
row.Pbypass_mean_W  = r.Pbypass_mean_W;
row.Vload_rms_V     = r.Vload_rms_V;
row.Iload_rms_A     = r.Iload_rms_A;
row.Icoil_rms_A_max = r.Icoil_rms_A_max;
row.q_pp_m          = r.qPeakToPeak_m;
row.Lrod_required_m = r.Lrod_required_m;
row.rod_margin_m    = opt.packagingLimit_m - r.Lrod_required_m;
row.c_em_eff_Ns_per_m = r.c_em_eff_Ns_per_m;
row.zeta_eff = r.zeta_eff;

row.rodLengthFeasible = logical(r.rodLengthFeasible);
row.currentFeasible   = logical(r.currentFeasible);
row.qStopViolation    = logical(r.qStopViolation);
row.meetsTargetPower  = logical(r.meetsTargetPower);
row.feasible          = logical(r.feasible);
row.R_load_opt_Ohm    = r.R_load_opt_Ohm;
row.R_load_Ohm        = r.R_load_Ohm;
end


function row = pack_failed_row(design, excCase, scenario, fnRatio, FcMul, emMul, ...
    integrationMode, opt, idx, nTot, stageTag, runElapsed_s, msg)
row = base_result_row(design, excCase, scenario, fnRatio, FcMul, emMul, ...
    integrationMode, opt, idx, nTot, stageTag, runElapsed_s, "failed", msg);

row.Pavail_mean_W   = NaN;
row.Pbypass_mean_W  = NaN;
row.Vload_rms_V     = NaN;
row.Iload_rms_A     = NaN;
row.Icoil_rms_A_max = NaN;
row.q_pp_m          = NaN;
row.Lrod_required_m = NaN;
row.rod_margin_m    = NaN;
row.c_em_eff_Ns_per_m = NaN;
row.zeta_eff = NaN;

row.rodLengthFeasible = false;
row.currentFeasible   = false;
row.qStopViolation    = false;
row.meetsTargetPower  = false;
row.feasible          = false;
row.R_load_opt_Ohm    = NaN;
row.R_load_Ohm        = NaN;
end


function row = base_result_row(design, excCase, scenario, fnRatio, FcMul, emMul, ...
    integrationMode, opt, idx, nTot, stageTag, runElapsed_s, status, msg)
row = struct();
row.excitation_label = string(excCase.label);
row.scenario = string(scenario.name);
row.A_base_m = excCase.A_base_m;
row.T_base_s = excCase.T_base_s;
row.f_force_Hz = excCase.f_force_Hz;

row.index = idx;
row.nTotal = nTot;
row.stage = string(stageTag);
row.integrationMode = string(integrationMode);
row.status = string(status);
row.message = string(msg);
row.run_time_s = runElapsed_s;

row.nCoils = design.nCoils;
row.mass_kg = design.m_kg;
row.fn_target_Hz = design.fn_target_Hz;
row.fn_ratio = fnRatio;
row.k_eff_N_per_m = design.m_kg * (2*pi*design.fn_target_Hz)^2;
row.carriageLength_m = design.carriageLength_m;

row.FcMul = FcMul;
row.emMul = emMul;
row.c_visc_Ns_per_m = design.c_visc_Ns_per_m;
row.Fc_N = design.Fc_N;
row.nWarmupPeriods_used = opt.nWarmupPeriods;
row.nSimPeriods_used    = opt.nSimPeriods;
row.dt_s = opt.dt_s;
row.nLoadPoints = opt.nLoadPoints;

row.candidateSource = "";
end




%% ===================================================================== %%
%%                       PDE CACHE PREBUILD                              %%
%% ===================================================================== %%
function warm_up_and_prebuild(cfg)
log_msg(cfg, 'Warm-up call to simulate_scaled_harvester...', true);
warmDesign = make_design(cfg, cfg.sweep.nCoilsGrid(2), ...
    cfg.sweep.fnRatioGrid(2) * cfg.excitationCases(1).f_force_Hz, ...
    cfg.sweep.massGrid_kg(1), 1.0);
warmExcCase = cfg.excitationCases(1);
warmExc    = make_excitation(cfg, warmExcCase, "screen");
warmOpt    = make_opt(cfg, warmExcCase, warmDesign, 1.0, "screen");
warmExc.R_load_search = false;
warmExc.R_load_Ohm = 9.8;
warmExc.R_load_range_Ohm = 9.8;
warmOpt.nWarmupPeriods = 1;
warmOpt.nSimPeriods = 1;
tWarm = tic;
try
    simulate_scaled_harvester(warmDesign, warmExc, warmOpt);
catch ME
    error(['Warm-up failed. Check matlab/simulator/helpers/, data/pde_fields/, and the ' ...
           'two validation JSON files.\n\n%s'], ...
           getReport(ME, 'extended', 'hyperlinks', 'off'));
end
log_msg(cfg, sprintf('Warm-up OK in %.1f s.', toc(tWarm)), true);

if ~cfg.execution.prebuildPdeCaches; return; end

nList = unique(cfg.sweep.nCoilsGrid(:).');
log_msg(cfg, sprintf('Prebuilding PDE caches for %d coil-count layouts...', numel(nList)), true);
tPre = tic;
for kk = 1:numel(nList)
    nCoils = nList(kk);
    design = make_design(cfg, nCoils, ...
        cfg.sweep.fnRatioGrid(2) * cfg.excitationCases(1).f_force_Hz, ...
        cfg.sweep.massGrid_kg(1), 1.0);
    excCase = cfg.excitationCases(1);
    excitation = make_excitation(cfg, excCase, "screen");
    opt = make_opt(cfg, excCase, design, 1.0, "screen");
    excitation.R_load_search = false;
    excitation.R_load_Ohm = 9.8;
    excitation.R_load_range_Ohm = 9.8;
    opt.nWarmupPeriods = 1;
    opt.nSimPeriods = 1;
    log_msg(cfg, sprintf('  cache N=%d (%d/%d)', nCoils, kk, numel(nList)), true);
    simulate_scaled_harvester(design, excitation, opt);
end
log_msg(cfg, sprintf('PDE cache prebuild done in %.1f s.', toc(tPre)), true);
end


%% ===================================================================== %%
%%                              SUMMARY                                  %%
%% ===================================================================== %%
function row = build_case_summary_row(T, candidatesOrCands, exc, sc, stageName, elapsed_s, status)
row = struct();
row.stage = string(stageName);
row.status = string(status);
row.excitation_label = string(exc.label);
row.scenario = string(sc.name);
row.A_base_m = exc.A_base_m;
row.T_base_s = exc.T_base_s;
row.f_force_Hz = exc.f_force_Hz;
row.FcMul = sc.FcMul;
row.emMul = sc.emMul;
row.elapsed_s = elapsed_s;
row.elapsed_min = elapsed_s/60;
row.nRows = height(T);
row.nCandidates = height(candidatesOrCands);
row.nOk = sum(T.status == "ok");
row.nFeasible = sum(T.status == "ok" & T.feasible);
row.nAbove5W = sum(T.status == "ok" & T.Pavail_mean_W >= 5.0);
row.nAbove10W = sum(T.status == "ok" & T.Pavail_mean_W >= 10.0);
if any(T.status == "ok" & isfinite(T.Pavail_mean_W))
    row.bestPavail_W = max(T.Pavail_mean_W(T.status == "ok"), [], 'omitnan');
else
    row.bestPavail_W = NaN;
end
end


function s = build_summary_v3(Tscreen, Tcand, Tlong, Tfinal, cfg, totalElapsed_s, warmElapsed_s)
s = struct();
s.created = datestr(now);
s.outputDir = cfg.paths.outputDir;
s.totalRuntime_s = totalElapsed_s;
s.totalRuntime_min = totalElapsed_s/60;
s.totalRuntime_h = totalElapsed_s/3600;
s.warmupAndCacheRuntime_s = warmElapsed_s;
s.targetPower_W = cfg.limits.targetPower_W;
s.packagingLimit_m = cfg.limits.packagingLimit_m;
s.maxCoilCurrent_A = cfg.limits.maxCoilCurrent_A;
s.excitationCases = cfg.excitationCases;
s.scenarios = cfg.scenarios;
s.sweep = cfg.sweep;
s.selection = cfg.selection;
s.validated = cfg.validated;

s.nScreenRows = height(Tscreen);
s.nLongCandidates = height(Tcand);
s.nLongRows = height(Tlong);
s.nFinalFeasibleLongRows = height(Tfinal);

s.bestScreenPower_W = NaN;
if ~isempty(Tscreen) && any(Tscreen.status == "ok" & isfinite(Tscreen.Pavail_mean_W))
    s.bestScreenPower_W = max(Tscreen.Pavail_mean_W(Tscreen.status == "ok"), [], 'omitnan');
end

s.bestLongPower_W = NaN;
if ~isempty(Tlong) && any(Tlong.status == "ok" & isfinite(Tlong.Pavail_mean_W))
    s.bestLongPower_W = max(Tlong.Pavail_mean_W(Tlong.status == "ok"), [], 'omitnan');
end

if ~isempty(Tfinal)
    s.bestFeasibleLong = table_row_to_struct(Tfinal(1, :));
    s.bestFeasibleLongPower_W = Tfinal.Pavail_mean_W(1);
else
    s.bestFeasibleLong = struct();
    s.bestFeasibleLongPower_W = NaN;
end
end


function S = table_row_to_struct(Trow)
S = struct();
vars = Trow.Properties.VariableNames;
for k = 1:numel(vars)
    v = Trow.(vars{k});
    if iscell(v); v = v{1}; else; v = v(1); end
    S.(vars{k}) = v;
end
end


function write_runtime_summary_text(cfg, summary)
lines = {};
lines{end+1} = 'SCALED DESIGN SWEEP v3 RUNTIME SUMMARY';
lines{end+1} = '=======================================';
lines{end+1} = sprintf('Created              : %s', summary.created);
lines{end+1} = sprintf('Output folder        : %s', summary.outputDir);
lines{end+1} = sprintf('Total runtime        : %s', format_duration(summary.totalRuntime_s));
lines{end+1} = sprintf('Total runtime [h]    : %.3f', summary.totalRuntime_h);
lines{end+1} = sprintf('Warm/cache runtime   : %s', format_duration(summary.warmupAndCacheRuntime_s));
lines{end+1} = sprintf('Screen rows          : %d', summary.nScreenRows);
lines{end+1} = sprintf('Long candidates      : %d', summary.nLongCandidates);
lines{end+1} = sprintf('Long result rows     : %d', summary.nLongRows);
lines{end+1} = sprintf('Feasible long rows   : %d', summary.nFinalFeasibleLongRows);
lines{end+1} = sprintf('Best screen power    : %.4f W', summary.bestScreenPower_W);
lines{end+1} = sprintf('Best long power      : %.4f W', summary.bestLongPower_W);
lines{end+1} = sprintf('Best feasible long   : %.4f W', summary.bestFeasibleLongPower_W);
write_text_file(fullfile(cfg.paths.outputDir, 'runtime_summary.txt'), strjoin(lines, newline));
end


%% ===================================================================== %%
%%                              UTILITIES                                %%
%% ===================================================================== %%
function S = read_json_file(path)
txt = fileread(path);
S = jsondecode(txt);
end


function write_text_file(path, txt)
fid = fopen(path, 'w');
if fid < 0; error('Could not open file for writing: %s', path); end
cleaner = onCleanup(@() fclose(fid)); %#ok<NASGU>
fprintf(fid, '%s', txt);
end


function append_table(path, T)
if isempty(T); return; end
if isfile(path)
    try
        writetable(T, path, 'WriteMode', 'append', 'WriteVariableNames', false);
    catch
        % Compatibility fallback for older MATLAB releases without WriteMode.
        Told = readtable(path);
        Tout = [Told; T]; %#ok<AGROW>
        writetable(Tout, path);
    end
else
    writetable(T, path);
end
end


function assert_file_exists(path, hint)
if ~isfile(path)
    error('Missing required file:\n  %s\n%s', path, hint);
end
end


function val = getfield_default(S, fieldName, defaultVal)
if isstruct(S) && isfield(S, fieldName) && ~isempty(S.(fieldName))
    val = S.(fieldName);
else
    val = defaultVal;
end
end


function ok = parallel_available()
ok = false;
try
    ok = logical(license('test', 'Distrib_Computing_Toolbox')) && ~isempty(ver('parallel'));
catch
    ok = false;
end
end


function pool = ensure_parallel_pool(cfg)
nW = cfg.execution.numWorkers;
if isempty(nW) || ~isfinite(nW) || nW < 1; nW = feature('numcores'); end
nW = max(1, floor(double(nW)));
cluster = parcluster('local');
nW = min(nW, cluster.NumWorkers);
pool = gcp('nocreate');
if isempty(pool)
    fprintf('Starting local parallel pool with %d workers...\n', nW);
    pool = parpool(cluster, nW);
elseif pool.NumWorkers ~= nW
    fprintf('Restarting parallel pool: %d -> %d workers.\n', pool.NumWorkers, nW);
    delete(pool);
    pool = parpool(cluster, nW);
end
end


function progress_print(c)
persistent n lastLabel
if isempty(n) || isempty(lastLabel) || ~strcmp(lastLabel, c.label)
    n = 0;
    lastLabel = c.label;
end
n = n + 1;
if mod(n, max(1, round(c.tot/10))) == 0 || n == c.tot
    fprintf('    %s: %4d / %4d after %.1f min\n', c.label, n, c.tot, toc(c.t0)/60);
end
if n == c.tot; n = 0; end
end


function log_msg(cfg, msg, alsoPrint)
if nargin < 3; alsoPrint = true; end
line = sprintf('[%s] %s', datestr(now, 'yyyy-mm-dd HH:MM:SS'), msg);
if alsoPrint
    fprintf('%s\n', line);
end
fid = fopen(cfg.paths.runtimeLogPath, 'a');
if fid >= 0
    fprintf(fid, '%s\n', line);
    fclose(fid);
end
end


function print_header_v3(cfg)
fprintf('\n========== SCALED DESIGN SWEEP v3 ==========%s', newline);
fprintf('Script folder       : %s\n', cfg.paths.scriptDir);
fprintf('Output folder       : %s\n', cfg.paths.outputDir);
fprintf('PDE field folder    : %s\n', cfg.paths.pdeFieldDir);
fprintf('Validated emScale   : %.5f\n', cfg.validated.emScaleFactor);
fprintf('Validated Rcoil     : %.3f Ohm\n', cfg.validated.Rcoil_per_branch_Ohm);
fprintf('Validated Fc        : %.3f N\n', cfg.validated.Fc_N);
fprintf('Validated c_visc    : %.3f N s/m\n', cfg.validated.c_visc_Ns_per_m);
fprintf('Excitation cases    : %d paired cases\n', numel(cfg.excitationCases));
for k = 1:numel(cfg.excitationCases)
    e = cfg.excitationCases(k);
    fprintf('  %s: A=%.3f m, T=%.3f s, f=%.4f Hz\n', ...
        e.label, e.A_base_m, e.T_base_s, e.f_force_Hz);
end
fprintf('Scenarios           : %d\n', numel(cfg.scenarios));
for k = 1:numel(cfg.scenarios)
    s = cfg.scenarios(k);
    fprintf('  %s: FcMul=%.3f, emMul=%.3f\n', s.name, s.FcMul, s.emMul);
end
fprintf('Design grid          : %d nCoils x %d masses x %d fn ratios = %d points per case\n', ...
    numel(cfg.sweep.nCoilsGrid), numel(cfg.sweep.massGrid_kg), ...
    numel(cfg.sweep.fnRatioGrid), ...
    numel(cfg.sweep.nCoilsGrid)*numel(cfg.sweep.massGrid_kg)*numel(cfg.sweep.fnRatioGrid));
fprintf('Screen load points   : %d\n', numel(cfg.sweep.R_load_range_screen));
fprintf('Long load points     : %d\n', numel(cfg.sweep.R_load_range_long));
fprintf('Max long candidates  : %d per excitation/scenario case\n', cfg.selection.maxCandidatesPerCase);
fprintf('============================================\n\n');
end


function name = sanitize_filename(name)
name = char(string(name));
name = regexprep(name, '[^a-zA-Z0-9_\-]+', '_');
end


function s = format_duration(secondsVal)
if ~isfinite(secondsVal)
    s = 'NaN';
    return;
end
h = floor(secondsVal/3600);
m = floor((secondsVal - 3600*h)/60);
sec = secondsVal - 3600*h - 60*m;
if h > 0
    s = sprintf('%dh %02dm %04.1fs', h, m, sec);
elseif m > 0
    s = sprintf('%dm %04.1fs', m, sec);
else
    s = sprintf('%.1fs', sec);
end
end


function bestP = safe_max_power(T)
mask = T.status == "ok" & isfinite(T.Pavail_mean_W);
if any(mask)
    bestP = max(T.Pavail_mean_W(mask), [], 'omitnan');
else
    bestP = NaN;
end
end


function T = sort_table_desc(T, variableName)
if isempty(T); return; end
[~, ord] = sort(T.(variableName), 'descend');
T = T(ord, :);
end


function T = vertcat_tables(C)
if isempty(C)
    T = table();
    return;
end
nonEmpty = false(size(C));
for k = 1:numel(C)
    nonEmpty(k) = ~isempty(C{k});
end
C = C(nonEmpty);
if isempty(C)
    T = table();
else
    T = C{1};
    for k = 2:numel(C)
        T = [T; C{k}]; %#ok<AGROW>
    end
end
end


function T = make_empty_result_table()
T = table();
end
