function run_05_O2_feasibility_first_ocean()
%% run_05_O2_feasibility_first_ocean.m
% =====================================================================
% Feasibility-first ocean irregular-wave scaled-design sweep for Chapter 8.
%
% Purpose:
%   Searches the short-rod design space directly, keeps load resistance as a
%   hardware variable, and ranks candidates by power only after package and
%   stroke constraints have been checked in nonlinear time domain.
%
% Scope:
%   This is an imposed-base harvester model, not a full buoy hydrodynamic
%   model. By default it uses y_base(t)=eta(t), generated from the measured
%   Surtseyjardufl Hs/Tz distribution. The mapping can be replaced by a buoy
%   heave RAO when a validated buoy model is available.
%
% Workflow:
%   1) Read and condense measured Hs/Tz data into representative sea states.
%   2) Build a fixed-load design grid in the high-frequency, short-stroke
%      search region.
%   3) Apply a conservative linear prefilter to reduce runtime.
%   4) Run a quick nonlinear feasibility screen on operational sea states.
%   5) Rerun feasible or near-feasible candidates on all operational states.
%   6) Rerun finalists on all representative sea states and report both raw
%      power and cutout/lockout power.
%
% Default resume behaviour:
%   In the archived thesis configuration this script starts in final-only
%   resume mode and reads the saved screen output from
%   ../results/05_O2_feasibility_first_ocean/run_20260512_003516/ before
%   writing a new timestamped final-rerun folder. Set
%   cfg.execution.finalOnlyFromPreviousRun = false in default_config_ocean_v5
%   to rerun the full workflow from scratch.
%
% Output folder:
%   ../results/05_O2_feasibility_first_ocean/run_YYYYMMDD_HHMMSS/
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

cfg = default_config_ocean_v5(scriptDir);

if ~exist(cfg.paths.outputDir, 'dir'); mkdir(cfg.paths.outputDir); end
cfg.paths.runtimeLogPath       = fullfile(cfg.paths.outputDir, 'runtime_log.txt');
cfg.paths.quickScreenCsv       = fullfile(cfg.paths.outputDir, 'quick_screen_results_incremental.csv');
cfg.paths.operationalScreenCsv = fullfile(cfg.paths.outputDir, 'operational_screen_results_incremental.csv');
cfg.paths.finalRerunCsv        = fullfile(cfg.paths.outputDir, 'final_per_seastate_results_incremental.csv');
cfg.paths.extremeCheckCsv      = fullfile(cfg.paths.outputDir, 'extreme_check_results_incremental.csv');

% Optional resume mode: skip sea-state processing, prefilter, quick screen,
% and operational screen. The final rerun is built from the previous run's
% run_manifest.json, sea_state_representatives.csv, and
% operational_screen_summary.csv so the spectra/weights/seeds are kept
% consistent with the original run.
if cfg.execution.finalOnlyFromPreviousRun
    run_final_only_resume_ocean_v5(cfg, scriptStart, scriptDir);
    return;
end

assert_file_exists(fullfile(scriptDir, 'simulator', 'old_versions', 'simulate_scaled_harvester.m'), ...
    'simulate_scaled_harvester.m not found at simulator/old_versions/simulate_scaled_harvester.m.');
assert_file_exists(cfg.paths.waveNcPath, ...
    'Surtseyjardufl NetCDF file was not found. Update cfg.paths.waveNcPath.');
assert_file_exists(fullfile(cfg.paths.pdeFieldDir, 'field_PDE_case_A_coil_window.csv'), ...
    'PDE field CSV was not found. Update cfg.paths.pdeFieldDir.');
assert_file_exists(fullfile(cfg.paths.pdeFieldDir, 'field_PDE_case_A_coil_window.json'), ...
    'PDE field JSON was not found. Update cfg.paths.pdeFieldDir.');

emCalib = read_json_if_exists(cfg.paths.emCalibrationJson);
cvCalib = read_json_if_exists(cfg.paths.coupledSummaryJson);
cfg = inherit_validated_parameters(cfg, emCalib, cvCalib);

cfg = add_run_manifest_metadata(cfg);
write_run_manifest(cfg);

log_msg(cfg, '========== SCALED DESIGN OCEAN SWEEP v5 FEASIBLE START ==========', true);
print_header(cfg);

%% =================================================================== %%
%%   STAGE 0: SEA-STATE PROCESSING                                     %%
%% =================================================================== %%
log_msg(cfg, '========== STAGE 0: SEA-STATE PROCESSING ==========', true);
seaRaw = read_surtseyjardufl_nc(cfg);
write_table_out(cfg, seaRaw, 'sea_state_raw_qc_filtered.csv', "debug");

[seaBins, seaStates] = build_representative_sea_states(cfg, seaRaw);
seaStates = mark_operational_sea_states(cfg, seaStates);
operationalSeaStates = seaStates(seaStates.is_operational, :);
quickSeaStates = select_quick_sea_states(cfg, operationalSeaStates);

write_table_out(cfg, seaBins, 'sea_state_occurrence_bins.csv', "normal");
write_table_out(cfg, seaStates, 'sea_state_representatives.csv', "lean");
write_table_out(cfg, operationalSeaStates, 'sea_state_operational_subset.csv', "normal");
write_table_out(cfg, quickSeaStates, 'sea_state_quick_screen_subset.csv', "normal");

log_msg(cfg, sprintf('QC-filtered sea-state samples: %d', height(seaRaw)), true);
log_msg(cfg, sprintf('Representative sea states: %d', height(seaStates)), true);
log_msg(cfg, sprintf('Operational sea states: %d', height(operationalSeaStates)), true);
log_msg(cfg, sprintf('Quick-screen sea states: %d', height(quickSeaStates)), true);

%% =================================================================== %%
%%   STAGE 1: BUILD FIXED-LOAD DESIGN GRID + CONSERVATIVE PREFILTER     %%
%% =================================================================== %%
log_msg(cfg, '========== STAGE 1: FIXED-LOAD DESIGN GRID ==========', true);
Tgrid = build_fixed_load_candidate_grid(cfg);
write_table_out(cfg, Tgrid, 'fixed_load_design_grid_all.csv', "debug");
log_msg(cfg, sprintf('Full fixed-load grid rows: %d', height(Tgrid)), true);

prefilterTic = tic;
Tprefilter = run_linear_feasibility_prefilter(cfg, Tgrid, operationalSeaStates);
write_table_out(cfg, Tprefilter, 'linear_feasibility_prefilter_all.csv', "debug");
TquickCand = select_prefilter_candidates(cfg, Tprefilter);
write_table_out(cfg, TquickCand, 'quick_screen_candidates.csv', "normal");
log_msg(cfg, sprintf('Linear prefilter finished in %s.', format_duration(toc(prefilterTic))), true);
log_msg(cfg, sprintf('Candidates kept for quick nonlinear screen: %d', height(TquickCand)), true);

if cfg.execution.prebuildPdeCaches
    log_msg(cfg, 'Prebuilding PDE caches for kept coil counts...', true);
    prebuild_pde_caches_for_candidates(cfg, TquickCand);
end

%% =================================================================== %%
%%   STAGE 2: QUICK NONLINEAR FEASIBILITY SCREEN                        %%
%% =================================================================== %%
log_msg(cfg, '========== STAGE 2: QUICK NONLINEAR FEASIBILITY SCREEN ==========', true);
if cfg.output.saveIncrementalResults && isfile(cfg.paths.quickScreenCsv); delete(cfg.paths.quickScreenCsv); end
quickTic = tic;
Tquick = run_nonlinear_stage(cfg, TquickCand, quickSeaStates, "quick");
write_table_out(cfg, Tquick, 'quick_screen_results.csv', "normal");
TquickAgg = aggregate_ocean_results(cfg, Tquick, "quick");
write_table_out(cfg, TquickAgg, 'quick_screen_summary.csv', "lean");
log_msg(cfg, sprintf('Quick nonlinear screen finished in %s.', format_duration(toc(quickTic))), true);
log_msg(cfg, sprintf('Quick rows: %d, aggregate candidates: %d', height(Tquick), height(TquickAgg)), true);

ToperCand = select_operational_candidates(cfg, TquickAgg, TquickCand);
write_table_out(cfg, ToperCand, 'operational_screen_candidates.csv', "normal");
log_msg(cfg, sprintf('Candidates kept for operational screen: %d', height(ToperCand)), true);

%% =================================================================== %%
%%   STAGE 3: OPERATIONAL SEA-STATE NONLINEAR SCREEN                    %%
%% =================================================================== %%
log_msg(cfg, '========== STAGE 3: OPERATIONAL NONLINEAR SCREEN ==========', true);
if cfg.output.saveIncrementalResults && isfile(cfg.paths.operationalScreenCsv); delete(cfg.paths.operationalScreenCsv); end
operTic = tic;
Toper = run_nonlinear_stage(cfg, ToperCand, operationalSeaStates, "operational");
write_table_out(cfg, Toper, 'operational_screen_results.csv', "normal");
ToperAgg = aggregate_ocean_results(cfg, Toper, "operational");
write_table_out(cfg, ToperAgg, 'operational_screen_summary.csv', "lean");
log_msg(cfg, sprintf('Operational screen finished in %s.', format_duration(toc(operTic))), true);
log_msg(cfg, sprintf('Operational rows: %d, aggregate candidates: %d', height(Toper), height(ToperAgg)), true);

%% =================================================================== %%
%%   STAGE 4: FINAL ALL-REPRESENTATIVE-SEA-STATE RERUN                  %%
%% =================================================================== %%
if cfg.final.runFinalRerun
    log_msg(cfg, '========== STAGE 4: FINAL ALL-SEA-STATE RERUN ==========', true);
    if cfg.output.saveIncrementalResults && isfile(cfg.paths.finalRerunCsv); delete(cfg.paths.finalRerunCsv); end
    TfinalCand = select_final_candidates_v5(cfg, ToperAgg, ToperCand);
    write_table_out(cfg, TfinalCand, 'final_candidates.csv', "lean");
    log_msg(cfg, sprintf('Final rerun candidates: %d', height(TfinalCand)), true);

    finalTic = tic;
    Tfinal = run_nonlinear_stage(cfg, TfinalCand, seaStates, "final");
    write_table_out(cfg, Tfinal, 'final_per_seastate_results.csv', "lean");
    TfinalAgg = aggregate_ocean_results(cfg, Tfinal, "final");
    write_table_out(cfg, TfinalAgg, 'final_summary.csv', "lean");
    log_msg(cfg, sprintf('Final all-sea-state rerun finished in %s.', format_duration(toc(finalTic))), true);
else
    Tfinal = table(); %#ok<NASGU>
    TfinalAgg = table();
    TfinalCand = empty_candidate_table(); %#ok<NASGU>
    log_msg(cfg, 'Final rerun disabled by cfg.final.runFinalRerun = false.', true);
end

%% =================================================================== %%
%%   OPTIONAL EXTRA EXTREME CHECK                                       %%
%% =================================================================== %%
if cfg.extreme.runExtremeCheck && exist('TfinalAgg', 'var') && ~isempty(TfinalAgg)
    log_msg(cfg, '========== STAGE 5: OPTIONAL EXTREME CHECK ==========', true);
    if cfg.output.saveIncrementalResults && isfile(cfg.paths.extremeCheckCsv); delete(cfg.paths.extremeCheckCsv); end
    TextremeStates = build_extreme_sea_states(cfg);
    write_table_out(cfg, TextremeStates, 'extreme_check_sea_states.csv', "normal");
    TextremeCand = select_extreme_check_candidates(cfg, TfinalAgg, TfinalCand);
    write_table_out(cfg, TextremeCand, 'extreme_check_candidates.csv', "normal");
    extremeTic = tic;
    Textreme = run_nonlinear_stage(cfg, TextremeCand, TextremeStates, "extreme");
    write_table_out(cfg, Textreme, 'extreme_check_results.csv', "normal");
    TextremeAgg = aggregate_ocean_results(cfg, Textreme, "extreme");
    write_table_out(cfg, TextremeAgg, 'extreme_check_summary.csv', "lean");
    log_msg(cfg, sprintf('Extreme check finished in %s.', format_duration(toc(extremeTic))), true);
else
    Textreme = table(); %#ok<NASGU>
    TextremeAgg = table(); %#ok<NASGU>
end

%% =================================================================== %%
%%   FINAL SUMMARY                                                      %%
%% =================================================================== %%
summary = struct();
summary.total_runtime_s = toc(scriptStart);
summary.total_runtime_text = format_duration(summary.total_runtime_s);
summary.output_folder = cfg.paths.outputDir;
summary.n_sea_samples = height(seaRaw);
summary.n_sea_bins = height(seaBins);
summary.n_representative_sea_states = height(seaStates);
summary.n_operational_sea_states = height(operationalSeaStates);
summary.n_fixed_load_grid_rows = height(Tgrid);
summary.n_prefilter_rows = height(Tprefilter);
summary.n_quick_candidates = height(TquickCand);
summary.n_operational_candidates = height(ToperCand);
summary.n_quick_rows = height(Tquick);
summary.n_operational_rows = height(Toper);
if exist('TfinalAgg', 'var') && ~isempty(TfinalAgg)
    summary.n_final_candidates = height(TfinalAgg);
    summary.best_final_candidate = char(TfinalAgg.candidateID(1));
    summary.best_final_power_with_cutout_W = TfinalAgg.ocean_weighted_power_with_cutout_W(1);
    summary.best_final_raw_weighted_power_W = TfinalAgg.ocean_weighted_power_W(1);
    summary.best_final_min_rod_margin_m = TfinalAgg.min_rod_margin_m(1);
end
write_text_file(fullfile(cfg.paths.outputDir, 'run_summary.json'), ...
    jsonencode(summary, 'PrettyPrint', true));

log_msg(cfg, '========== SCALED DESIGN OCEAN SWEEP v5 FEASIBLE FINISHED ==========', true);
log_msg(cfg, sprintf('Total runtime: %s', summary.total_runtime_text), true);
log_msg(cfg, sprintf('Output folder: %s', cfg.paths.outputDir), true);
end


%% ===================================================================== %%
%%                    v5 FEASIBILITY-FIRST HELPERS                       %%
%% ===================================================================== %%
function repT = mark_operational_sea_states(cfg, repT)
repT.is_operational = repT.Hs_m <= cfg.sea.operationalMaxHs_m;
if sum(repT.is_operational) < cfg.sea.minOperationalStates
    [~, ord] = sort(repT.Hs_m, 'ascend');
    repT.is_operational(:) = false;
    repT.is_operational(ord(1:min(cfg.sea.minOperationalStates, height(repT)))) = true;
end
repT.usage_class = strings(height(repT),1);
repT.usage_class(repT.is_operational) = "operational";
repT.usage_class(~repT.is_operational) = "stress_report_only";
repT.operational_weight = zeros(height(repT),1);
w = repT.rep_weight .* double(repT.is_operational);
if sum(w) > 0
    repT.operational_weight = w ./ sum(w);
end
end

function TquickSea = select_quick_sea_states(cfg, operationalSeaStates)
T = sortrows(operationalSeaStates, {'Hs_m','Tz_s'}, {'ascend','ascend'});
if isempty(T)
    TquickSea = operationalSeaStates;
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
TquickSea = T(idx, :);
TquickSea.rep_weight = TquickSea.rep_weight ./ sum(TquickSea.rep_weight);
end

function Tcand = build_fixed_load_candidate_grid(cfg)
rows = {};
idx = 0;
for iC = 1:numel(cfg.sweep.nCoilsGrid)
    for iM = 1:numel(cfg.sweep.massGrid_kg)
        for iF = 1:numel(cfg.sweep.fnGrid_Hz)
            for iS = 1:numel(cfg.scenarios)
                for iR = 1:numel(cfg.sweep.RloadGrid_Ohm)
                    idx = idx + 1;
                    sc = cfg.scenarios(iS);
                    nCoils = cfg.sweep.nCoilsGrid(iC);
                    mass_kg = cfg.sweep.massGrid_kg(iM);
                    fn_Hz = cfg.sweep.fnGrid_Hz(iF);
                    Rload = cfg.sweep.RloadGrid_Ohm(iR);
                    row = struct();
                    row.candidateID = string(sprintf('GRID%04d', idx));
                    row.source = "fixed_load_grid";
                    row.scenario = string(sc.name);
                    row.nCoils = double(nCoils);
                    row.mass_kg = double(mass_kg);
                    row.fn_target_Hz = double(fn_Hz);
                    row.carriageLength_m = carriage_length_from_ncoils(cfg, nCoils);
                    row.FcMul = double(sc.FcMul);
                    row.emMul = double(sc.emMul);
                    row.c_visc_Ns_per_m = cfg.validated.c_visc_Ns_per_m;
                    row.Fc_N = cfg.validated.Fc_N * row.FcMul;
                    row.R_load_hint_Ohm = double(Rload);
                    row.screen_power_est_W = NaN;
                    row.screen_stroke_util_est = NaN;
                    row.screen_rod_margin_est_m = NaN;
                    row.screen_Lrod_required_est_m = NaN;
                    row.screen_availableStroke_est_m = cfg.limits.packagingLimit_m - row.carriageLength_m - 2*cfg.design.endMargin_m;
                    row.screen_shortlist_class = "full_grid";
                    rows{end+1,1} = row; %#ok<AGROW>
                end
            end
        end
    end
end
Tcand = struct2table(vertcat(rows{:}));
Tcand = dedupe_candidate_table(Tcand);
Tcand.candidateID = string(arrayfun(@(i) sprintf('OC%04d', i), (1:height(Tcand)).', 'UniformOutput', false));
end

function T = run_linear_feasibility_prefilter(cfg, Tgrid, seaStates)
if ~cfg.prefilter.enable
    T = Tgrid;
    T.prefilter_power_est_W = NaN(height(T),1);
    T.prefilter_Lrod_required_est_m = NaN(height(T),1);
    T.prefilter_rod_margin_est_m = NaN(height(T),1);
    T.prefilter_score = zeros(height(T),1);
    return;
end
seaSpec = precompute_sea_state_spectra(cfg, seaStates);
rows = cell(height(Tgrid), 1);
for i = 1:height(Tgrid)
    cand = table2struct(Tgrid(i,:));
    rows{i} = linear_prefilter_one_candidate(cfg, seaStates, seaSpec, cand, i, height(Tgrid));
end
T = struct2table(vertcat(rows{:}));
T = sortrows(T, {'prefilter_score','prefilter_power_est_W'}, {'descend','descend'});
end

function row = linear_prefilter_one_candidate(cfg, seaStates, seaSpec, cand, idx, nTot)
w = seaSpec.w;
f = seaSpec.f;
nCoils = cand.nCoils;
mass_kg = cand.mass_kg;
fn_Hz = cand.fn_target_Hz;
Rload = cand.R_load_hint_Ohm;
carriageLength_m = cand.carriageLength_m;
availableStroke_m = cfg.limits.packagingLimit_m - carriageLength_m - 2*cfg.design.endMargin_m;
k = mass_kg * (2*pi*fn_Hz)^2;

% Conservative crude EM approximation. The damping is intentionally reduced
% and the q_rms-to-q_peak-to-peak multiplier is intentionally high so this
% prefilter is less likely to pass long-stroke candidates as feasible.
nScale = double(nCoils) / cfg.design.prototypeNCoils;
Kemf = cfg.prefilter.Kemf_ref_3coil_Vs_per_m * nScale * cand.emMul;
Rcoil_eff = cfg.validated.Rcoil_per_branch_Ohm / max(nScale, eps);
Rseries = Rload + cfg.validated.Rshunt_Ohm + cfg.validated.RleadContact_Ohm + Rcoil_eff;
c_em_total = cfg.prefilter.emDampingSafetyFactor * (Kemf^2 / max(Rseries, 1e-9));
load_fraction = Rload / max(Rseries, 1e-9);
c_em_load = c_em_total * load_fraction;

Psum = 0;
qppMax = 0;
for iSea = 1:height(seaStates)
    Tz = seaStates.Tz_s(iSea);
    Sbase = seaSpec.Sbase(:, iSea);
    c0 = cfg.validated.c_visc_Ns_per_m + c_em_total;
    Hq0 = (mass_kg .* w.^2) ./ (k - mass_kg.*w.^2 + 1i*c0.*w);
    qRms0 = sqrt(max(trapz(f, abs(Hq0).^2 .* Sbase), 0));
    qpp0 = cfg.prefilter.qpp_from_qrms_factor * qRms0;
    Xamp = max(0.5*qpp0, 1e-4);
    omegaRef = 2*pi / max(Tz, 1e-6);
    cCoul = 4 * cand.Fc_N / (pi * omegaRef * Xamp);

    c = cfg.validated.c_visc_Ns_per_m + c_em_total + cCoul;
    Hq = (mass_kg .* w.^2) ./ (k - mass_kg.*w.^2 + 1i*c.*w);
    vRms = sqrt(max(trapz(f, (w.^2) .* abs(Hq).^2 .* Sbase), 0));
    qRms = sqrt(max(trapz(f, abs(Hq).^2 .* Sbase), 0));
    qpp = cfg.prefilter.qpp_from_qrms_factor * qRms;
    P = c_em_load * vRms^2;
    Psum = Psum + seaStates.rep_weight(iSea) * P;
    qppMax = max(qppMax, qpp);
end

Lrod_required = carriageLength_m + qppMax + 2*cfg.design.endMargin_m;
rod_margin = cfg.limits.packagingLimit_m - Lrod_required;
violation = max(0, -rod_margin);
score = Psum / (1 + (violation / 0.25)^2);
if rod_margin >= 0
    score = score + 0.25 * Psum;
end

row = cand;
row.prefilter_index = idx;
row.prefilter_nTotal = nTot;
row.prefilter_power_est_W = Psum;
row.prefilter_max_qpp_est_m = qppMax;
row.prefilter_Lrod_required_est_m = Lrod_required;
row.prefilter_rod_margin_est_m = rod_margin;
row.prefilter_stroke_util_est = qppMax / max(availableStroke_m, eps);
row.prefilter_score = score;
row.screen_power_est_W = Psum;
row.screen_stroke_util_est = row.prefilter_stroke_util_est;
row.screen_rod_margin_est_m = rod_margin;
row.screen_Lrod_required_est_m = Lrod_required;
row.screen_availableStroke_est_m = availableStroke_m;
if rod_margin >= 0
    row.screen_shortlist_class = "prefilter_feasible";
elseif rod_margin >= cfg.prefilter.nearRodMargin_m
    row.screen_shortlist_class = "prefilter_near";
else
    row.screen_shortlist_class = "prefilter_exploratory";
end
end

function Tkeep = select_prefilter_candidates(cfg, Tprefilter)
if isempty(Tprefilter)
    Tkeep = empty_candidate_table(); return;
end
rows = {};

Tf = sortrows(Tprefilter(Tprefilter.prefilter_rod_margin_est_m >= 0, :), ...
    'prefilter_power_est_W', 'descend');
for i = 1:min(cfg.prefilter.keepFeasibleTopN, height(Tf))
    rows{end+1,1} = Tf(i,:); %#ok<AGROW>
end

Tn = Tprefilter(Tprefilter.prefilter_rod_margin_est_m < 0 & ...
    Tprefilter.prefilter_rod_margin_est_m >= cfg.prefilter.nearRodMargin_m, :);
Tn = sortrows(Tn, 'prefilter_score', 'descend');
for i = 1:min(cfg.prefilter.keepNearTopN, height(Tn))
    rows{end+1,1} = Tn(i,:); %#ok<AGROW>
end

Tu = sortrows(Tprefilter, 'prefilter_power_est_W', 'descend');
for i = 1:min(cfg.prefilter.keepExploratoryTopN, height(Tu))
    rows{end+1,1} = Tu(i,:); %#ok<AGROW>
end

if isempty(rows)
    Tkeep = Tprefilter(1:min(cfg.prefilter.maxCandidates, height(Tprefilter)), :);
else
    Tkeep = vertcat(rows{:});
    Tkeep = dedupe_candidate_table(Tkeep);
    if height(Tkeep) > cfg.prefilter.maxCandidates
        Tkeep = sortrows(Tkeep, 'prefilter_score', 'descend');
        Tkeep = Tkeep(1:cfg.prefilter.maxCandidates, :);
    end
end
Tkeep.candidateID = string(arrayfun(@(i) sprintf('OC%04d', i), (1:height(Tkeep)).', 'UniformOutput', false));
end

function ToperCand = select_operational_candidates(cfg, TquickAgg, TquickCand)
if isempty(TquickAgg)
    ToperCand = empty_candidate_table(); return;
end
rows = {};
Tf = TquickAgg(~TquickAgg.any_stroke_violation & ~TquickAgg.any_current_violation & TquickAgg.min_rod_margin_m >= 0, :);
Tf = sortrows(Tf, {'ocean_weighted_power_with_cutout_W','ocean_weighted_power_W'}, {'descend','descend'});
for i = 1:min(cfg.quick.keepFeasibleTopN, height(Tf))
    rows{end+1,1} = Tf(i,:); %#ok<AGROW>
end

Tn = TquickAgg(TquickAgg.min_rod_margin_m >= cfg.quick.nearRodMargin_m & ...
    (TquickAgg.any_stroke_violation | TquickAgg.any_current_violation), :);
Tn = sortrows(Tn, {'ocean_weighted_power_with_cutout_W','ocean_weighted_power_W'}, {'descend','descend'});
for i = 1:min(cfg.quick.keepNearTopN, height(Tn))
    rows{end+1,1} = Tn(i,:); %#ok<AGROW>
end

if isempty(rows)
    Tsel = TquickAgg(1:min(cfg.quick.keepFeasibleTopN, height(TquickAgg)), :);
else
    Tsel = vertcat(rows{:});
end
ids = unique(Tsel.candidateID, 'stable');
ToperCand = candidate_rows_by_id(TquickCand, ids);
end

function TfinalCand = select_final_candidates_v5(cfg, ToperAgg, ToperCand)
% Select final-rerun candidates without losing useful high-power near-misses.
%
% Strict candidates are ranked by cutout-weighted power and must fit inside
% the 1.8 m package. Relaxed candidates are allowed up to about
% cfg.final.relaxedPackageLimit_m (+ tolerance) total required package length.
% This is intentionally not the same as calling them feasible; it simply keeps
% them in the final rerun so the thesis can compare strict 1.8 m designs with
% promising ~2.4--2.5 m designs.
if isempty(ToperAgg)
    TfinalCand = empty_candidate_table(); return;
end

T = ToperAgg;
if ~ismember('requiredPackage_m', T.Properties.VariableNames)
    T.requiredPackage_m = cfg.limits.packagingLimit_m - T.min_rod_margin_m;
end

relaxedLimit = cfg.final.relaxedPackageLimit_m;
if isfield(cfg.final, 'relaxedPackageTolerance_m')
    relaxedLimit = relaxedLimit + cfg.final.relaxedPackageTolerance_m;
end

currentOK = ~T.any_current_violation;
strictMask = ~T.any_stroke_violation & currentOK & T.min_rod_margin_m >= 0;
relaxedMask = currentOK & T.requiredPackage_m <= relaxedLimit;

rows = {};

% 1) Strictly feasible 1.8 m candidates.
Tf = sortrows(T(strictMask, :), ...
    {'ocean_weighted_power_with_cutout_W','ocean_weighted_power_W'}, ...
    {'descend','descend'});
for i = 1:min(cfg.final.keepStrictFeasibleTopN, height(Tf))
    rows{end+1,1} = add_final_selection_class(Tf(i,:), "strict_1p8m_feasible"); %#ok<AGROW>
end

% 2) Relaxed package candidates ranked by usable/cutout power.
Tc = T(relaxedMask & ~strictMask, :);
Tc = sortrows(Tc, {'ocean_weighted_power_with_cutout_W','ocean_weighted_power_W'}, ...
    {'descend','descend'});
for i = 1:min(cfg.final.keepRelaxedCutoutTopN, height(Tc))
    rows{end+1,1} = add_final_selection_class(Tc(i,:), "relaxed_cutout_ranked"); %#ok<AGROW>
end

% 3) Relaxed package candidates ranked by raw power, so strong near-misses
% like OC0081 are carried into the final rerun even if cutout power is lower.
Tr = T(relaxedMask, :);
Tr = sortrows(Tr, {'ocean_weighted_power_W','ocean_weighted_power_with_cutout_W'}, ...
    {'descend','descend'});
for i = 1:min(cfg.final.keepRelaxedRawTopN, height(Tr))
    rows{end+1,1} = add_final_selection_class(Tr(i,:), "relaxed_high_raw_power"); %#ok<AGROW>
end

% Fallback: if there are too few relaxed candidates, fill by raw power from
% everything available so the final rerun still runs something useful.
if isempty(rows)
    Tall = sortrows(T, {'ocean_weighted_power_W','ocean_weighted_power_with_cutout_W'}, ...
        {'descend','descend'});
    for i = 1:min(cfg.final.nTopCandidates, height(Tall))
        rows{end+1,1} = add_final_selection_class(Tall(i,:), "fallback_raw_power"); %#ok<AGROW>
    end
end

Tsel = vertcat(rows{:});
[~, ia] = unique(Tsel.candidateID, 'stable');
Tsel = Tsel(ia, :);

% Prefer a balanced list, but cap total runtime.
if height(Tsel) > cfg.final.nTopCandidates
    % Keep rows already ordered by class/ranking above.
    Tsel = Tsel(1:cfg.final.nTopCandidates, :);
end

ids = Tsel.candidateID;
TfinalCand = candidate_rows_by_id(ToperCand, ids);

% Preserve final selection metadata in final_candidates.csv.
if ~isempty(TfinalCand)
    [tf, loc] = ismember(TfinalCand.candidateID, Tsel.candidateID);
    TfinalCand.requiredPackage_m = NaN(height(TfinalCand),1);
    TfinalCand.operational_power_W = NaN(height(TfinalCand),1);
    TfinalCand.operational_power_with_cutout_W = NaN(height(TfinalCand),1);
    TfinalCand.final_selection_class = strings(height(TfinalCand),1);
    TfinalCand.final_relaxed_limit_m = repmat(relaxedLimit, height(TfinalCand), 1);
    for i = 1:height(TfinalCand)
        if tf(i)
            j = loc(i);
            TfinalCand.requiredPackage_m(i) = Tsel.requiredPackage_m(j);
            TfinalCand.operational_power_W(i) = Tsel.ocean_weighted_power_W(j);
            TfinalCand.operational_power_with_cutout_W(i) = Tsel.ocean_weighted_power_with_cutout_W(j);
            TfinalCand.final_selection_class(i) = Tsel.final_selection_class(j);
        end
    end
end
end

function Trow = add_final_selection_class(Trow, className)
Trow.final_selection_class = repmat(string(className), height(Trow), 1);
end

function Tout = candidate_rows_by_id(Tcand, ids)
if isempty(Tcand) || isempty(ids)
    Tout = empty_candidate_table(); return;
end
mask = ismember(Tcand.candidateID, ids);
Tout = Tcand(mask, :);
[~, loc] = ismember(ids, Tout.candidateID);
loc = loc(loc > 0);
Tout = Tout(loc, :);
end


%% ===================================================================== %%
%%                         FINAL-ONLY RESUME MODE                        %%
%% ===================================================================== %%
function run_final_only_resume_ocean_v5(cfgBootstrap, scriptStart, scriptDir)
prevDir = strtrim(char(string(cfgBootstrap.paths.resumeFromOutputDir)));
if isempty(prevDir)
    error(['cfg.execution.finalOnlyFromPreviousRun is true, but ', ...
        'cfg.paths.resumeFromOutputDir is empty. Set it to the previous ', ...
        'run_YYYYMMDD_HHMMSS output folder.']);
end
if ~isfolder(prevDir)
    error('Resume folder does not exist: %s', prevDir);
end

manifestPath = fullfile(prevDir, 'run_manifest.json');
seaStatesPath = fullfile(prevDir, 'sea_state_representatives.csv');
operAggPath = fullfile(prevDir, 'operational_screen_summary.csv');
assert_file_exists(manifestPath, 'Missing previous run_manifest.json for final-only resume.');
assert_file_exists(seaStatesPath, 'Missing previous sea_state_representatives.csv for final-only resume.');
assert_file_exists(operAggPath, 'Missing previous operational_screen_summary.csv for final-only resume.');
assert_file_exists(fullfile(scriptDir, 'simulator', 'old_versions', 'simulate_scaled_harvester.m'), ...
    'simulate_scaled_harvester.m not found at simulator/old_versions/simulate_scaled_harvester.m.');

cfgPrev = read_json_if_exists(manifestPath);
if isempty(fieldnames(cfgPrev))
    error('Could not read previous run manifest: %s', manifestPath);
end

cfg = cfgPrev;
% Use the previous run settings for spectra, sea-state weights, seeds, loads,
% model settings, and final-stage simulation length. Only output/logging paths
% and the new relaxed final-selection policy are intentionally updated.
cfg.paths.scriptDir = scriptDir;
cfg.paths.outputBaseDir = cfgBootstrap.paths.outputBaseDir;
cfg.paths.outputDir = cfgBootstrap.paths.outputDir;
cfg.paths.runtimeLogPath = fullfile(cfg.paths.outputDir, 'runtime_log.txt');
cfg.paths.quickScreenCsv = fullfile(cfg.paths.outputDir, 'quick_screen_results_incremental.csv');
cfg.paths.operationalScreenCsv = fullfile(cfg.paths.outputDir, 'operational_screen_results_incremental.csv');
cfg.paths.finalRerunCsv = fullfile(cfg.paths.outputDir, 'final_per_seastate_results_incremental.csv');
cfg.paths.extremeCheckCsv = fullfile(cfg.paths.outputDir, 'extreme_check_results_incremental.csv');
cfg.paths.resumeFromOutputDir = prevDir;

% If the previous manifest points to moved/missing local paths, fall back to
% the current script folder defaults for files required by simulate_scaled_harvester.
if ~isfield(cfg.paths, 'pdeFieldDir') || ~isfolder(char(string(cfg.paths.pdeFieldDir)))
    cfg.paths.pdeFieldDir = cfgBootstrap.paths.pdeFieldDir;
end
if ~isfield(cfg.paths, 'pdeCacheFolder') || isempty(cfg.paths.pdeCacheFolder)
    cfg.paths.pdeCacheFolder = cfgBootstrap.paths.pdeCacheFolder;
end

% Preserve previous final-stage numerical settings, but enable final rerun.
cfg.final.runFinalRerun = true;
% Override only the final-candidate selection policy with the updated
% relaxed policy. Numerical final-stage settings such as dt/eval time/nSeeds
% are preserved from the previous manifest.
cfg.final.nTopCandidates = cfgBootstrap.final.nTopCandidates;
cfg.final.keepStrictFeasibleTopN = cfgBootstrap.final.keepStrictFeasibleTopN;
cfg.final.keepRelaxedCutoutTopN = cfgBootstrap.final.keepRelaxedCutoutTopN;
cfg.final.keepRelaxedRawTopN = cfgBootstrap.final.keepRelaxedRawTopN;
cfg.final.relaxedPackageLimit_m = cfgBootstrap.final.relaxedPackageLimit_m;
cfg.final.relaxedPackageTolerance_m = cfgBootstrap.final.relaxedPackageTolerance_m;

% The previous output mode may be lean. Keep this run lean too, but ensure the
% actual final candidate list is written explicitly below.
if ~isfield(cfg, 'output'); cfg.output = cfgBootstrap.output; end
if ~isfield(cfg.output, 'mode'); cfg.output.mode = "lean"; end
if ~isfield(cfg.output, 'saveIncrementalResults'); cfg.output.saveIncrementalResults = false; end
if ~isfield(cfg, 'execution'); cfg.execution = cfgBootstrap.execution; end
cfg.execution.finalOnlyFromPreviousRun = true;
if ~isfield(cfg.execution, 'prebuildPdeCaches'); cfg.execution.prebuildPdeCaches = cfgBootstrap.execution.prebuildPdeCaches; end
if ~isfield(cfg.execution, 'useParallel'); cfg.execution.useParallel = cfgBootstrap.execution.useParallel; end
if ~isfield(cfg.execution, 'numWorkers'); cfg.execution.numWorkers = cfgBootstrap.execution.numWorkers; end

if ~exist(cfg.paths.outputDir, 'dir'); mkdir(cfg.paths.outputDir); end
cfg = add_run_manifest_metadata(cfg);
cfg.run.resumeMode = 'final_only_from_previous_operational_summary';
cfg.run.resumeSourceOutputDir = prevDir;
cfg.run.resumeSourceManifest = manifestPath;
cfg.run.finalSelectionPolicy = sprintf(['strict 1.8 m candidates plus relaxed ', ...
    'candidates with required package <= %.2f m (+ %.2f m tolerance), ranked ', ...
    'by both cutout-weighted and raw operational power'], ...
    cfg.final.relaxedPackageLimit_m, cfg.final.relaxedPackageTolerance_m);
write_run_manifest(cfg);

log_msg(cfg, '========== SCALED DESIGN OCEAN SWEEP v5 FINAL-ONLY RESUME START ==========', true);
print_header(cfg);
log_msg(cfg, sprintf('Resume source: %s', prevDir), true);

seaStates = readtable(seaStatesPath, 'TextType', 'string');
ToperAgg = readtable(operAggPath, 'TextType', 'string');
ToperCand = candidate_table_from_aggregate_summary(cfg, ToperAgg);

copy_resume_file_if_present(prevDir, cfg.paths.outputDir, 'run_manifest.json');
copy_resume_file_if_present(prevDir, cfg.paths.outputDir, 'sea_state_representatives.csv');
copy_resume_file_if_present(prevDir, cfg.paths.outputDir, 'operational_screen_summary.csv');
write_text_file(fullfile(cfg.paths.outputDir, 'resume_source.txt'), ...
    sprintf('Final-only resume source:\n%s\n', prevDir));

TfinalCand = select_final_candidates_v5(cfg, ToperAgg, ToperCand);
writetable(TfinalCand, fullfile(cfg.paths.outputDir, 'final_candidates.csv'));
log_msg(cfg, sprintf('Final-only candidates selected: %d', height(TfinalCand)), true);
if ~isempty(TfinalCand)
    log_msg(cfg, sprintf('Relaxed package limit used for selection: %.2f m + %.2f m tolerance', ...
        cfg.final.relaxedPackageLimit_m, cfg.final.relaxedPackageTolerance_m), true);
end

if cfg.execution.prebuildPdeCaches
    log_msg(cfg, 'Prebuilding PDE caches for final-only candidates...', true);
    prebuild_pde_caches_for_candidates(cfg, TfinalCand);
end

if isempty(TfinalCand)
    error('No final candidates were selected from the previous operational summary.');
end

finalTic = tic;
Tfinal = run_nonlinear_stage(cfg, TfinalCand, seaStates, "final");
writetable(Tfinal, fullfile(cfg.paths.outputDir, 'final_per_seastate_results.csv'));
TfinalAgg = aggregate_ocean_results(cfg, Tfinal, "final");
writetable(TfinalAgg, fullfile(cfg.paths.outputDir, 'final_summary.csv'));
log_msg(cfg, sprintf('Final-only all-sea-state rerun finished in %s.', format_duration(toc(finalTic))), true);

summary = struct();
summary.total_runtime_s = toc(scriptStart);
summary.total_runtime_text = format_duration(summary.total_runtime_s);
summary.output_folder = cfg.paths.outputDir;
summary.resume_source = prevDir;
summary.n_representative_sea_states = height(seaStates);
summary.n_operational_summary_candidates_loaded = height(ToperAgg);
summary.n_final_candidates = height(TfinalCand);
if ~isempty(TfinalAgg)
    summary.best_final_candidate = char(TfinalAgg.candidateID(1));
    summary.best_final_power_with_cutout_W = TfinalAgg.ocean_weighted_power_with_cutout_W(1);
    summary.best_final_raw_weighted_power_W = TfinalAgg.ocean_weighted_power_W(1);
    summary.best_final_min_rod_margin_m = TfinalAgg.min_rod_margin_m(1);
end
write_text_file(fullfile(cfg.paths.outputDir, 'run_summary.json'), ...
    jsonencode(summary, 'PrettyPrint', true));

log_msg(cfg, '========== SCALED DESIGN OCEAN SWEEP v5 FINAL-ONLY RESUME FINISHED ==========', true);
log_msg(cfg, sprintf('Total runtime: %s', summary.total_runtime_text), true);
log_msg(cfg, sprintf('Output folder: %s', cfg.paths.outputDir), true);
end

function Tcand = candidate_table_from_aggregate_summary(cfg, Tagg)
if isempty(Tagg)
    Tcand = empty_candidate_table(); return;
end
rows = cell(height(Tagg), 1);
for i = 1:height(Tagg)
    Trow = Tagg(i,:);
    row = struct();
    row.candidateID = string(Trow.candidateID);
    row.source = get_table_string(Trow, 'source', 'resume_operational_summary');
    row.scenario = get_table_string(Trow, 'scenario', 'resume');
    row.nCoils = get_table_double(Trow, 'nCoils', 3);
    row.mass_kg = get_table_double(Trow, 'mass_kg', 40);
    row.fn_target_Hz = get_table_double(Trow, 'fn_target_Hz', 0.5);
    row.carriageLength_m = get_table_double(Trow, 'carriageLength_m', carriage_length_from_ncoils(cfg, row.nCoils));
    row.FcMul = get_table_double(Trow, 'FcMul', 1.0);
    row.emMul = get_table_double(Trow, 'emMul', 1.0);
    row.c_visc_Ns_per_m = cfg.validated.c_visc_Ns_per_m;
    row.Fc_N = cfg.validated.Fc_N * row.FcMul;
    row.R_load_hint_Ohm = get_table_double(Trow, 'R_load_hint_Ohm', 20);
    row.screen_power_est_W = get_table_double(Trow, 'ocean_weighted_power_W', NaN);
    row.screen_stroke_util_est = get_table_double(Trow, 'max_stroke_utilisation', NaN);
    row.screen_rod_margin_est_m = get_table_double(Trow, 'min_rod_margin_m', NaN);
    if isfinite(row.screen_rod_margin_est_m)
        row.screen_Lrod_required_est_m = cfg.limits.packagingLimit_m - row.screen_rod_margin_est_m;
    else
        row.screen_Lrod_required_est_m = NaN;
    end
    row.screen_availableStroke_est_m = cfg.limits.packagingLimit_m - row.carriageLength_m - 2*cfg.design.endMargin_m;
    row.screen_shortlist_class = "resume_operational_summary";
    rows{i} = row;
end
Tcand = struct2table(vertcat(rows{:}));
end



%% ===================================================================== %%
%%                              CONFIG                                   %%
%% ===================================================================== %%
function cfg = default_config_ocean_v5(scriptDir)
cfg = struct();

cfg.paths.scriptDir = scriptDir;
cfg.paths.outputBaseDir = fullfile(scriptDir, '..', 'results', '05_O2_feasibility_first_ocean');
cfg.paths.outputDir = fullfile(cfg.paths.outputBaseDir, ['run_' datestr(now, 'yyyymmdd_HHMMSS')]);
cfg.paths.waveNcPath = fullfile(scriptDir, '..', 'data', 'sea_state', 'AR_TS_MO_Surtseyjardufl.nc');
cfg.paths.emCalibrationJson = fullfile(scriptDir, '..', 'results', '00_model_calibration', '01_em_replay', 'em_replay_calibration.json');
cfg.paths.coupledSummaryJson = fullfile(scriptDir, '..', 'results', '00_model_calibration', '02_coupled_validation_final_cycle_resolved', 'coupled_validation_summary.json');
cfg.paths.pdeFieldDir = fullfile(scriptDir, '..', 'data', 'pde_fields');
cfg.paths.pdeCacheFolder = fullfile(cfg.paths.outputDir, 'pde_cache');
cfg.paths.priorExtractDir = fullfile(cfg.paths.outputDir, '_prior_sweep_extracts');
cfg.paths.resumeFromOutputDir = fullfile(cfg.paths.outputBaseDir, 'run_20260512_003516');  % previous completed v5 screen run

% Sea-state QC and binning.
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

% Operational/stress split. Operational states are used for design ranking.
% Higher-energy representative states are reported as stress/survival demand,
% not as a requirement that the free carriage motion must always fit inside
% the 1.8 m package without a stop, brake, or lockout strategy.
cfg.sea.operationalMaxHs_m = 4.0;
cfg.sea.minOperationalStates = 4;
cfg.sea.quickScreenStates = 3;

% Wave synthesis. The NetCDF file contains Hs/Tz statistics, not raw heave.
% The default remains the intentionally conservative wave-follower assumption.
cfg.wave.spectrumType = "bretschneider";   % "bretschneider" or "jonswap"
cfg.wave.gammaJonswap = 3.3;
cfg.wave.Tp_over_Tz = 1.286;
cfg.wave.fMin_Hz = 0.025;
cfg.wave.fMax_Hz = 0.50;
cfg.wave.nFreq = 900;
cfg.wave.baseMotionScale = 1.0;
cfg.wave.baseMotionModel = "wave_follower"; % "wave_follower" or "lowpass_rao"
cfg.wave.buoyHeaveFn_Hz = 0.50;
cfg.wave.buoyHeaveZeta = 0.30;
cfg.wave.removeMean = true;
cfg.wave.rescaleToHs = true;

% Main design grid. This deliberately removes the low-frequency search region
% that generated high-power but impossible long-stroke ocean candidates in v4.
cfg.sweep.nCoilsGrid  = [3 6 9 12 15 18 24];
cfg.sweep.massGrid_kg = [30 40];
cfg.sweep.fnGrid_Hz   = [0.25 0.30 0.35 0.40 0.50 0.60];
cfg.sweep.RloadGrid_Ohm = [3 5 8 13 21 35 56 92];
cfg.scenarios = struct( ...
    'name',  {'baseline', 'higher_EM', 'modest_combined'}, ...
    'FcMul', {1.00,       1.00,        0.25}, ...
    'emMul', {1.00,       1.50,        1.50});

% Conservative linear prefilter. This is only used to avoid sending thousands
% of obviously poor cases to the nonlinear solver. It should not be used as
% the thesis result. The nonlinear stages below decide feasibility and ranking.
cfg.prefilter.enable = true;
cfg.prefilter.keepFeasibleTopN = 160;
cfg.prefilter.keepNearTopN = 80;
cfg.prefilter.keepExploratoryTopN = 20;
% Keep candidates whose required total package length is up to about
% 2.5 m for later high-power near-miss comparison. Margin is relative to
% cfg.limits.packagingLimit_m = 1.8 m, so -0.75 corresponds to about 2.55 m.
cfg.prefilter.nearRodMargin_m = -0.75;
cfg.prefilter.maxCandidates = 280;
cfg.prefilter.qpp_from_qrms_factor = 8.0;
cfg.prefilter.emDampingSafetyFactor = 0.50;
cfg.prefilter.Kemf_ref_3coil_Vs_per_m = 14.34;

% Quick nonlinear feasibility screen. Fixed loads only.
cfg.quick.dt_s = 0.006;
cfg.quick.evalTime_s = 120;
cfg.quick.warmupTime_s = 60;
cfg.quick.nSeeds = 1;
cfg.quick.useLoadSearch = false;
cfg.quick.R_load_range_Ohm = cfg.sweep.RloadGrid_Ohm;
cfg.quick.keepFeasibleTopN = 80;
cfg.quick.keepNearTopN = 40;
% Same relaxed near-miss policy as the prefilter: do not discard
% candidates that need roughly a 2.5 m package before the final comparison.
cfg.quick.nearRodMargin_m = -0.75;

% Operational nonlinear screen. This is the main design-selection stage.
cfg.operational.dt_s = 0.006;
cfg.operational.evalTime_s = 192;
cfg.operational.warmupTime_s = 96;
cfg.operational.nSeeds = 2;
cfg.operational.useLoadSearch = false;
cfg.operational.R_load_range_Ohm = cfg.sweep.RloadGrid_Ohm;

% Final rerun on all representative sea states. Load remains fixed so the
% result corresponds to an actual hardware configuration rather than a load
% that changes optimally for every sea state.
cfg.final.runFinalRerun = true;
% Final selection deliberately keeps three classes:
%   1) strict 1.8 m feasible candidates,
%   2) best cutout-weighted relaxed candidates, and
%   3) high raw-power relaxed candidates.
% This prevents useful ~2.4--2.5 m designs such as OC0081 from being lost.
cfg.final.nTopCandidates = 32;
cfg.final.keepStrictFeasibleTopN = 12;
cfg.final.keepRelaxedCutoutTopN = 10;
cfg.final.keepRelaxedRawTopN = 10;
cfg.final.relaxedPackageLimit_m = 2.50;
cfg.final.relaxedPackageTolerance_m = 0.05;
cfg.final.dt_s = 0.005;
cfg.final.evalTime_s = 384;
cfg.final.warmupTime_s = 192;
cfg.final.nSeeds = 3;
cfg.final.useLoadSearch = false;
cfg.final.R_load_range_Ohm = cfg.sweep.RloadGrid_Ohm;

% Optional additional stress cases. Disabled by default because the final
% all-sea-state rerun already reports stroke demand in the high-Hs bins.
cfg.extreme.runExtremeCheck = false;
cfg.extreme.nTopCandidates = 8;
cfg.extreme.Hs_m = [8.0 10.0 12.0];
cfg.extreme.Tz_s = [8.0 9.5 11.0];
cfg.extreme.useFullHsTzGrid = true;
cfg.extreme.dt_s = 0.006;
cfg.extreme.evalTime_s = 192;
cfg.extreme.warmupTime_s = 96;
cfg.extreme.nSeeds = 1;
cfg.extreme.useLoadSearch = false;
cfg.extreme.R_load_range_Ohm = cfg.sweep.RloadGrid_Ohm;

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

% Output policy. Lean mode keeps the run folder small. Change to "normal" or
% "debug" only when you intentionally want detailed intermediate tables.
cfg.output.mode = "lean";              % "lean", "normal", or "debug"
cfg.output.saveIncrementalResults = false;
cfg.output.archiveSourceScript = false;  % intentionally false: run_manifest.json records settings instead.

% Execution.
cfg.execution.useParallel = true;
cfg.execution.numWorkers = 8;
cfg.execution.prebuildPdeCaches = true;
cfg.execution.randomBaseSeed = 42177;
cfg.execution.figureDPI = 200;
cfg.execution.finalOnlyFromPreviousRun = true;  % final-only resume from cfg.paths.resumeFromOutputDir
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
key = compose('N%d_M%.3f_FN%.5f_Fc%.4f_EM%.4f_R%.4f', ...
    T.nCoils, T.mass_kg, T.fn_target_Hz, T.FcMul, T.emMul, T.R_load_hint_Ohm);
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
    if isfield(cfg, 'output') && isfield(cfg.output, 'saveIncrementalResults') && cfg.output.saveIncrementalResults
        if stageName == "final"
            append_table(cfg.paths.finalRerunCsv, Tc);
        elseif stageName == "extreme"
            append_table(cfg.paths.extremeCheckCsv, Tc);
        elseif stageName == "operational"
            append_table(cfg.paths.operationalScreenCsv, Tc);
        else
            append_table(cfg.paths.quickScreenCsv, Tc);
        end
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
    offset = 30000000;
elseif stageName == "extreme"
    offset = 40000000;
elseif stageName == "operational"
    offset = 20000000;
else
    offset = 10000000;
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

    rowStrokeOK = ~A.qStopViolation & A.rodLengthFeasible & A.rod_margin_m >= 0;
    rowCurrentOK = A.currentFeasible & A.Icoil_rms_A_max <= cfg.limits.maxCoilCurrent_A;
    rowFeasible = rowStrokeOK & rowCurrentOK;
    P = A.Pavail_mean_W;
    Pcut = P;
    Pcut(~rowFeasible) = 0;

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
        'ocean_weighted_power_W', sum(w .* P, 'omitnan'), ...
        'ocean_weighted_power_with_cutout_W', sum(w .* Pcut, 'omitnan'), ...
        'ocean_weighted_bypass_power_W', sum(w .* A.Pbypass_mean_W, 'omitnan'), ...
        'annual_energy_kWh', sum(w .* P, 'omitnan') * 8760 / 1000, ...
        'annual_energy_with_cutout_kWh', sum(w .* Pcut, 'omitnan') * 8760 / 1000, ...
        'max_single_state_power_W', max(P, [], 'omitnan'), ...
        'max_q_pp_m', max(A.q_pp_m, [], 'omitnan'), ...
        'max_stroke_utilisation', max(A.stroke_utilisation, [], 'omitnan'), ...
        'min_rod_margin_m', min(A.rod_margin_m, [], 'omitnan'), ...
        'max_Icoil_rms_A', max(A.Icoil_rms_A_max, [], 'omitnan'), ...
        'max_Iload_peak_A', max(A.Iload_peak_A, [], 'omitnan'), ...
        'weighted_stroke_violation_probability', sum(w .* double(~rowStrokeOK), 'omitnan'), ...
        'weighted_current_violation_probability', sum(w .* double(~rowCurrentOK), 'omitnan'), ...
        'weighted_operating_probability', sum(w .* double(rowFeasible), 'omitnan'), ...
        'all_rows_feasible', all(rowFeasible), ...
        'any_stroke_violation', any(~rowStrokeOK), ...
        'any_current_violation', any(~rowCurrentOK), ...
        'n_rows', height(A));
end
Tagg = struct2table(vertcat(rows{:}));
Tagg = sortrows(Tagg, {'ocean_weighted_power_with_cutout_W','ocean_weighted_power_W'}, {'descend','descend'});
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
stageName = string(stageName);
if stageName == "final"
    stage = cfg.final;
elseif stageName == "extreme"
    stage = cfg.extreme;
elseif stageName == "operational"
    stage = cfg.operational;
else
    stage = cfg.quick;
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
        stage = cfg.quick;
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

function cfg = add_run_manifest_metadata(cfg)
% Store run metadata in cfg so the output folder contains the active run
% configuration without copying the source script.
cfg.run.scriptName = [mfilename '.m'];
cfg.run.scriptVersion = 'ocean_v5_feasibility_first_manifest_lean';
cfg.run.createdLocal = char(datetime('now', 'Format', 'yyyy-MM-dd HH:mm:ss'));
cfg.run.matlabVersion = version;
cfg.run.scriptFullPath = [mfilename('fullpath') '.m'];
cfg.run.scriptSha256 = compute_file_sha256_if_possible(cfg.run.scriptFullPath);
cfg.run.outputPolicy = 'No source-script copy. All active run settings are stored in run_manifest.json.';
end

function write_run_manifest(cfg)
manifestPath = fullfile(cfg.paths.outputDir, 'run_manifest.json');
write_text_file(manifestPath, jsonencode(cfg, 'PrettyPrint', true));
end

function hash = compute_file_sha256_if_possible(path)
hash = '';
try
    if ~isfile(path); return; end
    md = java.security.MessageDigest.getInstance('SHA-256');
    fis = java.io.FileInputStream(java.io.File(path));
    cleanupObj = onCleanup(@() fis.close()); %#ok<NASGU>
    buffer = zeros(1, 8192, 'uint8');
    while true
        n = fis.read(buffer, 0, numel(buffer));
        if n <= 0; break; end
        md.update(buffer(1:n));
    end
    d = typecast(md.digest(), 'uint8');
    hash = lower(reshape(dec2hex(d, 2).', 1, []));
catch
    hash = '';
end
end

function write_table_out(cfg, T, filename, level)
% Output gate used to keep the run folder small.
%   lean   : essential thesis-facing run files only
%   normal : lean + useful intermediate candidate/detail tables
%   debug  : normal + raw/QC and full prefilter tables
if nargin < 4; level = "lean"; end
if isempty(T); return; end
modes = ["lean", "normal", "debug"];
cfgLevel = find(modes == string(cfg.output.mode), 1);
fileLevel = find(modes == string(level), 1);
if isempty(cfgLevel)
    error('Unknown cfg.output.mode: %s', string(cfg.output.mode));
end
if isempty(fileLevel)
    error('Unknown output file level for %s: %s', filename, string(level));
end
if fileLevel <= cfgLevel
    writetable(T, fullfile(cfg.paths.outputDir, filename));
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
fprintf('\n========== OCEAN FEASIBILITY-FIRST SCALED DESIGN SWEEP v5 ==========' );
fprintf('\nScript folder    : %s', cfg.paths.scriptDir);
fprintf('\nOutput folder    : %s', cfg.paths.outputDir);
fprintf('\nWave NetCDF      : %s', cfg.paths.waveNcPath);
fprintf('\nPDE field folder : %s', cfg.paths.pdeFieldDir);
fprintf('\nBase motion model: %s', string(cfg.wave.baseMotionModel));
fprintf('\nBase motion scale: %.3g', cfg.wave.baseMotionScale);
fprintf('\nFrequency band   : %.3f to %.3f Hz', cfg.wave.fMin_Hz, cfg.wave.fMax_Hz);
fprintf('\nSpectrum type    : %s', string(cfg.wave.spectrumType));
fprintf('\nOutput mode      : %s', string(cfg.output.mode));
fprintf('\nIncremental CSVs : %d', cfg.output.saveIncrementalResults);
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
