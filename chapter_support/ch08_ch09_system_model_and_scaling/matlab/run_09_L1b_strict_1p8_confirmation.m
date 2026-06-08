function run_09_L1b_strict_1p8_confirmation()
%% run_09_L1b_strict_1p8_confirmation.m
% =====================================================================
% Strict 1.8 m confirmation run for the dynamic-load study.
%
% Purpose:
%   Re-evaluates the selected 1.8 m candidate families from the B2/L1 study
%   using the same dynamic-load framework as run_08, focused on the strict
%   package-length case.
%
% Inputs:
%   - The latest complete B2 output folder is auto-detected by default from
%     ../results/07_B2_integrated_bumper_ocean/run_*/.
%   - Candidate IDs are selected in the configuration section below.
%   - PDE fields and representative sea states are read from the B2 output
%     and shared data folders.
%
% Main workflow:
%   1) Load the selected strict-package candidate cases.
%   2) Tune global and sea-state-scheduled fixed loads for each EM multiplier.
%   3) Screen dynamic load policies on operational sea states.
%   4) Final-evaluate the selected fixed and dynamic cases using matched
%      wave seeds.
%   5) Save summary tables, status audit, and figures.
%
% Required repository-relative files:
%   simulator/simulate_scaled_harvester_v8.m
%   simulator/helpers/
%   ../data/pde_fields/field_PDE_case_A_coil_window.csv/json
%   ../results/07_B2_integrated_bumper_ocean/run_*/final_candidates.csv
%   ../results/07_B2_integrated_bumper_ocean/run_*/sea_state_representatives.csv
%
% Output folder:
%   ../results/09_L1b_strict_1p8_confirmation/run_YYYYMMDD_HHMMSS/
% =====================================================================

close all; clc;
tRun = tic;

%% ---------------- CONFIGURATION ----------------
cfg = struct();

% Leave empty to auto-detect latest complete v7 run.
cfg.inputRunDir = "";

% Strict-package confirmation only: rerun the two 1.8 m strict families
% that appeared controlled in the one-seed all-state load-tuning map.
cfg.baseCandidateIDs = ["LR00008", "LR00001"];

% Do not create extra 1.5/1.6/1.7 m package overrides here.
% The original LR00008 and LR00001 rows are already the 1.8 m cases.
cfg.strictPackageCandidateIDs = ["LR00008", "LR00001"];
cfg.strictPackageGrid_m = [];

% Runtime/accuracy balance. These match the v1 exploratory run scale.
cfg.dt_s = 0.006;
cfg.tuneSeeds = 1;        % load tuning seed count; final evaluation uses cfg.finalSeeds
cfg.screenSeeds = 2;      % dynamic-policy screening seeds
cfg.finalSeeds = 5;       % final thesis comparison seeds
cfg.warmupTime_s = 96;
cfg.evalTime_s = 192;

% Load grids. Keep finalTuneLoadGrid compact enough for overnight runs.
cfg.finalTuneLoadGrid_Ohm = [1.5 2.2 3.3 4.7 6.8 10 15 22 33 47 68 100 150];
cfg.dynamicScreenLoadFallback_Ohm = 50;

% EM sensitivity. The final load-tuning map is run separately at each value.
cfg.emMultiplierGrid = [1.00 1.20 1.40];

% Dynamic laws screened over operational sea states, then final-evaluated
% only for the best few policy/candidate combinations.
cfg.dynamicPolicyNames = [ ...
    "velocity_smooth_hint", ...
    "stroke_brake_hint", ...
    "combined_hint", ...
    "soft_bangbang_hint", ...
    "velocity_smooth_scheduled", ...
    "combined_scheduled" ];

% Keep only the fixed-load/scheduled-load confirmation rows.
% This confirms the one-seed strict-package tuning result with five seeds.
cfg.maxFinalFixedCases = 2;       % LR00008_original and LR00001_original
cfg.maxFinalDynamicCombos = 0;    % set >0 only if you also want dynamic-policy diagnostics

% Parallel/checkpointing.
cfg.useParallel = true;
cfg.numWorkers = 8;
cfg.chunkSize = 96;
cfg.runSmokeTest = true;
cfg.prebuildPdeCaches = true;

% Feasibility thresholds, same intent as v7.
cfg.maxCoilCurrent_A = 5.0;
cfg.maxStopForce_N = 4000;
cfg.maxAccel_mps2 = 6*9.81;
cfg.maxContactFraction = 0.25;
cfg.targetPower_W = 10;

% Wave synthesis. This intentionally mirrors the earlier dynamic-load study
% style, not a measured buoy heave replay.
cfg.randomBaseSeed = 47281;
cfg.wave.spectrumType = "bretschneider";
cfg.wave.fMin_Hz = 0.025;
cfg.wave.fMax_Hz = 1.20;
cfg.wave.nFreq = 420;
cfg.wave.Tp_over_Tz = 1.2859;
cfg.wave.gammaJonswap = 3.3;
cfg.wave.baseMotionScale = 1.0;
cfg.wave.removeMean = true;
cfg.wave.rescaleToHs = true;

% Dynamic-control law parameters. These are idealised controller laws and
% should be described as such in the thesis unless hardware switching losses
% and dwell times are later added.
cfg.policy.alpha = 2.5;
cfg.policy.vRefMode = "design";      % "design" or "constant"
cfg.policy.vRefConstant_mps = 0.30;
cfg.policy.vRefStrokeFraction = 0.25;
cfg.policy.qBrakeFrac = 0.85;
cfg.policy.gammaBrake = 0.85;
cfg.policy.pBrake = 4;
cfg.policy.RminAbs_Ohm = 0.8;
cfg.policy.RmaxAbs_Ohm = 300;
cfg.policy.RminFracOfBase = 0.08;
cfg.policy.RmaxFracOfBase = 8.0;
cfg.policy.softBangbang_RlowFrac = 0.25;
cfg.policy.softBangbang_RhighFrac = 4.0;
cfg.policy.softBangbang_vThresh_mps = 0.15;
cfg.policy.softBangbang_vWidth_mps  = 0.035;

% Validated simulator defaults.
cfg.validated.coilConnection_default = "parallel_exact";
cfg.validated.pdeModelMode = "periodic_window";
cfg.validated.Rcoil_per_branch_Ohm = 10.2;
cfg.validated.Rshunt_Ohm = 0.2;
cfg.validated.RleadContact_Ohm = 0.0;
cfg.validated.emScaleFactor = 0.952;
cfg.validated.m_ref_kg = 6.5;
cfg.validated.carriageLength_ref_m = 0.14;

% Geometry constants not explicitly stored in final_candidates.csv.
cfg.design.endMargin_m = 0.05;
cfg.design.k3_N_per_m3 = 0.0;

% Outputs.
cfg.saveFigures = true;
cfg.figureDPI = 180;
cfg.saveSelectedTimeTraces = false;
cfg.nTraceCasesToSave = 8;
cfg.traceDecimation = 5;

%% ---------------- PATHS AND OUTPUT FOLDER ----------------
cfg.scriptDir = fileparts(mfilename('fullpath'));
if isempty(cfg.scriptDir); cfg.scriptDir = pwd; end
addpath(cfg.scriptDir, '-begin');
add_candidate_paths(cfg.scriptDir);

assert_file_exists(fullfile(cfg.scriptDir, 'simulator', 'simulate_scaled_harvester_v8.m'), ...
    'simulate_scaled_harvester_v8.m not found beside this script.');

cfg.pdeFieldDir = resolve_pde_field_dir(cfg.scriptDir);
assert_file_exists(fullfile(cfg.pdeFieldDir, 'field_PDE_case_A_coil_window.csv'), 'Missing PDE CSV.');
assert_file_exists(fullfile(cfg.pdeFieldDir, 'field_PDE_case_A_coil_window.json'), 'Missing PDE JSON.');

cfg.outputRoot = fullfile(cfg.scriptDir, '..', 'results', '09_L1b_strict_1p8_confirmation');
cfg.outputDir = fullfile(cfg.outputRoot, ['run_' datestr(now, 'yyyymmdd_HHMMSS')]);
ensure_folder(cfg.outputDir);
cfg.pdeCacheFolder = fullfile(cfg.outputDir, 'pde_cache');
ensure_folder(cfg.pdeCacheFolder);

logPath = fullfile(cfg.outputDir, 'runtime_log.txt');
diary(logPath);
cleanupDiary = onCleanup(@() diary('off')); %#ok<NASGU>

fprintf('\n========== STRICT 1.8 m FIVE-SEED CONFIRMATION ==========%s', newline);
fprintf('Script folder : %s\n', cfg.scriptDir);
fprintf('Output folder : %s\n', cfg.outputDir);
fprintf('PDE field dir : %s\n', cfg.pdeFieldDir);
fprintf('dt            : %.4f s\n', cfg.dt_s);
fprintf('Parallel      : %d workers requested\n', cfg.numWorkers);
fprintf('Started       : %s\n\n', datestr(now, 'yyyy-mm-dd HH:MM:SS'));

%% ---------------- LOAD INPUT TABLES ----------------
if strlength(string(cfg.inputRunDir)) == 0
    cfg.inputRunDir = find_latest_v7_run_folder(cfg.scriptDir);
end
fprintf('Using v7 run folder:\n  %s\n', cfg.inputRunDir);

candPath = fullfile(cfg.inputRunDir, 'final_candidates.csv');
seaPath  = fullfile(cfg.inputRunDir, 'sea_state_representatives.csv');
assert_file_exists(candPath, 'final_candidates.csv not found.');
assert_file_exists(seaPath,  'sea_state_representatives.csv not found.');

Tcand = normalize_candidate_table(readtable(candPath, 'TextType', 'string'));
TseaAll = normalize_sea_table(readtable(seaPath, 'TextType', 'string'));
TseaOperational = TseaAll(logical(TseaAll.is_operational), :);
TseaOperational.stage_weight = normalize_weights(TseaOperational.rep_weight);
TseaAll.stage_weight = normalize_weights(TseaAll.rep_weight);

Tcases = build_candidate_cases(cfg, Tcand);
Tcases.case_index = (1:height(Tcases)).';

fprintf('\nCandidate/package cases: %d\n', height(Tcases));
disp(Tcases(:, {'case_index','caseID','candidateID','scenario','nCoils','movingMass_kg','fn_target_Hz','package_limit_m','R_load_hint_Ohm'}));
fprintf('Operational states: %d | all representative states: %d\n', height(TseaOperational), height(TseaAll));

writetable(Tcases, fullfile(cfg.outputDir, 'candidate_cases.csv'));
writetable(TseaOperational, fullfile(cfg.outputDir, 'operational_sea_states.csv'));
writetable(TseaAll, fullfile(cfg.outputDir, 'all_representative_sea_states.csv'));
write_json(fullfile(cfg.outputDir, 'run_config.json'), make_jsonable_config(cfg));

%% ---------------- PREFLIGHT ----------------
if cfg.runSmokeTest
    run_smoke_test(cfg, Tcases, TseaOperational);
end
if cfg.prebuildPdeCaches
    prebuild_pde_caches(cfg, Tcases, TseaOperational);
end
usePool = start_parallel_pool(cfg);

%% ---------------- STAGE 1: ALL-STATE LOAD TUNING ----------------
fprintf('\n========== STAGE 1: all-state fixed-load tuning ==========%s', newline);
tuneJobs = build_fixed_tune_jobs(cfg, Tcases, TseaAll, cfg.tuneSeeds, cfg.finalTuneLoadGrid_Ohm, cfg.emMultiplierGrid, 'load_tune_allstate');
fprintf('Load-tuning jobs: %d\n', numel(tuneJobs));
Ttune = run_jobs_chunked(cfg, tuneJobs, fullfile(cfg.outputDir, 'load_tune_all_runs.csv'), usePool);
TtuneAgg = aggregate_by_seastate(Ttune, TseaAll, {'caseID','candidateID','package_limit_m','emSensitivityMul','policyName','baseMode','R_load_Ohm','sea_state_id'});
writetable(TtuneAgg, fullfile(cfg.outputDir, 'load_tune_by_seastate.csv'));

Tglobal = build_global_load_table(cfg, TtuneAgg, TseaAll);
Tscheduled = build_scheduled_load_table(cfg, TtuneAgg);
writetable(Tglobal, fullfile(cfg.outputDir, 'selected_global_loads_by_case_em.csv'));
writetable(Tscheduled, fullfile(cfg.outputDir, 'selected_scheduled_loads_by_case_em_seastate.csv'));
fprintf('Load tuning complete. Raw rows=%d, seastate rows=%d, global choices=%d, scheduled choices=%d\n', ...
    height(Ttune), height(TtuneAgg), height(Tglobal), height(Tscheduled));

%% ---------------- STAGE 2: DYNAMIC POLICY SCREEN ----------------
fprintf('\n========== STAGE 2: dynamic policy screen ==========%s', newline);
dynJobs = build_dynamic_screen_jobs(cfg, Tcases, TseaOperational, cfg.screenSeeds, cfg.dynamicPolicyNames, Tscheduled, 'dynamic_screen');
fprintf('Dynamic screen jobs: %d\n', numel(dynJobs));
Tdyn = run_jobs_chunked(cfg, dynJobs, fullfile(cfg.outputDir, 'dynamic_screen_all_runs.csv'), usePool);
TdynAgg = aggregate_by_seastate(Tdyn, TseaOperational, {'caseID','candidateID','package_limit_m','emSensitivityMul','policyName','baseMode','R_base_Ohm','sea_state_id'});
writetable(TdynAgg, fullfile(cfg.outputDir, 'dynamic_screen_by_seastate.csv'));
TdynSummary = summarize_policy_table(TdynAgg, TseaOperational, 'dynamic_screen');
writetable(TdynSummary, fullfile(cfg.outputDir, 'dynamic_screen_summary.csv'));
fprintf('Dynamic screen complete. Raw rows=%d, seastate rows=%d, summary rows=%d\n', height(Tdyn), height(TdynAgg), height(TdynSummary));

%% ---------------- STAGE 3: FINAL COMBO SELECTION ----------------
fprintf('\n========== STAGE 3: final combination selection ==========%s', newline);
TfinalCombos = select_final_combos_v2(cfg, Tcases, Tglobal, Tscheduled, TdynSummary);
writetable(TfinalCombos, fullfile(cfg.outputDir, 'final_combos.csv'));
fprintf('Selected %d final combinations.\n', height(TfinalCombos));
disp(TfinalCombos(:, {'final_combo_index','caseID','candidateID','policyName','baseMode','R_base_Ohm','selection_source','screen_weighted_power_W','screen_controlled_weighted_power_W'}));

%% ---------------- STAGE 4: FINAL ALL-STATE EVALUATION ----------------
fprintf('\n========== STAGE 4: final all-state evaluation ==========%s', newline);
finalJobs = build_final_jobs(cfg, TfinalCombos, Tcases, TseaAll, cfg.finalSeeds, cfg.emMultiplierGrid, Tscheduled, Tglobal);
fprintf('Final jobs: %d\n', numel(finalJobs));
Tfinal = run_jobs_chunked(cfg, finalJobs, fullfile(cfg.outputDir, 'final_all_runs.csv'), usePool);
TfinalAgg = aggregate_by_seastate(Tfinal, TseaAll, {'final_combo_index','caseID','candidateID','package_limit_m','emSensitivityMul','policyName','baseMode','R_base_Ohm','sea_state_id'});
writetable(TfinalAgg, fullfile(cfg.outputDir, 'final_by_seastate.csv'));
TfinalSummary = summarize_policy_table(TfinalAgg, TseaAll, 'final');
writetable(TfinalSummary, fullfile(cfg.outputDir, 'final_summary.csv'));

write_status_audit(cfg, Ttune, Tdyn, Tfinal);

if cfg.saveSelectedTimeTraces
    save_selected_final_traces(cfg, TfinalSummary, TfinalAgg, TfinalCombos, Tcases, TseaAll, Tscheduled, Tglobal);
end

if cfg.saveFigures
    make_summary_figures(cfg, Tglobal, TdynSummary, TfinalSummary, TfinalAgg);
end

fprintf('\n========== DONE ==========%s', newline);
fprintf('Elapsed time: %.2f hours\n', toc(tRun)/3600);
fprintf('Output folder:\n  %s\n', cfg.outputDir);
fprintf('Final summary:\n  %s\n', fullfile(cfg.outputDir, 'final_summary.csv'));
end

%% =====================================================================
%% JOB EXECUTION
%% =====================================================================

function T = run_jobs_chunked(cfg, jobs, outCsv, usePool)
if isempty(jobs)
    T = table();
    return;
end

if exist(outCsv, 'file')
    delete(outCsv);
end

nJobs = numel(jobs);
nChunks = ceil(nJobs / cfg.chunkSize);
allParts = cell(nChunks,1);

stageName = "unknown";
try
    stageName = string(jobs(1).stageName);
catch
end
stageNamePretty = upper(char(stageName));

stageTic = tic;
completedTotal = 0;
failedTotal = 0;

fprintf('[%s] %s stage starts: %d jobs, chunkSize=%d, chunks=%d, parallel=%d\n', ...
    datestr(now, 'HH:MM:SS'), stageNamePretty, nJobs, cfg.chunkSize, nChunks, logical(usePool));

for c = 1:nChunks
    i0 = (c-1)*cfg.chunkSize + 1;
    i1 = min(c*cfg.chunkSize, nJobs);
    subJobs = jobs(i0:i1);
    nSub = numel(subJobs);

    fprintf('[%s] %s chunk %d/%d starts: jobs %d-%d of %d\n', ...
        datestr(now, 'HH:MM:SS'), stageNamePretty, c, nChunks, i0, i1, nJobs);

    chunkTic = tic;
    rows = cell(nSub,1);

    % Live progress feedback. This mirrors the useful v7/v1 jobs/min + ETA
    % style and also works during parfor through DataQueue.
    chunkDone = 0;
    lastPrintTic = tic;
    printEveryJobs = max(1, min(12, ceil(nSub/10)));  % roughly 10 updates/chunk
    printEverySeconds = 60;                           % always print at least once/min

    if usePool
        dq = parallel.pool.DataQueue;
        afterEach(dq, @progress_update);

        parfor j = 1:nSub
            rows{j} = run_one_job(cfg, subJobs(j)); %#ok<PFBNS>
            send(dq, 1);
        end
    else
        for j = 1:nSub
            rows{j} = run_one_job(cfg, subJobs(j));
            progress_update(1);
        end
    end

    Tpart = struct2table(vertcat(rows{:}));
    allParts{c} = Tpart;
    append_table_checkpoint(Tpart, outCsv);

    nFailed = sum(string(Tpart.status) ~= "ok");
    completedTotal = completedTotal + nSub;
    failedTotal = failedTotal + nFailed;

    elapsedStage_s = toc(stageTic);
    jobsPerMin = 60 * completedTotal / max(elapsedStage_s, eps);
    etaStage_min = (nJobs - completedTotal) / max(jobsPerMin, eps);
    pctStage = 100 * completedTotal / nJobs;

    fprintf('[%s] %s chunk %d/%d complete in %s. Stage %d/%d (%.1f%%), %.1f jobs/min, ETA %s, est finish %s. Failed: chunk=%d total=%d.\n', ...
        datestr(now, 'HH:MM:SS'), stageNamePretty, c, nChunks, format_duration_short(toc(chunkTic)), ...
        completedTotal, nJobs, pctStage, jobsPerMin, format_duration_short(60*etaStage_min), ...
        datestr(now + etaStage_min/1440, 'HH:MM'), nFailed, failedTotal);
    fprintf('    Checkpoint written: %s\n', outCsv);
end

T = vertcat(allParts{:});
fprintf('[%s] %s stage complete in %s. Jobs=%d, failed=%d.\n', ...
    datestr(now, 'HH:MM:SS'), stageNamePretty, format_duration_short(toc(stageTic)), nJobs, failedTotal);

    function progress_update(~)
        chunkDone = chunkDone + 1;
        stageDoneNow = completedTotal + chunkDone;

        shouldPrint = false;
        if chunkDone == 1 || chunkDone == nSub
            shouldPrint = true;
        elseif mod(chunkDone, printEveryJobs) == 0
            shouldPrint = true;
        elseif toc(lastPrintTic) >= printEverySeconds
            shouldPrint = true;
        end

        if shouldPrint
            elapsedChunk_s = toc(chunkTic);
            elapsedStage_s2 = toc(stageTic);
            chunkRate = 60 * chunkDone / max(elapsedChunk_s, eps);
            stageRate = 60 * stageDoneNow / max(elapsedStage_s2, eps);
            etaChunk_min = (nSub - chunkDone) / max(chunkRate, eps);
            etaStage_min2 = (nJobs - stageDoneNow) / max(stageRate, eps);

            fprintf('[%s]   %s progress: chunk %d/%d %d/%d (%.0f%%), stage %d/%d (%.1f%%), %.1f jobs/min, chunk ETA %s, stage ETA %s, est finish %s\n', ...
                datestr(now, 'HH:MM:SS'), stageNamePretty, c, nChunks, chunkDone, nSub, ...
                100*chunkDone/nSub, stageDoneNow, nJobs, 100*stageDoneNow/nJobs, ...
                stageRate, format_duration_short(60*etaChunk_min), format_duration_short(60*etaStage_min2), ...
                datestr(now + etaStage_min2/1440, 'HH:MM'));
            lastPrintTic = tic;
        end
    end
end

function s = format_duration_short(seconds)
if ~isfinite(seconds) || seconds < 0
    s = 'unknown';
    return;
end
if seconds < 90
    s = sprintf('%.0f s', seconds);
elseif seconds < 3600
    s = sprintf('%.1f min', seconds/60);
else
    h = floor(seconds/3600);
    m = round((seconds - 3600*h)/60);
    if m == 60
        h = h + 1;
        m = 0;
    end
    s = sprintf('%dh %02dm', h, m);
end
end

function row = run_one_job(cfg, job)
try
    [r, cand, sea] = run_simulation_for_job(cfg, job);
    row = row_from_result(cfg, r, job, cand, sea);
catch ME
    row = failed_row(job, ME);
end
end

function [r, cand, sea, design, excitation, opt, tBase, yBase] = run_simulation_for_job(cfg, job)
cand = job.caseStruct;
sea = job.seaStruct;
design = make_design_from_case(cfg, cand);
[tBase, yBase] = synthesize_base_motion_local(cfg, sea.Hs_m, sea.Tz_s, job.warmupTime_s, job.evalTime_s, cfg.dt_s, job.wave_seed);
excitation = struct();
excitation.mode = 'timeseries';
excitation.t_s = tBase;
excitation.y_m = yBase;
excitation.period_s = double(job.evalTime_s);
excitation.R_load_Ohm = double(job.R_load_Ohm);
controlBase = double(job.R_control_base_Ohm);
if ~isfinite(controlBase) || controlBase <= 0
    controlBase = double(job.R_load_Ohm);
end
excitation.R_load_fn = make_R_load_fn(job.policyName, design, controlBase, cfg.policy);
opt = make_opt_local(cfg, design, double(cand.emMul) * double(job.emSensitivityMul), double(cand.package_limit_m), job.warmupTime_s, job.evalTime_s);
r = simulate_scaled_harvester_v8(design, excitation, opt);
end

function opt = make_opt_local(cfg, design, totalEmMul, packageLimit, warmupTime_s, evalTime_s)
opt = struct();
opt.dt_s = cfg.dt_s;
opt.nWarmupPeriods = warmupTime_s / evalTime_s;
opt.nSimPeriods = 1;
opt.vSmooth_mps = 0.004;
opt.coilConnection = char(cfg.validated.coilConnection_default);
opt.pdeModelMode = char(cfg.validated.pdeModelMode);
opt.Rcoil_per_branch_Ohm = cfg.validated.Rcoil_per_branch_Ohm;
opt.Rshunt_Ohm = cfg.validated.Rshunt_Ohm;
opt.RleadContact_Ohm = cfg.validated.RleadContact_Ohm;
opt.emScaleFactor = cfg.validated.emScaleFactor * totalEmMul;
opt.emCalibrationJsonPath = fullfile(cfg.outputDir, '__do_not_reapply_em_calibration__.json');
opt.pdeFieldDir = cfg.pdeFieldDir;
opt.pdeFieldCsvPath = fullfile(cfg.pdeFieldDir, 'field_PDE_case_A_coil_window.csv');
opt.pdeFieldJsonPath = fullfile(cfg.pdeFieldDir, 'field_PDE_case_A_coil_window.json');
opt.pdeCacheFolder = fullfile(cfg.pdeCacheFolder, sprintf('cache_N%02d', round(double(design.nCoils))));
ensure_folder(opt.pdeCacheFolder);
opt.pdeLookupPointsPerPeriod = 1200;
opt.forceRebuildPdeLookup = false;
opt.packagingLimit_m = packageLimit;
opt.targetPower_W = cfg.targetPower_W;
opt.maxCoilCurrent_A = cfg.maxCoilCurrent_A;
opt.m_ref_kg = cfg.validated.m_ref_kg;
opt.carriageLength_ref_m = cfg.validated.carriageLength_ref_m;
opt.Fc_ref_N = design.Fc_N;
opt.figureDPI = cfg.figureDPI;
end

function design = make_design_from_case(cfg, cand)
design = struct();
design.nCoils = double(cand.nCoils);
design.fn_target_Hz = double(cand.fn_target_Hz);
design.m_kg = double(cand.movingMass_kg);
design.carriageLength_m = double(cand.carriageLength_m);
design.endMargin_m = cfg.design.endMargin_m;
design.k3_N_per_m3 = cfg.design.k3_N_per_m3;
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

design.turnsPerCoil = 800;
design.coilID_mm = 29.2;
design.coilOD_mm = 45.8;
design.coilActiveLength_mm = 27.0;
design.coilRadialLayers = 16;
design.coilAxialTurnsPerLayer = 50;
design.coilPitch_m = 0.030;
design.magneticPeriod_m = 0.060;
raw_offsets = ((1:design.nCoils) - (design.nCoils + 1)/2) * design.coilPitch_m;
design.coilCenterOffsets_m = fold_offsets_to_period(raw_offsets, design.magneticPeriod_m);
design.coilPolarity = ones(1, design.nCoils);
design.coilPolarity(2:2:end) = -1;
end

function Rfn = make_R_load_fn(policyName, design, Rbase, pol)
policyName = string(policyName);
fixedPolicies = ["fixed_R", "baseline_hint_fixed", "best_global_fixed", "scheduled_fixed"];
if any(policyName == fixedPolicies)
    Rfn = [];
    return;
end
R0 = finite_or(double(Rbase), 50.0);
qHard = max(0.05, double(design.q_hard_limit_m));
fn = max(0.05, double(design.fn_target_Hz));
if pol.vRefMode == "constant"
    vRef = pol.vRefConstant_mps;
else
    vRef = max(0.05, 2*pi*fn*(pol.vRefStrokeFraction*qHard));
end
qBrake = max(0.02, pol.qBrakeFrac*qHard);
Rmin = max(pol.RminAbs_Ohm, pol.RminFracOfBase*R0);
Rmax = min(pol.RmaxAbs_Ohm, pol.RmaxFracOfBase*R0);
if Rmax <= Rmin; Rmax = 1.5*Rmin; end
alpha = pol.alpha;
gamma = pol.gammaBrake;
pb = pol.pBrake;
Rlow = clamp_scalar(pol.softBangbang_RlowFrac*R0, Rmin, Rmax);
Rhigh = clamp_scalar(pol.softBangbang_RhighFrac*R0, Rmin, Rmax);
vth = pol.softBangbang_vThresh_mps;
vw = max(1e-4, pol.softBangbang_vWidth_mps);
switch policyName
    case {"velocity_smooth_hint", "velocity_smooth_scheduled"}
        Rfn = @(t,q,qd) clamp_scalar(R0 ./ (1 + alpha.*abs(qd)./vRef), Rmin, Rmax); %#ok<INUSL>
    case {"stroke_brake_hint", "stroke_brake_scheduled"}
        Rfn = @(t,q,qd) clamp_scalar(R0 .* (1 - gamma.*min(1,(abs(q)./qBrake).^pb)), Rmin, Rmax); %#ok<INUSL>
    case {"combined_hint", "combined_scheduled"}
        Rfn = @(t,q,qd) clamp_scalar((R0 ./ (1 + alpha.*abs(qd)./vRef)) .* ...
            (1 - gamma.*min(1,(abs(q)./qBrake).^pb)), Rmin, Rmax); %#ok<INUSL>
    case {"soft_bangbang_hint", "soft_bangbang_scheduled"}
        Rfn = @(t,q,qd) soft_bangbang_R(qd, Rlow, Rhigh, vth, vw, Rmin, Rmax); %#ok<INUSL>
    otherwise
        error('Unknown dynamic policyName: %s', policyName);
end
end

function R = soft_bangbang_R(qdot, Rlow, Rhigh, vThresh, vWidth, Rmin, Rmax)
s = 1 ./ (1 + exp(-(abs(qdot)-vThresh)./vWidth));
R = Rhigh - (Rhigh-Rlow).*s;
R = clamp_scalar(R, Rmin, Rmax);
end

%% =====================================================================
%% JOB BUILDERS
%% =====================================================================

function jobs = build_fixed_tune_jobs(cfg, Tcases, Tsea, nSeeds, Rgrid, emGrid, stageName)
jobs = repmat(empty_job(), 0, 1);
idx = 0;
for ic = 1:height(Tcases)
    for ie = 1:numel(emGrid)
        for isea = 1:height(Tsea)
            for iseed = 1:nSeeds
                seed = make_wave_seed(cfg, stageName, ic, isea, iseed, ie);
                for iR = 1:numel(Rgrid)
                    idx = idx + 1;
                    jobs(idx,1) = make_job(stageName, Tcases(ic,:), Tsea(isea,:), iseed, seed, ...
                        "fixed_R", "fixed_load_grid", Rgrid(iR), Rgrid(iR), Rgrid(iR), emGrid(ie), ...
                        cfg.warmupTime_s, cfg.evalTime_s, NaN); %#ok<AGROW>
                end
            end
        end
    end
end
end

function jobs = build_dynamic_screen_jobs(cfg, Tcases, Tsea, nSeeds, policyNames, Tscheduled, stageName)
jobs = repmat(empty_job(), 0, 1);
idx = 0;
emMul = 1.0;
ie = 1;
for ic = 1:height(Tcases)
    caseID = string(Tcases.caseID(ic));
    for isea = 1:height(Tsea)
        seaID = string(Tsea.sea_state_id(isea));
        for iseed = 1:nSeeds
            seed = make_wave_seed(cfg, stageName, ic, isea, iseed, ie);
            for ip = 1:numel(policyNames)
                pname = string(policyNames(ip));
                if contains(pname, "scheduled")
                    [Rcontrol, ok] = get_scheduled_R(Tscheduled, caseID, seaID, emMul);
                    if ~ok; Rcontrol = Tcases.R_load_hint_Ohm(ic); end
                    Rlabel = -1;
                    baseMode = "scheduled_by_sea_state";
                else
                    Rcontrol = Tcases.R_load_hint_Ohm(ic);
                    Rlabel = Rcontrol;
                    baseMode = "candidate_hint";
                end
                idx = idx + 1;
                jobs(idx,1) = make_job(stageName, Tcases(ic,:), Tsea(isea,:), iseed, seed, ...
                    pname, baseMode, Rlabel, Rcontrol, Rcontrol, emMul, cfg.warmupTime_s, cfg.evalTime_s, NaN); %#ok<AGROW>
            end
        end
    end
end
end

function jobs = build_final_jobs(cfg, Tcombos, Tcases, Tsea, nSeeds, emGrid, Tscheduled, Tglobal)
jobs = repmat(empty_job(), 0, 1);
idx = 0;
for icombo = 1:height(Tcombos)
    caseID = string(Tcombos.caseID(icombo));
    icase = find(string(Tcases.caseID)==caseID, 1, 'first');
    if isempty(icase)
        warning('Final combo caseID %s missing from Tcases; skipping.', caseID);
        continue;
    end
    for ie = 1:numel(emGrid)
        emMul = emGrid(ie);
        for isea = 1:height(Tsea)
            seaID = string(Tsea.sea_state_id(isea));
            for iseed = 1:nSeeds
                seed = make_wave_seed(cfg, 'final', icase, isea, iseed, ie);
                pname = string(Tcombos.policyName(icombo));
                bMode = string(Tcombos.baseMode(icombo));
                Rlabel = double(Tcombos.R_base_Ohm(icombo));
                Rcontrol = Rlabel;
                Rrun = double(Tcombos.R_load_Ohm(icombo));
                if pname == "baseline_hint_fixed"
                    Rcontrol = double(Tcases.R_load_hint_Ohm(icase));
                    Rrun = Rcontrol;
                    Rlabel = Rcontrol;
                elseif pname == "best_global_fixed"
                    [Rg, okG] = get_global_R(Tglobal, caseID, emMul);
                    if okG
                        Rcontrol = Rg; Rrun = Rg; Rlabel = -2;
                    else
                        Rcontrol = double(Tcases.R_load_hint_Ohm(icase)); Rrun = Rcontrol; Rlabel = Rcontrol;
                    end
                elseif pname == "scheduled_fixed" || contains(pname, "scheduled") || contains(bMode, "scheduled")
                    [Rs, okS] = get_scheduled_R(Tscheduled, caseID, seaID, emMul);
                    if okS
                        Rcontrol = Rs; Rrun = Rs; Rlabel = -1;
                    else
                        Rcontrol = double(Tcases.R_load_hint_Ohm(icase)); Rrun = Rcontrol; Rlabel = Rcontrol;
                    end
                end
                idx = idx + 1;
                jobs(idx,1) = make_job('final', Tcases(icase,:), Tsea(isea,:), iseed, seed, ...
                    pname, bMode, Rlabel, Rcontrol, Rrun, emMul, cfg.warmupTime_s, cfg.evalTime_s, ...
                    double(Tcombos.final_combo_index(icombo))); %#ok<AGROW>
            end
        end
    end
end
end

function job = make_job(stageName, caseRow, seaRow, seedIndex, waveSeed, policyName, baseMode, Rlabel, Rcontrol, Rrun, emMul, warmupTime, evalTime, finalComboIndex)
caseStruct = table2struct(caseRow);
seaStruct = table2struct(seaRow);
job = empty_job();
job.stageName = string(stageName);
job.final_combo_index = double(finalComboIndex);
job.caseID = string(caseStruct.caseID);
job.candidateID = string(caseStruct.candidateID);
job.caseStruct = caseStruct;
job.sea_state_id = string(seaStruct.sea_state_id);
job.seaStruct = seaStruct;
job.seed_index = double(seedIndex);
job.wave_seed = double(waveSeed);
job.policyName = string(policyName);
job.baseMode = string(baseMode);
job.R_base_Ohm = double(Rlabel);
job.R_control_base_Ohm = double(Rcontrol);
job.R_load_Ohm = double(Rrun);
job.emSensitivityMul = double(emMul);
job.warmupTime_s = double(warmupTime);
job.evalTime_s = double(evalTime);
end

function job = empty_job()
job = struct();
job.stageName = "";
job.final_combo_index = NaN;
job.caseID = "";
job.candidateID = "";
job.caseStruct = struct();
job.sea_state_id = "";
job.seaStruct = struct();
job.seed_index = NaN;
job.wave_seed = NaN;
job.policyName = "";
job.baseMode = "";
job.R_base_Ohm = NaN;
job.R_control_base_Ohm = NaN;
job.R_load_Ohm = NaN;
job.emSensitivityMul = NaN;
job.warmupTime_s = NaN;
job.evalTime_s = NaN;
end

function seed = make_wave_seed(cfg, stageName, icase, isea, iseed, iem)
stageName = string(stageName);
switch stageName
    case "load_tune_allstate"
        offset = 10000000;
    case "dynamic_screen"
        offset = 20000000;
    case "final"
        offset = 30000000;
    otherwise
        offset = 90000000;
end
seed = cfg.randomBaseSeed + offset + 100000*icase + 1000*isea + 10*iseed + iem;
end

%% =====================================================================
%% RESULT ROWS
%% =====================================================================

function row = row_from_result(cfg, r, job, cand, sea)
row = base_result_row(job, cand, sea);
row.status = string(r.status);
row.message = string(r.message);
row.Pavail_mean_W = double(getfield_default(r,'Pavail_mean_W',NaN));
row.Pbypass_mean_W = double(getfield_default(r,'Pbypass_mean_W',NaN));
row.Vload_rms_V = double(getfield_default(r,'Vload_rms_V',NaN));
row.Iload_rms_A = double(getfield_default(r,'Iload_rms_A',NaN));
row.Iload_peak_A = double(getfield_default(r,'Iload_peak_A',NaN));
row.Icoil_rms_A_max = double(getfield_default(r,'Icoil_rms_A_max',NaN));
row.q_pp_m = double(getfield_default(r,'qPeakToPeak_m',NaN));
row.q_min_m = double(getfield_default(r,'qMin_m',NaN));
row.q_max_m = double(getfield_default(r,'qMax_m',NaN));
row.Lrod_required_m = double(getfield_default(r,'Lrod_required_m',NaN));
row.currentFeasible = logical(getfield_default(r,'currentFeasible',false));
row.rodLengthFeasible = logical(getfield_default(r,'rodLengthFeasible',false));
row.feasible = logical(getfield_default(r,'feasible',false));
row.c_em_eff_Ns_per_m = double(getfield_default(r,'c_em_eff_Ns_per_m',NaN));
row.zeta_eff = double(getfield_default(r,'zeta_eff',NaN));
row.a_carriage_peak_mps2 = double(getfield_default(r,'a_carriage_peak_mps2',NaN));
row.R_load_dynamic = logical(getfield_default(r,'R_load_dynamic',false));
row.R_load_mean_Ohm = double(getfield_default(r,'R_load_mean_Ohm',job.R_load_Ohm));
row.R_load_min_Ohm = double(getfield_default(r,'R_load_min_Ohm',job.R_load_Ohm));
row.R_load_max_Ohm = double(getfield_default(r,'R_load_max_Ohm',job.R_load_Ohm));
if isfield(r,'stops')
    s = r.stops;
    row.stop_contact_fraction = double(getfield_default(s,'time_fraction_in_contact',0));
    row.stop_contact_events = double(getfield_default(s,'contact_events',0));
    row.x_bump_peak_m = double(getfield_default(s,'max_penetration_m',0));
    row.bottomed_out = logical(getfield_default(s,'bottomed_out',false));
    row.F_stop_peak_N = double(getfield_default(s,'F_stop_peak_N',0));
    row.F_stop_rms_N = double(getfield_default(s,'F_stop_rms_N',0));
    row.stop_spring_energy_peak_J = double(getfield_default(s,'stop_spring_energy_peak_J',0));
    row.stop_damping_energy_J = double(getfield_default(s,'stop_damping_energy_J',0));
    row.stop_damping_mean_power_W = double(getfield_default(s,'stop_damping_mean_power_W',0));
else
    row.stop_contact_fraction = 0; row.stop_contact_events = 0; row.x_bump_peak_m = 0;
    row.bottomed_out = false; row.F_stop_peak_N = 0; row.F_stop_rms_N = 0;
    row.stop_spring_energy_peak_J = 0; row.stop_damping_energy_J = 0; row.stop_damping_mean_power_W = 0;
end
row.controlled_feasible = string(row.status)=="ok" && row.currentFeasible && ~row.bottomed_out && ...
    row.F_stop_peak_N <= cfg.maxStopForce_N && ...
    (isnan(row.a_carriage_peak_mps2) || row.a_carriage_peak_mps2 <= cfg.maxAccel_mps2) && ...
    row.stop_contact_fraction <= cfg.maxContactFraction;
end

function row = failed_row(job, ME)
row = base_result_row(job, job.caseStruct, job.seaStruct);
row.status = "failed";
row.message = string(ME.message);
fields = {'Pavail_mean_W','Pbypass_mean_W','Vload_rms_V','Iload_rms_A','Iload_peak_A','Icoil_rms_A_max', ...
    'q_pp_m','q_min_m','q_max_m','Lrod_required_m','c_em_eff_Ns_per_m','zeta_eff','a_carriage_peak_mps2', ...
    'R_load_mean_Ohm','R_load_min_Ohm','R_load_max_Ohm','stop_contact_fraction','stop_contact_events','x_bump_peak_m', ...
    'F_stop_peak_N','F_stop_rms_N','stop_spring_energy_peak_J','stop_damping_energy_J','stop_damping_mean_power_W'};
for k = 1:numel(fields); row.(fields{k}) = NaN; end
row.currentFeasible = false; row.rodLengthFeasible = false; row.feasible = false;
row.R_load_dynamic = ~ismember(string(job.policyName), ["fixed_R","baseline_hint_fixed","best_global_fixed","scheduled_fixed"]);
row.bottomed_out = true;
row.controlled_feasible = false;
end

function row = base_result_row(job, cand, sea)
row = struct();
row.stageName = string(job.stageName);
row.final_combo_index = double(job.final_combo_index);
row.caseID = string(job.caseID);
row.candidateID = string(job.candidateID);
row.scenario = string(cand.scenario);
row.screen_class = string(cand.screen_class);
row.variant_label = string(cand.variant_label);
row.is_package_override = logical(cand.is_package_override);
row.package_override_label = string(cand.package_override_label);
row.nCoils = double(cand.nCoils);
row.movingMass_kg = double(cand.movingMass_kg);
row.fn_target_Hz = double(cand.fn_target_Hz);
row.carriageLength_m = double(cand.carriageLength_m);
row.package_limit_m = double(cand.package_limit_m);
row.q_hard_limit_m = double(cand.q_hard_limit_m);
row.q_stop_m = double(cand.q_stop_m);
row.x_bump_max_m = double(cand.x_bump_max_m);
row.F_stop_design_N = double(cand.F_stop_design_N);
row.k_stop_N_per_m = double(cand.k_stop_N_per_m);
row.n_stop_exponent = double(cand.n_stop_exponent);
row.stop_zeta = double(cand.stop_zeta);
row.c_stop_Ns_per_m = double(cand.c_stop_Ns_per_m);
row.Fc_N = double(cand.Fc_N);
row.c_visc_Ns_per_m = double(cand.c_visc_Ns_per_m);
row.candidate_emMul = double(cand.emMul);
row.emSensitivityMul = double(job.emSensitivityMul);
row.total_emMul = double(cand.emMul) * double(job.emSensitivityMul);
row.R_load_hint_Ohm = double(cand.R_load_hint_Ohm);
row.policyName = string(job.policyName);
row.baseMode = string(job.baseMode);
row.R_base_Ohm = double(job.R_base_Ohm);
row.R_control_base_Ohm = double(job.R_control_base_Ohm);
row.R_load_Ohm = double(job.R_load_Ohm);
row.sea_state_id = string(sea.sea_state_id);
row.Hs_m = double(sea.Hs_m);
row.Tz_s = double(sea.Tz_s);
row.Tp_s = double(sea.Tp_s);
row.class = string(sea.class);
row.rep_weight = double(sea.rep_weight);
row.stage_weight = double(sea.stage_weight);
row.seed_index = double(job.seed_index);
row.wave_seed = double(job.wave_seed);
row.warmupTime_s = double(job.warmupTime_s);
row.evalTime_s = double(job.evalTime_s);
end

%% =====================================================================
%% AGGREGATION AND SELECTION
%% =====================================================================

function Tagg = aggregate_by_seastate(T, Tsea, groupVars)
if isempty(T); Tagg = table(); return; end
T = attach_stage_weights(T, Tsea);
[G, groupTable] = findgroups(T(:, groupVars));
rows = cell(max(G),1);
for g = 1:max(G)
    A = T(G==g,:);
    ok = string(A.status)=="ok" & isfinite(A.Pavail_mean_W);
    P = A.Pavail_mean_W; P(~ok) = 0;
    row = table2struct(groupTable(g,:));
    row.n_runs = height(A);
    row.n_ok = sum(ok);
    row.all_ok = all(ok);
    row.power_mean_W = mean(P, 'omitnan');
    row.power_std_W = std(P, 'omitnan');
    row.power_max_seed_W = max_omitnan(A.Pavail_mean_W(ok));
    row.Lrod_required_max_m = max_omitnan(A.Lrod_required_m(ok));
    row.q_pp_max_m = max_omitnan(A.q_pp_m(ok));
    row.accel_peak_mps2 = max_omitnan(A.a_carriage_peak_mps2(ok));
    row.accel_peak_g = row.accel_peak_mps2/9.81;
    row.Icoil_rms_max_A = max_omitnan(A.Icoil_rms_A_max(ok));
    row.Iload_peak_max_A = max_omitnan(A.Iload_peak_A(ok));
    row.F_stop_peak_N = max_omitnan(A.F_stop_peak_N(ok));
    row.stop_contact_fraction_max = max_omitnan(A.stop_contact_fraction(ok));
    row.bottomed_out_any = any(A.bottomed_out);
    row.all_controlled = all(A.controlled_feasible) && all(ok);
    row.R_load_mean_Ohm = mean_omitnan(A.R_load_mean_Ohm(ok));
    row.R_load_min_Ohm = min_omitnan(A.R_load_min_Ohm(ok));
    row.R_load_max_Ohm = max_omitnan(A.R_load_max_Ohm(ok));
    row.stage_weight = first_finite(A.stage_weight, NaN);
    row.rep_weight = first_finite(A.rep_weight, NaN);
    rows{g} = row;
end
Tagg = struct2table(vertcat(rows{:}));
end

function Tglobal = build_global_load_table(cfg, TloadAgg, Tsea)
keys = {'caseID','candidateID','package_limit_m','emSensitivityMul','R_load_Ohm'};
[G, keyTab] = findgroups(TloadAgg(:, keys));
rows = cell(max(G),1);
for g = 1:max(G)
    A = attach_stage_weights(TloadAgg(G==g,:), Tsea);
    row = table2struct(keyTab(g,:));
    row.weighted_power_W = weighted_sum(A.power_mean_W, A.stage_weight);
    row.controlled_weighted_power_W = weighted_sum(A.power_mean_W .* double(A.all_controlled), A.stage_weight);
    row.controlled_state_fraction = weighted_sum(double(A.all_controlled), A.stage_weight);
    row.all_states_controlled = all(A.all_controlled);
    row.max_required_package_m = max_omitnan(A.Lrod_required_max_m);
    row.max_accel_g = max_omitnan(A.accel_peak_g);
    row.bottomed_out_any = any(A.bottomed_out_any);
    row.max_stop_force_N = max_omitnan(A.F_stop_peak_N);
    row.max_contact_fraction = max_omitnan(A.stop_contact_fraction_max);
    rows{g} = row;
end
Tall = struct2table(vertcat(rows{:}));
caseKeys = {'caseID','candidateID','package_limit_m','emSensitivityMul'};
[G2, key2] = findgroups(Tall(:, caseKeys));
rows2 = cell(max(G2),1);
for g = 1:max(G2)
    A = Tall(G2==g,:);
    A = sortrows(A, {'controlled_weighted_power_W','weighted_power_W'}, {'descend','descend'});
    row = table2struct(key2(g,:));
    row.selected_R_global_Ohm = double(A.R_load_Ohm(1));
    row.weighted_power_W = double(A.weighted_power_W(1));
    row.controlled_weighted_power_W = double(A.controlled_weighted_power_W(1));
    row.controlled_state_fraction = double(A.controlled_state_fraction(1));
    row.all_states_controlled = logical(A.all_states_controlled(1));
    row.max_required_package_m = double(A.max_required_package_m(1));
    row.max_accel_g = double(A.max_accel_g(1));
    row.bottomed_out_any = logical(A.bottomed_out_any(1));
    row.max_stop_force_N = double(A.max_stop_force_N(1));
    row.max_contact_fraction = double(A.max_contact_fraction(1));
    rows2{g} = row;
end
Tglobal = struct2table(vertcat(rows2{:}));
Tglobal = sortrows(Tglobal, {'controlled_weighted_power_W','weighted_power_W'}, {'descend','descend'});
if cfg.targetPower_W < 0; warning('Unused guard.'); end
end

function Tscheduled = build_scheduled_load_table(cfg, TloadAgg)
keys = {'caseID','candidateID','package_limit_m','emSensitivityMul','sea_state_id'};
[G, keyTab] = findgroups(TloadAgg(:, keys));
rows = cell(max(G),1);
for g = 1:max(G)
    A = TloadAgg(G==g,:);
    C = A(A.all_controlled,:);
    if isempty(C)
        C = A;
        selectionMode = "max_power_no_controlled_available";
    else
        selectionMode = "max_power_controlled_first";
    end
    [~, ib] = max(C.power_mean_W);
    B = C(ib,:);
    row = table2struct(keyTab(g,:));
    row.selected_R_Ohm = double(B.R_load_Ohm);
    row.selected_power_W = double(B.power_mean_W);
    row.selected_all_controlled = logical(B.all_controlled);
    row.selectionMode = selectionMode;
    row.stage_weight = double(B.stage_weight);
    row.accel_peak_g = double(B.accel_peak_g);
    row.Lrod_required_max_m = double(B.Lrod_required_max_m);
    row.bottomed_out_any = logical(B.bottomed_out_any);
    rows{g} = row;
end
Tscheduled = struct2table(vertcat(rows{:}));
if cfg.targetPower_W < 0; warning('Unused guard.'); end
end

function Tsummary = summarize_policy_table(Tagg, Tsea, label)
if isempty(Tagg); Tsummary = table(); return; end
keyCandidates = {'final_combo_index','caseID','candidateID','package_limit_m','emSensitivityMul','policyName','baseMode','R_base_Ohm'};
keyVars = keyCandidates(ismember(keyCandidates, Tagg.Properties.VariableNames));
[G, keyTab] = findgroups(Tagg(:, keyVars));
rows = cell(max(G),1);
for g = 1:max(G)
    A = attach_stage_weights(Tagg(G==g,:), Tsea);
    row = table2struct(keyTab(g,:));
    row.summary_stage = string(label);
    row.weighted_power_W = weighted_sum(A.power_mean_W, A.stage_weight);
    row.controlled_weighted_power_W = weighted_sum(A.power_mean_W .* double(A.all_controlled), A.stage_weight);
    row.controlled_state_fraction = weighted_sum(double(A.all_controlled), A.stage_weight);
    row.all_states_controlled = all(A.all_controlled);
    row.max_required_package_m = max_omitnan(A.Lrod_required_max_m);
    row.max_accel_g = max_omitnan(A.accel_peak_g);
    row.bottomed_out_any = any(A.bottomed_out_any);
    row.max_stop_force_N = max_omitnan(A.F_stop_peak_N);
    row.max_contact_fraction = max_omitnan(A.stop_contact_fraction_max);
    row.max_Icoil_rms_A = max_omitnan(A.Icoil_rms_max_A);
    row.R_load_mean_over_states_Ohm = mean_omitnan(A.R_load_mean_Ohm);
    row.R_load_min_over_states_Ohm = min_omitnan(A.R_load_min_Ohm);
    row.R_load_max_over_states_Ohm = max_omitnan(A.R_load_max_Ohm);
    row.n_state_rows = height(A);
    rows{g} = row;
end
Tsummary = struct2table(vertcat(rows{:}));
Tsummary = sortrows(Tsummary, {'controlled_weighted_power_W','weighted_power_W'}, {'descend','descend'});
end

function Tcombos = select_final_combos_v2(cfg, Tcases, Tglobal, Tscheduled, TdynSummary)
rows = {};
idx = 0;
% Select fixed-reference cases based on the best of global/scheduled at any EM.
TcaseRank = Tglobal;
TcaseRank.rank_power = max(TcaseRank.controlled_weighted_power_W, TcaseRank.weighted_power_W.*0); %#ok<NASGU>
TcaseRank = sortrows(TcaseRank, {'controlled_weighted_power_W','weighted_power_W'}, {'descend','descend'});
caseIDs = unique(string(TcaseRank.caseID), 'stable');
caseIDs = caseIDs(1:min(numel(caseIDs), cfg.maxFinalFixedCases));
for i = 1:numel(caseIDs)
    ic = find(string(Tcases.caseID)==caseIDs(i), 1, 'first');
    if isempty(ic); continue; end
    idx = idx + 1; rows{idx,1} = combo_from_case(Tcases(ic,:), "baseline_hint_fixed", "candidate_hint", double(Tcases.R_load_hint_Ohm(ic)), "baseline_reference", NaN, NaN); %#ok<AGROW>
    idx = idx + 1; rows{idx,1} = combo_from_case(Tcases(ic,:), "best_global_fixed", "global_allstate_em_specific", -2, "allstate_global_fixed_tuning", NaN, NaN); %#ok<AGROW>
    idx = idx + 1; rows{idx,1} = combo_from_case(Tcases(ic,:), "scheduled_fixed", "scheduled_by_sea_state_em_specific", -1, "allstate_scheduled_fixed_tuning", NaN, NaN); %#ok<AGROW>
end
% Add dynamic policies from screen.
D = sortrows(TdynSummary, {'controlled_weighted_power_W','weighted_power_W'}, {'descend','descend'});
for i = 1:min(height(D), cfg.maxFinalDynamicCombos)
    ic = find(string(Tcases.caseID)==string(D.caseID(i)), 1, 'first');
    if isempty(ic); continue; end
    if any(string(D.policyName(i)) == ["baseline_hint_fixed","best_global_fixed","scheduled_fixed"]); continue; end
    idx = idx + 1;
    rows{idx,1} = combo_from_case(Tcases(ic,:), string(D.policyName(i)), string(D.baseMode(i)), double(D.R_base_Ohm(i)), ...
        "dynamic_screen", double(D.weighted_power_W(i)), double(D.controlled_weighted_power_W(i))); %#ok<AGROW>
end
Tcombos = struct2table(vertcat(rows{:}));
[~, ia] = unique(strcat(string(Tcombos.caseID), '|', string(Tcombos.policyName), '|', string(Tcombos.baseMode), '|', compose('%.6f', Tcombos.R_base_Ohm)), 'stable');
Tcombos = Tcombos(sort(ia), :);
Tcombos.final_combo_index = (1:height(Tcombos)).';
% Store useful rough scores for fixed references from Tglobal/Tscheduled.
for i = 1:height(Tcombos)
    if isnan(Tcombos.screen_weighted_power_W(i))
        caseID = string(Tcombos.caseID(i));
        switch string(Tcombos.policyName(i))
            case "best_global_fixed"
                A = Tglobal(string(Tglobal.caseID)==caseID,:);
                if ~isempty(A)
                    A = sortrows(A, {'controlled_weighted_power_W','weighted_power_W'}, {'descend','descend'});
                    Tcombos.screen_weighted_power_W(i) = A.weighted_power_W(1);
                    Tcombos.screen_controlled_weighted_power_W(i) = A.controlled_weighted_power_W(1);
                end
            case "scheduled_fixed"
                A = Tscheduled(string(Tscheduled.caseID)==caseID & abs(Tscheduled.emSensitivityMul-1.0)<1e-9,:);
                if ~isempty(A)
                    Tcombos.screen_weighted_power_W(i) = weighted_sum(A.selected_power_W, A.stage_weight);
                    Tcombos.screen_controlled_weighted_power_W(i) = weighted_sum(A.selected_power_W.*double(A.selected_all_controlled), A.stage_weight);
                end
            otherwise
                Tcombos.screen_weighted_power_W(i) = 0;
                Tcombos.screen_controlled_weighted_power_W(i) = 0;
        end
    end
end
Tcombos = sortrows(Tcombos, {'screen_controlled_weighted_power_W','screen_weighted_power_W'}, {'descend','descend'});
Tcombos.final_combo_index = (1:height(Tcombos)).';
end

function row = combo_from_case(C, policyName, baseMode, Rbase, source, screenP, screenPc)
row = struct();
row.final_combo_index = NaN;
row.caseID = string(C.caseID);
row.candidateID = string(C.candidateID);
row.scenario = string(C.scenario);
row.screen_class = string(C.screen_class);
row.nCoils = double(C.nCoils);
row.movingMass_kg = double(C.movingMass_kg);
row.fn_target_Hz = double(C.fn_target_Hz);
row.package_limit_m = double(C.package_limit_m);
row.R_load_hint_Ohm = double(C.R_load_hint_Ohm);
row.policyName = string(policyName);
row.baseMode = string(baseMode);
row.R_base_Ohm = double(Rbase);
row.R_load_Ohm = double(Rbase);
row.selection_source = string(source);
row.screen_weighted_power_W = double(screenP);
row.screen_controlled_weighted_power_W = double(screenPc);
end

function [R, ok] = get_scheduled_R(Tscheduled, caseID, seaID, emMul)
ok = false; R = NaN;
if isempty(Tscheduled); return; end
idx = find(string(Tscheduled.caseID)==string(caseID) & string(Tscheduled.sea_state_id)==string(seaID) & abs(Tscheduled.emSensitivityMul-emMul)<1e-9, 1, 'first');
if isempty(idx); return; end
R = double(Tscheduled.selected_R_Ohm(idx));
ok = isfinite(R) && R > 0;
end

function [R, ok] = get_global_R(Tglobal, caseID, emMul)
ok = false; R = NaN;
if isempty(Tglobal); return; end
idx = find(string(Tglobal.caseID)==string(caseID) & abs(Tglobal.emSensitivityMul-emMul)<1e-9, 1, 'first');
if isempty(idx); return; end
R = double(Tglobal.selected_R_global_Ohm(idx));
ok = isfinite(R) && R > 0;
end

%% =====================================================================
%% CANDIDATE AND SEA TABLES
%% =====================================================================

function T = normalize_candidate_table(T)
required = {'candidateID','scenario','nCoils','movingMass_kg','fn_target_Hz','carriageLength_m', ...
    'emMul','Fc_N','c_visc_Ns_per_m','R_load_hint_Ohm','package_limit_m','q_hard_limit_m', ...
    'x_bump_max_m','F_stop_design_N','stop_zeta','k_stop_N_per_m','q_stop_m', ...
    'n_stop_exponent','c_stop_Ns_per_m'};
for i = 1:numel(required)
    if ~ismember(required{i}, T.Properties.VariableNames)
        error('Candidate table missing required column: %s', required{i});
    end
end
for v = ["candidateID","scenario","screen_class","variant_label"]
    if ismember(char(v), T.Properties.VariableNames)
        T.(char(v)) = string(T.(char(v)));
    end
end
if ~ismember('screen_class', T.Properties.VariableNames); T.screen_class = repmat("unknown", height(T), 1); end
if ~ismember('variant_label', T.Properties.VariableNames); T.variant_label = repmat("", height(T), 1); end
end

function T = normalize_sea_table(T)
required = {'sea_state_id','Hs_m','Tz_s','Tp_s','rep_weight','is_operational','class'};
for i = 1:numel(required)
    if ~ismember(required{i}, T.Properties.VariableNames)
        error('Sea-state table missing required column: %s', required{i});
    end
end
T.sea_state_id = string(T.sea_state_id);
T.class = string(T.class);
T.is_operational = logical(T.is_operational);
T.rep_weight = normalize_weights(T.rep_weight);
end

function Tcases = build_candidate_cases(cfg, Tcand)
rows = {};
idx = 0;
for id = string(cfg.baseCandidateIDs)
    ic = find(string(Tcand.candidateID)==id, 1, 'first');
    if isempty(ic)
        warning('Candidate %s not found in final_candidates.csv. Skipping.', id);
        continue;
    end
    base = Tcand(ic,:);
    idx = idx + 1; rows{idx,1} = make_case_row(cfg, base, NaN, false); %#ok<AGROW>
    if any(string(cfg.strictPackageCandidateIDs)==id)
        for p = cfg.strictPackageGrid_m
            if abs(p - base.package_limit_m) < 1e-9; continue; end
            idx = idx + 1; rows{idx,1} = make_case_row(cfg, base, p, true); %#ok<AGROW>
        end
    end
end
Tcases = vertcat(rows{:});
valid = isfinite(Tcases.q_hard_limit_m) & Tcases.q_hard_limit_m > 0 & isfinite(Tcases.q_stop_m) & Tcases.q_stop_m >= 0 & Tcases.q_stop_m < Tcases.q_hard_limit_m;
if any(~valid)
    warning('Dropping %d invalid package cases.', sum(~valid));
    Tcases = Tcases(valid,:);
end
Tcases = sortrows(Tcases, {'candidateID','package_limit_m'});
end

function Trow = make_case_row(cfg, base, packageOverride, isOverride)
Trow = base;
if isOverride
    pkg = double(packageOverride);
    carriage = double(base.carriageLength_m);
    qHard = 0.5*(pkg - carriage - 2*cfg.design.endMargin_m);
    xBump = double(base.x_bump_max_m);
    if ~isfinite(xBump) || xBump <= 0; xBump = max(0.03, 0.10*qHard); end
    qStop = qHard - xBump;
    if qStop < 0.02
        qStop = max(0, 0.85*qHard);
        xBump = qHard - qStop;
    end
    Trow.package_limit_m = pkg;
    Trow.q_hard_limit_m = qHard;
    Trow.q_stop_m = qStop;
    Trow.x_bump_max_m = xBump;
    Fdes = double(base.F_stop_design_N);
    nexp = double(base.n_stop_exponent);
    if isfinite(Fdes) && Fdes > 0 && isfinite(xBump) && xBump > 0 && isfinite(nexp) && nexp > 0
        Trow.k_stop_N_per_m = Fdes / (xBump^nexp);
    end
    if isfinite(Trow.k_stop_N_per_m) && Trow.k_stop_N_per_m > 0 && isfinite(Trow.stop_zeta)
        kLin = max(Trow.k_stop_N_per_m * max(xBump,1e-4)^(max(Trow.n_stop_exponent,1)-1), 1e-6);
        Trow.c_stop_Ns_per_m = 2*Trow.stop_zeta*sqrt(double(base.movingMass_kg)*kLin);
    end
end
Trow.is_package_override = isOverride;
if isOverride
    Trow.package_override_label = "pkg" + strrep(sprintf('%.2f', Trow.package_limit_m), '.', 'p');
else
    Trow.package_override_label = "original";
end
Trow.caseID = string(Trow.candidateID) + "_" + Trow.package_override_label;
end

%% =====================================================================
%% PREFLIGHT, PARALLEL AND TRACES
%% =====================================================================

function run_smoke_test(cfg, Tcases, Tsea)
fprintf('\n========== SMOKE TEST ==========%s', newline);
smokeCfg = cfg; smokeCfg.dt_s = max(cfg.dt_s, 0.012);
job1 = make_job('smoke', Tcases(1,:), Tsea(1,:), 1, cfg.randomBaseSeed+101, "fixed_R", "smoke", Tcases.R_load_hint_Ohm(1), Tcases.R_load_hint_Ohm(1), Tcases.R_load_hint_Ohm(1), 1, 12, 18, NaN);
job2 = make_job('smoke', Tcases(1,:), Tsea(1,:), 1, cfg.randomBaseSeed+102, "combined_hint", "smoke", Tcases.R_load_hint_Ohm(1), Tcases.R_load_hint_Ohm(1), Tcases.R_load_hint_Ohm(1), 1, 12, 18, NaN);
r1 = run_one_job(smokeCfg, job1); if string(r1.status) ~= "ok"; error('Smoke fixed failed: %s', r1.message); end
r2 = run_one_job(smokeCfg, job2); if string(r2.status) ~= "ok"; error('Smoke dynamic failed: %s', r2.message); end
fprintf('Smoke fixed OK: P=%.3f W, qpp=%.3f m, accel=%.2f g\n', r1.Pavail_mean_W, r1.q_pp_m, r1.a_carriage_peak_mps2/9.81);
fprintf('Smoke dynamic OK: P=%.3f W, qpp=%.3f m, accel=%.2f g\n', r2.Pavail_mean_W, r2.q_pp_m, r2.a_carriage_peak_mps2/9.81);
end

function prebuild_pde_caches(cfg, Tcases, Tsea)
fprintf('\n========== PDE CACHE WARM-UP ==========%s', newline);
Ns = unique(Tcases.nCoils);
for i = 1:numel(Ns)
    ic = find(Tcases.nCoils==Ns(i), 1, 'first');
    warmCfg = cfg; warmCfg.dt_s = max(cfg.dt_s, 0.012);
    job = make_job('cache', Tcases(ic,:), Tsea(1,:), 1, cfg.randomBaseSeed+777+i, "fixed_R", "cache", Tcases.R_load_hint_Ohm(ic), Tcases.R_load_hint_Ohm(ic), Tcases.R_load_hint_Ohm(ic), 1, 8, 12, NaN);
    fprintf('Cache check nCoils=%d ... ', Ns(i));
    r = run_one_job(warmCfg, job);
    if string(r.status) ~= "ok"; error('PDE cache warm-up failed for nCoils=%d: %s', Ns(i), r.message); end
    fprintf('OK\n');
end
end

function usePool = start_parallel_pool(cfg)
usePool = false;
if ~cfg.useParallel; return; end
if ~parallel_available()
    warning('Parallel Computing Toolbox unavailable. Running serially.'); return;
end
try
    pool = gcp('nocreate');
    if isempty(pool)
        pool = parpool('local', cfg.numWorkers);
    end
    paths = candidate_worker_paths(cfg.scriptDir);
    for i = 1:numel(paths)
        if exist(paths{i}, 'dir')
            f = parfevalOnAll(@addpath, 0, paths{i}, '-begin'); wait(f);
        end
    end
    fprintf('Parallel pool ready with %d workers.\n', pool.NumWorkers);
    usePool = true;
catch ME
    warning('Parallel startup failed: %s. Running serially.', ME.message);
end
end

function tf = parallel_available()
try
    tf = license('test','Distrib_Computing_Toolbox') && ~isempty(ver('parallel'));
catch
    tf = false;
end
end

function save_selected_final_traces(cfg, TfinalSummary, TfinalAgg, TfinalCombos, Tcases, TseaAll, Tscheduled, Tglobal)
traceDir = fullfile(cfg.outputDir, 'selected_time_traces');
ensure_folder(traceDir);
T = sortrows(TfinalSummary, {'controlled_weighted_power_W','weighted_power_W'}, {'descend','descend'});
T = T(1:min(height(T), cfg.nTraceCasesToSave), :);
traceRows = cell(height(T),1);
for i = 1:height(T)
    comboID = T.final_combo_index(i);
    emMul = T.emSensitivityMul(i);
    A = TfinalAgg(TfinalAgg.final_combo_index==comboID & abs(TfinalAgg.emSensitivityMul-emMul)<1e-9, :);
    if isempty(A); continue; end
    A = sortrows(A, {'power_mean_W'}, {'descend'});
    seaID = string(A.sea_state_id(1));
    isea = find(string(TseaAll.sea_state_id)==seaID, 1, 'first');
    icombo = find(TfinalCombos.final_combo_index==comboID, 1, 'first');
    icase = find(string(Tcases.caseID)==string(T.caseID(i)), 1, 'first');
    if isempty(isea) || isempty(icombo) || isempty(icase); continue; end
    % Reuse final seed 1 for a deterministic trace.
    iem = find(abs(cfg.emMultiplierGrid-emMul)<1e-9, 1, 'first');
    seed = make_wave_seed(cfg, 'final', icase, isea, 1, iem);
    tmpCombo = TfinalCombos(icombo,:);
    tmpJobs = build_final_jobs(cfg, tmpCombo, Tcases, TseaAll(isea,:), 1, emMul, Tscheduled, Tglobal);
    if isempty(tmpJobs); continue; end
    tmpJobs(1).wave_seed = seed;
    try
        [r, cand, sea, ~, ~, ~, tBase, yBase] = run_simulation_for_job(cfg, tmpJobs(1));
        q = r.q_m(:); t = r.t_s(:); qd = r.qdot_mps(:);
        base_y = interp1(tBase, yBase, t, 'linear', 'extrap');
        Rtrace = r.R_load_trace_Ohm(:);
        Pavail = r.Pavail_W(:);
        dec = max(1, round(cfg.traceDecimation));
        keep = 1:dec:numel(t);
        Tout = table(t(keep), base_y(keep), q(keep), qd(keep), Rtrace(keep), Pavail(keep), ...
            'VariableNames', {'t_s','base_y_m','q_m','qdot_mps','R_load_Ohm','Pavail_W'});
        safeName = sprintf('trace_%02d_combo%03d_%s_EM%.2f_%s_%s.csv', i, comboID, string(cand.caseID), emMul, string(sea.sea_state_id), string(tmpJobs(1).policyName));
        safeName = regexprep(safeName, '[^A-Za-z0-9_\.\-]', '_');
        writetable(Tout, fullfile(traceDir, safeName));
        row = struct(); row.trace_index = i; row.file = string(safeName); row.caseID = string(cand.caseID); row.policyName = string(tmpJobs(1).policyName); row.emSensitivityMul = emMul; row.sea_state_id = string(sea.sea_state_id); row.seed = seed; row.Pavail_mean_W = r.Pavail_mean_W; row.qpp_m = r.qPeakToPeak_m; row.accel_g = r.a_carriage_peak_mps2/9.81;
        traceRows{i} = row;
    catch ME
        warning('Trace save failed for combo %d: %s', comboID, ME.message);
    end
end
traceRows = traceRows(~cellfun(@isempty, traceRows));
if ~isempty(traceRows)
    writetable(struct2table(vertcat(traceRows{:})), fullfile(traceDir, 'trace_manifest.csv'));
end
end

%% =====================================================================
%% WAVE SYNTHESIS AND FIGURES
%% =====================================================================

function [t, y] = synthesize_base_motion_local(cfg, Hs, Tz, warmupTime_s, evalTime_s, dt_s, seed)
rng(double(seed), 'twister');
t = (-warmupTime_s : dt_s : evalTime_s).';
f = linspace(cfg.wave.fMin_Hz, cfg.wave.fMax_Hz, cfg.wave.nFreq).';
Tp = cfg.wave.Tp_over_Tz * Tz;
Seta = sea_spectrum_local(cfg, f, Hs, Tp);
Sbase = Seta * cfg.wave.baseMotionScale^2;
phase = 2*pi*rand(size(f));
df = mean(diff(f));
amp = sqrt(2*Sbase*df);
y = zeros(size(t));
chunk = 60;
for i0 = 1:chunk:numel(f)
    i1 = min(i0+chunk-1, numel(f));
    fc = f(i0:i1).'; ac = amp(i0:i1).'; pc = phase(i0:i1).';
    y = y + sum(ac .* cos(2*pi*fc.*t + pc), 2);
end
if cfg.wave.removeMean; y = y - mean(y, 'omitnan'); end
if cfg.wave.rescaleToHs
    sig = std(y(t>=0), 'omitnan');
    targetSig = sqrt(max(trapz(f, Sbase), 0));
    if sig > 0 && targetSig > 0; y = y * (targetSig/sig); end
end
end

function S = sea_spectrum_local(cfg, f, Hs, Tp)
f = f(:);
if cfg.wave.spectrumType == "jonswap"
    fp = 1/Tp; sigma = 0.07*ones(size(f)); sigma(f>fp)=0.09;
    alpha = 0.076*(Hs^2*fp^4)^0.22; g = 9.81;
    S = alpha*g^2*(2*pi)^(-4).*f.^(-5).*exp(-1.25*(fp./f).^4).*cfg.wave.gammaJonswap.^exp(-((f-fp).^2)./(2*sigma.^2*fp^2));
else
    fp = 1/Tp;
    S = (5/16)*Hs^2*fp^4 .* f.^(-5) .* exp(-5/4*(fp./f).^4);
end
S(~isfinite(S)) = 0; S(f<=0) = 0;
m0 = trapz(f,S);
if m0 > 0; S = S*((Hs/4)^2/m0); end
end

function make_summary_figures(cfg, Tglobal, TdynSummary, TfinalSummary, TfinalAgg)
figDir = fullfile(cfg.outputDir, 'figures'); ensure_folder(figDir);
try
    T = sortrows(TfinalSummary, {'controlled_weighted_power_W','weighted_power_W'}, {'descend','descend'});
    T = T(1:min(24,height(T)),:);
    f = figure('Visible','off','Color','w','Position',[80 80 1250 700]);
    bar(categorical(strcat(string(T.caseID),' | ',string(T.policyName),' | EM',string(T.emSensitivityMul))), T.weighted_power_W);
    hold on; yline(cfg.targetPower_W,'k--','10 W'); ylabel('weighted mean power [W]');
    title('Final all-state comparison'); grid on; xtickangle(45);
    exportgraphics(f, fullfile(figDir,'fig_01_final_weighted_power.png'), 'Resolution', cfg.figureDPI); close(f);
catch ME; warning('fig_01 failed: %s', ME.message); end
try
    f = figure('Visible','off','Color','w','Position',[80 80 1000 650]);
    scatter(TfinalSummary.max_required_package_m, TfinalSummary.weighted_power_W, 50, 'filled');
    hold on; yline(cfg.targetPower_W,'k--','10 W'); xline(1.8,'k:','1.8 m');
    xlabel('max required package [m]'); ylabel('weighted mean power [W]'); title('Power versus package demand'); grid on;
    exportgraphics(f, fullfile(figDir,'fig_02_power_vs_package.png'), 'Resolution', cfg.figureDPI); close(f);
catch ME; warning('fig_02 failed: %s', ME.message); end
try
    f = figure('Visible','off','Color','w','Position',[80 80 1000 650]);
    scatter(TfinalSummary.max_accel_g, TfinalSummary.weighted_power_W, 50, 'filled');
    hold on; xline(6,'k--','6 g'); yline(cfg.targetPower_W,'k--','10 W');
    xlabel('max peak acceleration [g]'); ylabel('weighted mean power [W]'); title('Power versus acceleration'); grid on;
    exportgraphics(f, fullfile(figDir,'fig_03_power_vs_acceleration.png'), 'Resolution', cfg.figureDPI); close(f);
catch ME; warning('fig_03 failed: %s', ME.message); end
try
    T = sortrows(TfinalSummary, {'weighted_power_W'}, {'descend'});
    T = T(1:min(10,height(T)),:);
    seaIDs = unique(string(TfinalAgg.sea_state_id), 'stable');
    M = NaN(height(T), numel(seaIDs)); labels = strings(height(T),1);
    for i=1:height(T)
        labels(i) = string(T.caseID(i)) + " | " + string(T.policyName(i)) + " | EM" + string(T.emSensitivityMul(i));
        for j=1:numel(seaIDs)
            idx = TfinalAgg.final_combo_index==T.final_combo_index(i) & abs(TfinalAgg.emSensitivityMul-T.emSensitivityMul(i))<1e-9 & string(TfinalAgg.sea_state_id)==seaIDs(j);
            if any(idx); M(i,j) = TfinalAgg.power_mean_W(find(idx,1,'first')); end
        end
    end
    f = figure('Visible','off','Color','w','Position',[80 80 1250 700]); imagesc(M); colorbar;
    set(gca,'XTick',1:numel(seaIDs),'XTickLabel',seaIDs,'YTick',1:numel(labels),'YTickLabel',labels);
    title('Per-state final mean power [W]'); xlabel('sea state'); ylabel('case | policy');
    exportgraphics(f, fullfile(figDir,'fig_04_per_state_power_heatmap.png'), 'Resolution', cfg.figureDPI); close(f);
catch ME; warning('fig_04 failed: %s', ME.message); end
if isempty(Tglobal) || isempty(TdynSummary); return; end
end

%% =====================================================================
%% AUDIT AND UTILITIES
%% =====================================================================

function write_status_audit(cfg, Ttune, Tdyn, Tfinal)
sets = {Ttune, Tdyn, Tfinal}; names = ["load_tune", "dynamic_screen", "final"];
rows = {};
idx = 0;
for i = 1:numel(sets)
    T = sets{i};
    if isempty(T); continue; end
    statuses = unique(string(T.status));
    for s = statuses.'
        idx = idx + 1;
        row = struct(); row.stage = names(i); row.status = s; row.count = sum(string(T.status)==s); rows{idx,1} = row; %#ok<AGROW>
    end
end
Taudit = struct2table(vertcat(rows{:}));
writetable(Taudit, fullfile(cfg.outputDir, 'status_audit.csv'));
if any(Taudit.status ~= "ok")
    warning('Some simulations did not return status ok. Check status_audit.csv before using the result as final.');
else
    fprintf('Status audit: all rows returned ok.\n');
end
end

function T = attach_stage_weights(T, Tsea)
if ismember('stage_weight', T.Properties.VariableNames) && all(isfinite(T.stage_weight)); return; end
T.stage_weight = zeros(height(T),1);
for i=1:height(T)
    idx = find(string(Tsea.sea_state_id)==string(T.sea_state_id(i)),1,'first');
    if isempty(idx); T.stage_weight(i)=NaN; else; T.stage_weight(i)=Tsea.stage_weight(idx); end
end
end

function w = normalize_weights(w)
w = double(w(:)); w(~isfinite(w)|w<0) = 0; s = sum(w);
if s <= 0; w = ones(size(w))./max(1,numel(w)); else; w = w./s; end
end
function v = weighted_sum(x,w); x=double(x(:)); w=normalize_weights(w(:)); x(~isfinite(x))=0; v=sum(x.*w); end
function v = mean_omitnan(x); x=x(isfinite(x)); if isempty(x); v=NaN; else; v=mean(x); end; end
function v = max_omitnan(x); x=x(isfinite(x)); if isempty(x); v=NaN; else; v=max(x); end; end
function v = min_omitnan(x); x=x(isfinite(x)); if isempty(x); v=NaN; else; v=min(x); end; end
function v = first_finite(x, fallback); x=x(isfinite(x)); if isempty(x); v=fallback; else; v=x(1); end; end
function val = getfield_default(s, name, defaultVal); if isfield(s,name); val=s.(name); else; val=defaultVal; end; end
function y = finite_or(x, fallback); if isfinite(x); y=x; else; y=fallback; end; end
function R = clamp_scalar(R, Rmin, Rmax); R = min(max(R,Rmin),Rmax); if ~isfinite(R) || R<=0; R=Rmax; end; end
function offsets = fold_offsets_to_period(offsets, period); offsets = mod(offsets+period/2, period)-period/2; offsets(abs(offsets+period/2)<1e-12)=period/2; end
function append_table_checkpoint(T,path); if exist(path,'file'); writetable(T,path,'WriteMode','append','WriteVariableNames',false); else; writetable(T,path); end; end
function ensure_folder(p); if ~exist(p,'dir'); mkdir(p); end; end
function assert_file_exists(p,msg); if ~exist(p,'file'); error('%s\nMissing path: %s', msg, p); end; end

function add_candidate_paths(scriptDir)
paths = candidate_worker_paths(scriptDir);
for i=1:numel(paths); if exist(paths{i},'dir'); addpath(paths{i},'-begin'); end; end
end
function paths = candidate_worker_paths(scriptDir)
paths = {scriptDir, fullfile(scriptDir,'simulator'), fullfile(scriptDir,'simulator','old_versions'), ...
    fullfile(scriptDir,'simulator','helpers'), fullfile(scriptDir,'..','results')};
end

function pdeFieldDir = resolve_pde_field_dir(scriptDir)
cands = {fullfile(scriptDir,'..','data','pde_fields')};
for i=1:numel(cands)
    if exist(fullfile(cands{i},'field_PDE_case_A_coil_window.csv'),'file') && exist(fullfile(cands{i},'field_PDE_case_A_coil_window.json'),'file')
        pdeFieldDir = cands{i}; return;
    end
end
error('Could not locate data/pde_fields field files.');
end

function runDir = find_latest_v7_run_folder(scriptDir)
roots = {fullfile(scriptDir,'..','results','07_B2_integrated_bumper_ocean')};
Dall = struct('folder',{},'name',{},'datenum',{});
for r=1:numel(roots)
    if ~exist(roots{r},'dir'); continue; end
    D = dir(fullfile(roots{r},'run_*')); D = D([D.isdir]);
    for i=1:numel(D)
        p = fullfile(D(i).folder,D(i).name);
        if exist(fullfile(p,'final_candidates.csv'),'file') && exist(fullfile(p,'sea_state_representatives.csv'),'file')
            Dall(end+1).folder = D(i).folder; %#ok<AGROW>
            Dall(end).name = D(i).name; Dall(end).datenum = D(i).datenum;
        end
    end
end
if isempty(Dall); error('Could not find complete v7 run folder. Set cfg.inputRunDir manually.'); end
[~,idx] = max([Dall.datenum]); runDir = fullfile(Dall(idx).folder,Dall(idx).name);
end

function write_json(path, s)
fid = fopen(path,'w'); if fid<0; warning('Could not write JSON %s', path); return; end
cleanup = onCleanup(@() fclose(fid)); %#ok<NASGU>
fwrite(fid, jsonencode(s,'PrettyPrint',true));
end
function s = make_jsonable_config(cfg); s = cfg; end
