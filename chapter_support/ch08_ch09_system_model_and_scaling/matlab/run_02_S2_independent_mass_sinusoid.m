function run_02_S2_independent_mass_sinusoid()
%% run_02_S2_independent_mass_sinusoid.m
% =====================================================================
% Independent-mass sinusoidal scaling sweep for Chapter 8.
%
% Purpose:
%   Performs a staged imposed-motion scaling study using the validated
%   harvester simulator and the experimentally identified bench-scale
%   parameters inherited from the EM replay and coupled-validation outputs.
%
% Workflow:
%   1) Fixed-loss structural screen over coil count, target natural
%      frequency, and moving mass. The measured bench-scale Fc and c_visc
%      are held fixed across the grid.
%   2) Local technology-axis study around the best Stage 1 design, varying
%      Coulomb friction and effective electromagnetic coupling.
%   3) Per-scenario structural re-screen for selected technology cases.
%   4) Long re-runs of selected candidates with longer integrations and a
%      finer local load grid for final reporting.
%
% Scope:
%   Moving mass is treated as an independent requirement axis, not as a
%   direct packaging feasibility claim. Hydrodynamic coupling is not included;
%   the base motion is imposed.
%
% Required repository-relative files:
%   simulator/old_versions/simulate_scaled_harvester.m
%   simulator/helpers/
%   ../data/pde_fields/
%   ../results/00_model_calibration/01_em_replay/em_replay_calibration.json
%   ../results/00_model_calibration/02_coupled_validation_final_cycle_resolved/coupled_validation_summary.json
%
% Output folder:
%   ../results/02_S2_independent_mass_sinusoid/
% =====================================================================

close all; clc;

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

cfg = default_config_v2(scriptDir);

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

write_text_file(fullfile(outDir, 'sweep_v2_config.json'), ...
    jsonencode(cfg, 'PrettyPrint', true));

print_header(cfg);

% ---- Warm-up + PDE cache prebuild ----
warm_up_and_prebuild(cfg);

%% =================================================================== %%
%%   STAGE 1: FIXED-LOSS STRUCTURAL SCREEN                             %%
%% =================================================================== %%
% Honest framing: Fc and c_visc are the bench-measured values, applied
% unchanged to scaled designs up to 40 kg. This is an OPTIMISTIC
% transfer of the bench loss model. Stage 2 then asks how the answer
% changes if we relax that assumption.

fprintf('\n========== STAGE 1: FIXED-LOSS STRUCTURAL SCREEN ==========\n');
fprintf('Note: Fc=%.2f N and c_visc=%.2f N s/m held at bench values\n', ...
    cfg.validated.Fc_N, cfg.validated.c_visc_Ns_per_m);
fprintf('      across the entire mass range. This is an optimistic\n');
fprintf('      transfer assumption (better-than-3D-printed-reel guidance).\n');
fprintf('  nCoils      : %s  (%d values)\n', mat2str(cfg.stage1.nCoilsGrid), numel(cfg.stage1.nCoilsGrid));
fprintf('  fn_target_Hz: %s  (%d values)\n', mat2str(cfg.stage1.fnGrid_Hz), numel(cfg.stage1.fnGrid_Hz));
fprintf('  mass_kg     : %s  (%d values, INDEPENDENT of nCoils)\n', mat2str(cfg.stage1.massGrid_kg), numel(cfg.stage1.massGrid_kg));
fprintf('  connection  : parallel_exact (only, see header)\n');
fprintf('  excitation  : A=%.2f m, T=%.2f s\n', cfg.excitation.A_base_m, cfg.excitation.T_base_s);
fprintf('  Total       : %d design points\n', stage1_total_points(cfg));
fprintf('===========================================================\n');

T1 = run_stage1_screen(cfg);
writetable(T1, fullfile(outDir, 'stage1_fixed_loss_results.csv'));

[bestRow_S1, ~] = pick_best_feasible_design(T1);
if isempty(bestRow_S1)
    warning('No feasible Stage 1 design. Using highest-power instead.');
    [~, idx] = max(T1.Pavail_mean_W);
    bestRow_S1 = T1(idx, :);
end
fprintf('\nBest Stage 1 design:\n'); print_design_summary(bestRow_S1, cfg);

%% =================================================================== %%
%%   STAGE 2: LOCAL TECHNOLOGY AXES (Fc-only and Kemf-only)            %%
%% =================================================================== %%
% Each axis varies one technology lever in isolation around the best
% Stage 1 design. Friction axis varies Coulomb friction only (better
% bearings). EM axis is an abstract requirement multiplier.

fprintf('\n========== STAGE 2: LOCAL TECHNOLOGY AXES ==========\n');
fprintf('Anchored at best Stage 1 design (N=%d, fn=%.2f Hz, m=%.0f kg).\n', ...
    bestRow_S1.nCoils, bestRow_S1.fn_target_Hz, bestRow_S1.m_kg);
fprintf('  Fc multipliers (Coulomb friction only): %s\n', mat2str(cfg.stage2.FcMultipliers, 3));
fprintf('  EM-coupling multipliers (abstract)    : %s\n', mat2str(cfg.stage2.emMultipliers, 3));
fprintf('====================================================\n');

T2 = run_stage2_local_axes(cfg, bestRow_S1);
writetable(T2, fullfile(outDir, 'stage2_local_axes_results.csv'));

%% =================================================================== %%
%%   STAGE 3a: PER-SCENARIO STRUCTURAL RE-SCREEN                     %%
%% =================================================================== %%
% For every (FcMul, emMul) scenario, sweep the structural grid again
% so that the per-scenario optimum is identified honestly. The grid
% here is smaller than Stage 1's by design; it is meant to find the
% per-scenario optimum on a coarser-but-global grid, not to refit the
% full Stage 1 sweep at every technology level.

fprintf('\n========== STAGE 3a: PER-SCENARIO STRUCTURAL RE-SCREEN ==========\n');
nSc3 = numel(cfg.stage3.scenarios);
nDesS3a = numel(cfg.stage3a.nCoilsGrid)*numel(cfg.stage3a.fnGrid_Hz)*numel(cfg.stage3a.massGrid_kg);
fprintf('  scenarios   : %d\n', nSc3);
fprintf('  per scenario: %d designs (%d nCoils x %d fn x %d mass)\n', nDesS3a, ...
    numel(cfg.stage3a.nCoilsGrid), numel(cfg.stage3a.fnGrid_Hz), numel(cfg.stage3a.massGrid_kg));
fprintf('  Total       : %d design points\n', nSc3*nDesS3a);
fprintf('=========================================================================\n');

T3a = run_stage3a_per_scenario_screen(cfg);
writetable(T3a, fullfile(outDir, 'stage3a_per_scenario_results.csv'));

%% =================================================================== %%
%%   STAGE 3b: LONG RE-RUNS OF TOP CANDIDATES                          %%
%% =================================================================== %%
% The screen uses an adaptive but fast integration window. Final
% candidate numbers must come from long integrations.

fprintf('\n========== STAGE 3b: LONG RE-RUNS OF TOP CANDIDATES ==========\n');
candidates = collect_candidates_for_rerun(T1, T2, T3a, cfg);
fprintf('  Re-running %d candidates with long integration:\n', height(candidates));
fprintf('    nWarmupPeriods : adaptive, >= %.1f natural periods\n', cfg.numerics.long_n_natural);
fprintf('    nSimPeriods    : %d\n', cfg.numerics.long_nSimPeriods);
fprintf('    R_load points  : %d (%.2fx ratio)\n', numel(cfg.excitation.R_load_range_long), ...
    (max(cfg.excitation.R_load_range_long)/min(cfg.excitation.R_load_range_long)) ^ ...
    (1/(numel(cfg.excitation.R_load_range_long)-1)));
fprintf('==============================================================\n');

T3b = run_long_reruns(cfg, candidates);
writetable(T3b, fullfile(outDir, 'stage3b_long_rerun_results.csv'));

%% =================================================================== %%
%%   FINAL SUMMARY + PLOTS                                              %%
%% =================================================================== %%

% Final candidate table is the long-rerun FEASIBLE results, sorted by power.
% A long re-run can move slightly relative to the screen because it uses a
% different integration window and load grid, so feasibility is re-checked here.
finalMask = T3b.status == "ok" & T3b.feasible & isfinite(T3b.Pavail_mean_W);
finalT = sortrows(T3b(finalMask, :), 'Pavail_mean_W', 'descend');
writetable(finalT, fullfile(outDir, 'final_candidates_long_reruns.csv'));

% Plots
plot_stage1_overview(T1, cfg, outDir);
plot_stage1_best_per_ncoils(T1, cfg, outDir);
plot_stage2_friction_axis(T2, bestRow_S1, cfg, outDir);
plot_stage2_em_axis(T2, bestRow_S1, cfg, outDir);
plot_stage3a_per_scenario_best(T3a, cfg, outDir);
plot_pareto_all_stages(T1, T2, T3a, T3b, cfg, outDir);
plot_required_stiffness_map(T1, cfg, outDir);

summary = build_summary_v2(T1, T2, T3a, T3b, bestRow_S1, cfg);
write_text_file(fullfile(outDir, 'scaled_sweep_v2_summary.json'), ...
    jsonencode(summary, 'PrettyPrint', true));

fprintf('\n========== DONE ==========\n');
fprintf('Outputs written to: %s\n', outDir);
fprintf('Best Stage 1 power (screen) : %.3f W\n', summary.bestStage1Power_W);
fprintf('Best Stage 2 power (screen) : %.3f W\n', summary.bestStage2Power_W);
fprintf('Best Stage 3a power (screen): %.3f W\n', summary.bestStage3aPower_W);
fprintf('Best long-rerun power       : %.3f W   <-- use this for thesis\n', summary.bestLongRerunPower_W);
fprintf('Target                       : %.1f W\n', cfg.limits.targetPower_W);
end


%% ===================================================================== %%
%%                                CONFIG                                 %%
%% ===================================================================== %%
function cfg = default_config_v2(scriptDir)
cfg = struct();

cfg.paths.scriptDir = scriptDir;
cfg.paths.outputDir = fullfile(scriptDir, '..', 'results', '02_S2_independent_mass_sinusoid');
cfg.paths.emCalibrationJson = fullfile(scriptDir, '..', 'results', '00_model_calibration', '01_em_replay', 'em_replay_calibration.json');
cfg.paths.coupledSummaryJson = fullfile(scriptDir, '..', 'results', '00_model_calibration', '02_coupled_validation_final_cycle_resolved', 'coupled_validation_summary.json');
cfg.paths.pdeFieldDir = fullfile(scriptDir, '..', 'data', 'pde_fields');
cfg.paths.pdeCacheFolder = fullfile(cfg.paths.outputDir, 'pde_cache');

% --- STAGE 1: structural screen (fixed-loss) ------------------------
% Series mode is removed; that compute is spent on a denser nCoils
% grid. fn upper bound trimmed to 0.30 Hz, well below the bench
% prototype's 0.823 Hz finite-amplitude resonance and centred on
% the low-frequency band targeted for a heavy-mass / soft-spring design.
cfg.stage1.nCoilsGrid    = 3:3:30;                          % 10
cfg.stage1.fnGrid_Hz     = [0.10, 0.15, 0.20, 0.25, 0.30];  % 5
cfg.stage1.massGrid_kg   = [10, 20, 30, 40];                % 4
cfg.stage1.connection    = "parallel_exact";                % single
% Total: 200 design points

% --- STAGE 2: local technology axes ---------------------------------
% Friction multiplier applies to Fc ONLY (Coulomb friction). c_visc is
% held at its bench value, since better bearings primarily reduce dry
% friction. The 0.05 ceiling case is a "near-frictionless guidance"
% sensitivity, not a build target.
cfg.stage2.FcMultipliers = [1.0, 0.5, 0.25, 0.10, 0.05];

% Abstract Kemf requirement axis. Read as: "to reach P watts at this
% structural design, the effective coupling must be increased by this
% multiplier of the present value." We do NOT claim a specific hardware
% map (cores, gap, magnet grade) here.
cfg.stage2.emMultipliers = [1.0, 1.25, 1.50, 1.75, 2.0];

% --- STAGE 3 SCENARIOS (combined improvement points) ----------------
cfg.stage3.scenarios = struct( ...
    'name', { 'baseline_bench_losses', ...
              'low_friction_only', ...
              'higher_em_only', ...
              'modest_combined', ...
              'aggressive_combined', ...
              'ceiling_case' }, ...
    'FcMul', { 1.0,  0.25, 1.0,  0.25, 0.10, 0.05 }, ...
    'emMul', { 1.0,  1.0,  1.5,  1.5,  1.75, 2.0  });

% --- STAGE 3a: per-scenario structural re-optimisation grid ---------
% Smaller than Stage 1 by design. Keeps Stage 3a runtime bounded while
% still giving each scenario a global view of the structural design
% space, so per-scenario optima can move.
cfg.stage3a.nCoilsGrid  = [6, 12, 18, 24, 30];   % 5
cfg.stage3a.fnGrid_Hz   = [0.15, 0.20, 0.25];    % 3
cfg.stage3a.massGrid_kg = [20, 30, 40];          % 3
% Per scenario: 45 designs.  Total: 6 x 45 = 270 design points.

% --- STAGE 3b: how many candidates per source to long-rerun ---------
cfg.stage3b.nFromStage1   = 3;
cfg.stage3b.nFromStage2   = 3;
cfg.stage3b.nPerScenario  = 2;   % 2 per Stage 3a scenario = 12 candidates

% --- Excitation -----------------------------------------------------
cfg.excitation.label = 'A0p25_T4p0';
cfg.excitation.mode = 'sinusoid';
cfg.excitation.A_base_m = 0.25;
cfg.excitation.T_base_s = 4.0;
cfg.excitation.R_load_search = true;
% Screen R_load grid: 9 log-spaced points, 1.58x ratio between
% adjacent points, restricted to the practical region of interest for
% the fast screening stages.
cfg.excitation.R_load_range_screen = logspace(log10(2),  log10(200), 9);
% Long re-run R_load grid: denser, narrower around where optima cluster.
cfg.excitation.R_load_range_long   = logspace(log10(3),  log10(100), 11);

% --- Numerics: screen vs long re-run --------------------------------
% Adaptive warmup. nWarmup is computed at runtime from the design's
% natural period so that warmup covers >= n_natural natural periods.
cfg.numerics.dt_s = 0.002;
cfg.numerics.vSmooth_mps = 0.004;

cfg.numerics.screen_n_natural    = 2.5;   % >= 2.5 natural periods of warmup
cfg.numerics.screen_n_force_min  = 2;     % but always >= 2 forcing periods
cfg.numerics.screen_nSimPeriods  = 5;

cfg.numerics.long_n_natural    = 5.0;     % >= 5 natural periods of warmup
cfg.numerics.long_n_force_min  = 3;
cfg.numerics.long_nSimPeriods  = 16;      % final long-rerun averaging window

% --- Feasibility limits ---------------------------------------------
cfg.limits.packagingLimit_m = 1.80;
cfg.limits.targetPower_W = 10.0;
cfg.limits.maxCoilCurrent_A = 5.0;

% --- Design family (fixed coil geometry) ----------------------------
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

% --- Execution ------------------------------------------------------
cfg.execution.useParallel = true;
cfg.execution.numWorkers = 8;
cfg.execution.prebuildPdeCaches = true;
cfg.execution.figureDPI = 200;

% --- Validated baseline (overwritten by inherit_validated_parameters) -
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


function n = stage1_total_points(cfg)
n = numel(cfg.stage1.nCoilsGrid) * numel(cfg.stage1.fnGrid_Hz) * numel(cfg.stage1.massGrid_kg);
end


%% ===================================================================== %%
%%                       DESIGN / EXCITATION / OPT                       %%
%% ===================================================================== %%
function design = make_design(cfg, nCoils, fn_Hz, mass_kg, FcMul)
% Friction MULTIPLIER APPLIES TO Fc ONLY. c_visc stays at bench value.
% This is intentional: better bearings primarily reduce dry friction.
design = struct();
design.nCoils = double(nCoils);
design.fn_target_Hz = double(fn_Hz);
design.m_kg = double(mass_kg);
design.carriageLength_m = carriage_length_from_ncoils(cfg, nCoils);
design.endMargin_m = cfg.design.endMargin_m;
design.k3_N_per_m3 = cfg.design.k3_N_per_m3;

design.c_visc_Ns_per_m = cfg.validated.c_visc_Ns_per_m;       % unchanged
design.Fc_N            = cfg.validated.Fc_N * FcMul;          % multiplied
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


function excitation = make_excitation(cfg, integrationMode)
excitation = struct();
excitation.mode = char(cfg.excitation.mode);
excitation.A_base_m = cfg.excitation.A_base_m;
excitation.T_base_s = cfg.excitation.T_base_s;
excitation.R_load_search = cfg.excitation.R_load_search;
switch lower(string(integrationMode))
    case "long"
        excitation.R_load_range_Ohm = cfg.excitation.R_load_range_long;
    otherwise
        excitation.R_load_range_Ohm = cfg.excitation.R_load_range_screen;
end
excitation.R_load_Ohm = excitation.R_load_range_Ohm( ...
    round(numel(excitation.R_load_range_Ohm)/2));
end


function opt = make_opt(cfg, design, emMul, integrationMode)
opt = struct();
opt.dt_s = cfg.numerics.dt_s;
opt.vSmooth_mps = cfg.numerics.vSmooth_mps;

% Adaptive warmup based on natural period.
fn_Hz = design.fn_target_Hz;
T_force = cfg.excitation.T_base_s;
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

opt.coilConnection = char(cfg.stage1.connection);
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
%%                            STAGE 1                                    %%
%% ===================================================================== %%
function T = run_stage1_screen(cfg)
nC = numel(cfg.stage1.nCoilsGrid);
nF = numel(cfg.stage1.fnGrid_Hz);
nM = numel(cfg.stage1.massGrid_kg);
nTot = nC*nF*nM;

[Ng, Fg, Mg] = ndgrid(1:nC, 1:nF, 1:nM);
rows = cell(nTot, 1);

usePool = cfg.execution.useParallel && parallel_available();
if usePool
    pool = ensure_parallel_pool(cfg);
    fprintf('Stage 1: parfor over %d points with %d workers.\n', nTot, pool.NumWorkers);
    dq = parallel.pool.DataQueue;
    counter = struct('tot', nTot, 't0', tic);
    afterEach(dq, @(~) progress_print(counter));
    parfor ii = 1:nTot
        nCoils = cfg.stage1.nCoilsGrid(Ng(ii));
        fn_Hz  = cfg.stage1.fnGrid_Hz(Fg(ii));
        mass   = cfg.stage1.massGrid_kg(Mg(ii));
        rows{ii} = run_one_design_point(cfg, nCoils, fn_Hz, mass, ...
            1.0, 1.0, "screen", ii, nTot, "stage1");
        send(dq, ii);
    end
else
    fprintf('Stage 1: serial over %d points.\n', nTot);
    t0 = tic;
    for ii = 1:nTot
        nCoils = cfg.stage1.nCoilsGrid(Ng(ii));
        fn_Hz  = cfg.stage1.fnGrid_Hz(Fg(ii));
        mass   = cfg.stage1.massGrid_kg(Mg(ii));
        rows{ii} = run_one_design_point(cfg, nCoils, fn_Hz, mass, ...
            1.0, 1.0, "screen", ii, nTot, "stage1");
        if mod(ii, max(1, round(nTot/20))) == 0
            fprintf('  %4d / %4d after %.1f min\n', ii, nTot, toc(t0)/60);
        end
    end
end

T = struct2table([rows{:}].');
end


%% ===================================================================== %%
%%                            STAGE 2                                    %%
%% ===================================================================== %%
function T = run_stage2_local_axes(cfg, bestRow)
nFc = numel(cfg.stage2.FcMultipliers);
nEm = numel(cfg.stage2.emMultipliers);
nTot = nFc + nEm;
rows = cell(nTot, 1);

idx = 0;
% Friction-only axis (Fc only, c_visc unchanged).
for k = 1:nFc
    idx = idx + 1;
    rows{idx} = run_one_design_point(cfg, ...
        bestRow.nCoils, bestRow.fn_target_Hz, bestRow.m_kg, ...
        cfg.stage2.FcMultipliers(k), 1.0, "screen", idx, nTot, "stage2");
    rows{idx}.axis = "Fc_only";
    rows{idx}.axisValue = cfg.stage2.FcMultipliers(k);
end
% Kemf-only axis.
for k = 1:nEm
    idx = idx + 1;
    rows{idx} = run_one_design_point(cfg, ...
        bestRow.nCoils, bestRow.fn_target_Hz, bestRow.m_kg, ...
        1.0, cfg.stage2.emMultipliers(k), "screen", idx, nTot, "stage2");
    rows{idx}.axis = "em_coupling";
    rows{idx}.axisValue = cfg.stage2.emMultipliers(k);
end

T = struct2table([rows{:}].');
end


%% ===================================================================== %%
%%                          STAGE 3a                                     %%
%% ===================================================================== %%
function T = run_stage3a_per_scenario_screen(cfg)
% For every scenario, sweep the (nCoils, fn, mass) grid so the per-
% scenario optimum is identified honestly. Different technology levels
% can shift the structural optimum.
scenarios = cfg.stage3.scenarios;
nSc = numel(scenarios);
nC  = numel(cfg.stage3a.nCoilsGrid);
nF  = numel(cfg.stage3a.fnGrid_Hz);
nM  = numel(cfg.stage3a.massGrid_kg);
nPerSc = nC*nF*nM;
nTot   = nSc*nPerSc;

[Sg, Cg, Fg, Mg] = ndgrid(1:nSc, 1:nC, 1:nF, 1:nM);
rows = cell(nTot, 1);

usePool = cfg.execution.useParallel && parallel_available();
if usePool
    pool = ensure_parallel_pool(cfg);
    fprintf('Stage 3a: parfor over %d points with %d workers.\n', nTot, pool.NumWorkers);
    dq = parallel.pool.DataQueue;
    counter = struct('tot', nTot, 't0', tic);
    afterEach(dq, @(~) progress_print(counter));
    parfor ii = 1:nTot
        sc = scenarios(Sg(ii));
        nCoils = cfg.stage3a.nCoilsGrid(Cg(ii));
        fn_Hz  = cfg.stage3a.fnGrid_Hz(Fg(ii));
        mass   = cfg.stage3a.massGrid_kg(Mg(ii));
        rows{ii} = run_one_design_point(cfg, nCoils, fn_Hz, mass, ...
            sc.FcMul, sc.emMul, "screen", ii, nTot, "stage3a");
        rows{ii}.scenario = string(sc.name);
        send(dq, ii);
    end
else
    fprintf('Stage 3a: serial over %d points.\n', nTot);
    t0 = tic;
    for ii = 1:nTot
        sc = scenarios(Sg(ii));
        nCoils = cfg.stage3a.nCoilsGrid(Cg(ii));
        fn_Hz  = cfg.stage3a.fnGrid_Hz(Fg(ii));
        mass   = cfg.stage3a.massGrid_kg(Mg(ii));
        rows{ii} = run_one_design_point(cfg, nCoils, fn_Hz, mass, ...
            sc.FcMul, sc.emMul, "screen", ii, nTot, "stage3a");
        rows{ii}.scenario = string(sc.name);
        if mod(ii, max(1, round(nTot/20))) == 0
            fprintf('  %4d / %4d after %.1f min\n', ii, nTot, toc(t0)/60);
        end
    end
end

T = struct2table([rows{:}].');
end


%% ===================================================================== %%
%%                       STAGE 3b: LONG RE-RUNS                          %%
%% ===================================================================== %%
function candidates = collect_candidates_for_rerun(T1, T2, T3a, cfg)
% Pick the best feasible designs from each stage. Long-rerun all of
% them so the final reported numbers do not depend on the screen.
% Initialise with the same variable schema as the result tables so
% vertical concatenation is valid even before the first non-empty pick.
cands = T1(false, :);

cands = [cands; pick_top(T1, cfg.stage3b.nFromStage1, "stage1_top")];
cands = [cands; pick_top(T2, cfg.stage3b.nFromStage2, "stage2_top")];

% Per-scenario top-K from Stage 3a
scenarios = unique(T3a.scenario);
for k = 1:numel(scenarios)
    sub = T3a(T3a.scenario == scenarios(k), :);
    cands = [cands; pick_top(sub, cfg.stage3b.nPerScenario, "stage3a_top_" + scenarios(k))];
end

% De-duplicate on (nCoils, fn, mass, FcMul, emMul) tuple.
key = strcat( ...
    string(cands.nCoils), "_", ...
    string(cands.fn_target_Hz), "_", ...
    string(cands.m_kg), "_", ...
    string(cands.FcMul), "_", ...
    string(cands.emMul));
[~, ia] = unique(key, 'stable');
candidates = cands(ia, :);
end


function S = pick_top(T, k, label)
ok = T.status == "ok" & T.feasible & isfinite(T.Pavail_mean_W);
if ~any(ok)
    S = T(false, :);
    return;
end
Tok = T(ok, :);
[~, ord] = sort(Tok.Pavail_mean_W, 'descend');
n = min(k, numel(ord));
S = Tok(ord(1:n), :);
S.candidateSource = repmat(string(label), n, 1);
end


function T = run_long_reruns(cfg, candidates)
nTot = height(candidates);
rows = cell(nTot, 1);

if cfg.execution.useParallel && parallel_available() && nTot > 1
    pool = ensure_parallel_pool(cfg);
    fprintf('Stage 3b: parfor over %d candidates with %d workers (long integration).\n', nTot, pool.NumWorkers);
    parfor ii = 1:nTot
        c = candidates(ii, :);
        rows{ii} = run_one_design_point(cfg, c.nCoils, c.fn_target_Hz, c.m_kg, ...
            c.FcMul, c.emMul, "long", ii, nTot, "stage3b_long");
        rows{ii}.candidateSource = c.candidateSource;
    end
else
    fprintf('Stage 3b: serial over %d candidates (long integration).\n', nTot);
    t0 = tic;
    for ii = 1:nTot
        c = candidates(ii, :);
        rows{ii} = run_one_design_point(cfg, c.nCoils, c.fn_target_Hz, c.m_kg, ...
            c.FcMul, c.emMul, "long", ii, nTot, "stage3b_long");
        rows{ii}.candidateSource = c.candidateSource;
        if mod(ii, max(1, round(nTot/10))) == 0
            fprintf('  %4d / %4d after %.1f min\n', ii, nTot, toc(t0)/60);
        end
    end
end

T = struct2table([rows{:}].');
end


%% ===================================================================== %%
%%                          SHARED RUNNER                                %%
%% ===================================================================== %%
function row = run_one_design_point(cfg, nCoils, fn_Hz, mass_kg, FcMul, emMul, integrationMode, idx, nTot, stageTag)
design     = make_design(cfg, nCoils, fn_Hz, mass_kg, FcMul);
excitation = make_excitation(cfg, integrationMode);
opt        = make_opt(cfg, design, emMul, integrationMode);

try
    r = simulate_scaled_harvester(design, excitation, opt);
    row = pack_result_row(r, design, FcMul, emMul, integrationMode, opt, idx, nTot, stageTag, "ok", "");
catch ME
    row = pack_failed_row(design, FcMul, emMul, integrationMode, opt, idx, nTot, stageTag, ME.message);
end
end


function row = pack_result_row(r, design, FcMul, emMul, integrationMode, opt, idx, nTot, stageTag, status, msg)
row = struct();
row.index = idx;
row.nTotal = nTot;
row.stage = string(stageTag);
row.integrationMode = string(integrationMode);
row.status = string(status);
row.message = string(msg);

row.nCoils = design.nCoils;
row.fn_target_Hz = design.fn_target_Hz;
row.m_kg = design.m_kg;
row.k_eff_N_per_m = design.m_kg * (2*pi*design.fn_target_Hz)^2;     % NEW
row.carriageLength_m = design.carriageLength_m;
row.FcMul = FcMul;
row.emMul = emMul;
row.c_visc_Ns_per_m = design.c_visc_Ns_per_m;
row.Fc_N = design.Fc_N;
row.nWarmupPeriods_used = opt.nWarmupPeriods;
row.nSimPeriods_used    = opt.nSimPeriods;

row.Pavail_mean_W   = r.Pavail_mean_W;
row.Pbypass_mean_W  = r.Pbypass_mean_W;
row.Vload_rms_V     = r.Vload_rms_V;
row.Iload_rms_A     = r.Iload_rms_A;
row.Icoil_rms_A_max = r.Icoil_rms_A_max;
row.qPeakToPeak_m   = r.qPeakToPeak_m;
row.Lrod_required_m = r.Lrod_required_m;
row.c_em_eff_Ns_per_m = r.c_em_eff_Ns_per_m;
row.zeta_eff = r.zeta_eff;

row.rodLengthFeasible = logical(r.rodLengthFeasible);
row.currentFeasible   = logical(r.currentFeasible);
row.qStopViolation    = logical(r.qStopViolation);
row.meetsTargetPower  = logical(r.meetsTargetPower);
row.feasible          = logical(r.feasible);
row.R_load_opt_Ohm    = r.R_load_opt_Ohm;
row.R_load_Ohm        = r.R_load_Ohm;

% Optional fields filled by Stage 2 / 3a / 3b runners.
row.axis = "";
row.axisValue = NaN;
row.scenario = "";
row.candidateSource = "";
end


function row = pack_failed_row(design, FcMul, emMul, integrationMode, opt, idx, nTot, stageTag, msg)
row = struct();
row.index = idx;
row.nTotal = nTot;
row.stage = string(stageTag);
row.integrationMode = string(integrationMode);
row.status = "failed";
row.message = string(msg);

row.nCoils = design.nCoils;
row.fn_target_Hz = design.fn_target_Hz;
row.m_kg = design.m_kg;
row.k_eff_N_per_m = design.m_kg * (2*pi*design.fn_target_Hz)^2;
row.carriageLength_m = design.carriageLength_m;
row.FcMul = FcMul;
row.emMul = emMul;
row.c_visc_Ns_per_m = design.c_visc_Ns_per_m;
row.Fc_N = design.Fc_N;
row.nWarmupPeriods_used = opt.nWarmupPeriods;
row.nSimPeriods_used    = opt.nSimPeriods;

row.Pavail_mean_W   = NaN;
row.Pbypass_mean_W  = NaN;
row.Vload_rms_V     = NaN;
row.Iload_rms_A     = NaN;
row.Icoil_rms_A_max = NaN;
row.qPeakToPeak_m   = NaN;
row.Lrod_required_m = NaN;
row.c_em_eff_Ns_per_m = NaN;
row.zeta_eff = NaN;

row.rodLengthFeasible = false;
row.currentFeasible   = false;
row.qStopViolation    = false;
row.meetsTargetPower  = false;
row.feasible          = false;
row.R_load_opt_Ohm    = NaN;
row.R_load_Ohm        = NaN;

row.axis = "";
row.axisValue = NaN;
row.scenario = "";
row.candidateSource = "";
end


%% ===================================================================== %%
%%                       PDE CACHE PREBUILD                              %%
%% ===================================================================== %%
function warm_up_and_prebuild(cfg)
fprintf('Warm-up call to simulate_scaled_harvester...\n');
warmDesign = make_design(cfg, 6, 0.20, 20, 1.0);
warmExc    = make_excitation(cfg, "screen");
warmOpt    = make_opt(cfg, warmDesign, 1.0, "screen");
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
fprintf('Warm-up OK in %.1f s.\n\n', toc(tWarm));

if ~cfg.execution.prebuildPdeCaches; return; end

% Prebuild PDE caches for every nCoils used in any stage. Stages 1
% and 3a may use different nCoils sets.
nList = unique([cfg.stage1.nCoilsGrid(:); cfg.stage3a.nCoilsGrid(:)].');
fprintf('Prebuilding PDE caches for %d coil-count layouts...\n', numel(nList));
tPre = tic;
for kk = 1:numel(nList)
    nCoils = nList(kk);
    design = make_design(cfg, nCoils, cfg.stage1.fnGrid_Hz(1), cfg.stage1.massGrid_kg(1), 1.0);
    excitation = make_excitation(cfg, "screen");
    opt = make_opt(cfg, design, 1.0, "screen");
    excitation.R_load_search = false;
    excitation.R_load_Ohm = 9.8;
    excitation.R_load_range_Ohm = 9.8;
    opt.nWarmupPeriods = 1;
    opt.nSimPeriods = 1;
    fprintf('  cache N=%d (%d/%d)\n', nCoils, kk, numel(nList));
    simulate_scaled_harvester(design, excitation, opt);
end
fprintf('PDE cache prebuild done in %.1f s.\n', toc(tPre));
end


%% ===================================================================== %%
%%                             SELECTION                                 %%
%% ===================================================================== %%
function [bestRow, idxBest] = pick_best_feasible_design(T)
mask = (T.status == "ok") & T.feasible & isfinite(T.Pavail_mean_W);
if any(mask)
    [~, locIdx] = max(T.Pavail_mean_W(mask));
    inds = find(mask);
    idxBest = inds(locIdx);
    bestRow = T(idxBest, :);
else
    idxBest = [];
    bestRow = T(false, :);
end
end


function print_design_summary(row, cfg)
fprintf('  N            : %d coils\n', row.nCoils);
fprintf('  fn_target    : %.3f Hz\n', row.fn_target_Hz);
fprintf('  mass         : %.1f kg\n', row.m_kg);
fprintf('  k_eff        : %.1f N/m\n', row.k_eff_N_per_m);
fprintf('  P_avail      : %.3f W\n', row.Pavail_mean_W);
fprintf('  L_rod        : %.3f m\n', row.Lrod_required_m);
fprintf('  R_load_opt   : %.2f Ohm\n', row.R_load_opt_Ohm);
fprintf('  feasible     : %d (target met: %d)\n', row.feasible, row.meetsTargetPower);
fprintf('  warmup used  : %d periods (>= %.1f T_n)\n', row.nWarmupPeriods_used, ...
    row.nWarmupPeriods_used * row.fn_target_Hz * cfg.excitation.T_base_s);
end


%% ===================================================================== %%
%%                                PLOTS                                  %%
%% ===================================================================== %%
function plot_stage1_overview(T, cfg, outDir)
% One subplot per mass; one curve per nCoils; x-axis = fn.
Tc = T(T.status == "ok", :);
if isempty(Tc); return; end

f = figure('Visible', 'off', 'Color', 'w', 'Position', [50 50 1200 800]);
massList = cfg.stage1.massGrid_kg;
nMass = numel(massList);
nRows = ceil(sqrt(nMass));
nCols = ceil(nMass/nRows);
nCoilsList = unique(Tc.nCoils, 'sorted');
cmap = parula(numel(nCoilsList));

for mi = 1:nMass
    subplot(nRows, nCols, mi);
    Tm = Tc(Tc.m_kg == massList(mi), :);
    hold on;
    for ni = 1:numel(nCoilsList)
        Tn = Tm(Tm.nCoils == nCoilsList(ni), :);
        Tn = sortrows(Tn, 'fn_target_Hz');
        plot(Tn.fn_target_Hz, Tn.Pavail_mean_W, 'o-', 'Color', cmap(ni,:), ...
            'DisplayName', sprintf('N=%d', nCoilsList(ni)), 'LineWidth', 1.4);
    end
    yline(cfg.limits.targetPower_W, 'r--', '10 W target', 'HandleVisibility', 'off');
    grid on; box on;
    title(sprintf('m = %.0f kg', massList(mi)));
    xlabel('f_n target [Hz]'); ylabel('P_{avail} [W]');
    if mi == 1; legend('Location', 'best', 'NumColumns', 2, 'FontSize', 7); end
end
sgtitle(sprintf(['Stage 1: fixed-loss screen  (A=%.2f m, T=%.2f s)\n' ...
    'Fc=%.2f N, c_{visc}=%.2f N s/m held at bench values'], ...
    cfg.excitation.A_base_m, cfg.excitation.T_base_s, ...
    cfg.validated.Fc_N, cfg.validated.c_visc_Ns_per_m), ...
    'Interpreter', 'none', 'FontSize', 11);
print(f, fullfile(outDir, 'fig_v2_01_stage1_power_vs_fn_by_mass.png'), ...
    '-dpng', sprintf('-r%d', cfg.execution.figureDPI));
close(f);
end


function plot_stage1_best_per_ncoils(T, cfg, outDir)
nCoilsList = cfg.stage1.nCoilsGrid;
bestP = NaN(numel(nCoilsList), 1);
bestL = NaN(numel(nCoilsList), 1);
bestM = NaN(numel(nCoilsList), 1);
for ni = 1:numel(nCoilsList)
    Tn = T(T.nCoils == nCoilsList(ni) & T.status == "ok" & T.feasible, :);
    if ~isempty(Tn)
        [~, idx] = max(Tn.Pavail_mean_W);
        bestP(ni) = Tn.Pavail_mean_W(idx);
        bestL(ni) = Tn.Lrod_required_m(idx);
        bestM(ni) = Tn.m_kg(idx);
    end
end

f = figure('Visible', 'off', 'Color', 'w', 'Position', [50 50 1200 500]);
subplot(1,3,1);
bar(nCoilsList, bestP); yline(cfg.limits.targetPower_W, 'r--', '10 W target');
xlabel('N_{coils}'); ylabel('Best P_{avail} [W]');
title('Stage 1: best feasible power per N_{coils}');
grid on; box on;

subplot(1,3,2);
bar(nCoilsList, bestL); yline(cfg.limits.packagingLimit_m, 'r--', sprintf('%.2f m limit', cfg.limits.packagingLimit_m));
xlabel('N_{coils}'); ylabel('Required L_{rod} [m]');
title('Required rod length at the best-power design');
grid on; box on;

subplot(1,3,3);
bar(nCoilsList, bestM);
xlabel('N_{coils}'); ylabel('Best mass [kg]');
title('Mass at the best-power design');
grid on; box on;

print(f, fullfile(outDir, 'fig_v2_02_stage1_best_per_ncoils.png'), ...
    '-dpng', sprintf('-r%d', cfg.execution.figureDPI));
close(f);
end


function plot_stage2_friction_axis(T, bestRow, cfg, outDir)
T2 = T(T.axis == "Fc_only" & T.status == "ok", :);
if isempty(T2); return; end
T2 = sortrows(T2, 'axisValue', 'descend');

f = figure('Visible', 'off', 'Color', 'w', 'Position', [50 50 900 500]);
yyaxis left;
plot(T2.axisValue, T2.Pavail_mean_W, 'o-', 'LineWidth', 1.6, 'MarkerFaceColor','auto');
ylabel('P_{avail} [W]'); ylim([0 max(15, max(T2.Pavail_mean_W)*1.1)]);
yline(cfg.limits.targetPower_W, 'r--', '10 W target', 'HandleVisibility','off');

yyaxis right;
plot(T2.axisValue, T2.Fc_N, 's-', 'LineWidth', 1.4);
ylabel('F_c [N]');

set(gca, 'XDir', 'reverse');
xlabel('F_c multiplier  (1.0 = bench-measured 0.95 N; c_{visc} unchanged)');
title(sprintf('Stage 2: Coulomb-friction-only axis  (N=%d, fn=%.2f Hz, m=%.0f kg)', ...
    bestRow.nCoils, bestRow.fn_target_Hz, bestRow.m_kg), 'Interpreter','none');
grid on; box on;
print(f, fullfile(outDir, 'fig_v2_03_stage2_friction_axis.png'), ...
    '-dpng', sprintf('-r%d', cfg.execution.figureDPI));
close(f);
end


function plot_stage2_em_axis(T, bestRow, cfg, outDir)
T2 = T(T.axis == "em_coupling" & T.status == "ok", :);
if isempty(T2); return; end
T2 = sortrows(T2, 'axisValue');

f = figure('Visible', 'off', 'Color', 'w', 'Position', [50 50 900 500]);
plot(T2.axisValue, T2.Pavail_mean_W, 'o-', 'LineWidth', 1.6, 'MarkerFaceColor','auto');
yline(cfg.limits.targetPower_W, 'r--', '10 W target');
xlabel('K_{emf} multiplier  (abstract requirement axis, 1.0 = present design)');
ylabel('P_{avail} [W]');
title(sprintf(['Stage 2: K_{emf} requirement axis  (N=%d, fn=%.2f Hz, m=%.0f kg)\n' ...
    'No specific hardware claim is attached to these multipliers.'], ...
    bestRow.nCoils, bestRow.fn_target_Hz, bestRow.m_kg), 'Interpreter','none');
grid on; box on;
print(f, fullfile(outDir, 'fig_v2_04_stage2_em_axis.png'), ...
    '-dpng', sprintf('-r%d', cfg.execution.figureDPI));
close(f);
end


function plot_stage3a_per_scenario_best(T, cfg, outDir)
% For each scenario, show the per-scenario best and also where it
% sits in the (nCoils, mass) plane. This is the central figure that
% shows whether the optimum moves between scenarios.
scenarios = unique(T.scenario, 'stable');
nSc = numel(scenarios);

bestP = NaN(nSc, 1);
bestN = NaN(nSc, 1);
bestF = NaN(nSc, 1);
bestM = NaN(nSc, 1);
bestL = NaN(nSc, 1);
labels = strings(nSc, 1);
for k = 1:nSc
    Tk = T(T.scenario == scenarios(k) & T.status == "ok" & T.feasible, :);
    if isempty(Tk); continue; end
    [~, idx] = max(Tk.Pavail_mean_W);
    bestP(k) = Tk.Pavail_mean_W(idx);
    bestN(k) = Tk.nCoils(idx);
    bestF(k) = Tk.fn_target_Hz(idx);
    bestM(k) = Tk.m_kg(idx);
    bestL(k) = Tk.Lrod_required_m(idx);
    labels(k) = scenarios(k);
end

f = figure('Visible', 'off', 'Color', 'w', 'Position', [50 50 1200 600]);
subplot(1,2,1);
b = bar(bestP); b.FaceColor = 'flat';
for k = 1:nSc
    if isfinite(bestP(k)) && bestP(k) >= cfg.limits.targetPower_W
        b.CData(k,:) = [0.2 0.6 0.2];
    else
        b.CData(k,:) = [0.2 0.4 0.8];
    end
end
yline(cfg.limits.targetPower_W, 'r--', '10 W target', 'LineWidth', 1.3);
xticks(1:nSc); xticklabels(labels); xtickangle(20);
ylabel('Per-scenario best P_{avail} [W]');
title('Stage 3a: per-scenario best (re-optimised structural grid)');
grid on; box on;

subplot(1,2,2);
hold on;
for k = 1:nSc
    text(bestN(k), bestM(k), sprintf(' %s', labels(k)), 'FontSize', 8, 'Interpreter', 'none');
    plot(bestN(k), bestM(k), 'o', 'MarkerSize', 8 + 4*sqrt(max(bestP(k),0)), ...
        'MarkerFaceColor', [0.2 0.4 0.8], 'MarkerEdgeColor', 'k');
end
xlabel('Best N_{coils}'); ylabel('Best mass [kg]');
title('Where the per-scenario optimum lands');
grid on; box on;

print(f, fullfile(outDir, 'fig_v2_05_stage3a_per_scenario_best.png'), ...
    '-dpng', sprintf('-r%d', cfg.execution.figureDPI));
close(f);
end


function plot_pareto_all_stages(T1, T2, T3a, T3b, cfg, outDir)
f = figure('Visible', 'off', 'Color', 'w', 'Position', [50 50 1000 600]);
hold on;
ok1 = T1(T1.status == "ok", :);
ok2 = T2(T2.status == "ok", :);
ok3a = T3a(T3a.status == "ok", :);
ok3b = T3b(T3b.status == "ok", :);
scatter(ok1.Lrod_required_m, ok1.Pavail_mean_W,  20, [0.6 0.6 0.6], 'o', 'DisplayName', 'Stage 1 (screen)');
scatter(ok2.Lrod_required_m, ok2.Pavail_mean_W,  40, [0.2 0.4 0.8], 's', 'filled', 'DisplayName', 'Stage 2 (screen)');
scatter(ok3a.Lrod_required_m, ok3a.Pavail_mean_W, 30, [0.2 0.6 0.2], '^', 'DisplayName', 'Stage 3a (screen)');
scatter(ok3b.Lrod_required_m, ok3b.Pavail_mean_W, 90, [0.85 0.2 0.2], 'p', 'filled', 'DisplayName', 'Stage 3b (long re-runs)');
xline(cfg.limits.packagingLimit_m, 'k--', sprintf('L_{rod} <= %.2f m', cfg.limits.packagingLimit_m), 'HandleVisibility', 'off');
yline(cfg.limits.targetPower_W, 'r--', '10 W target', 'HandleVisibility', 'off');
xlabel('Required rod length [m]'); ylabel('P_{avail} [W]');
title('Power vs required rod length: all v2 design points');
legend('Location', 'best');
grid on; box on;
print(f, fullfile(outDir, 'fig_v2_06_pareto_power_vs_rod_length.png'), ...
    '-dpng', sprintf('-r%d', cfg.execution.figureDPI));
close(f);
end


function plot_required_stiffness_map(T, cfg, outDir)
% k_eff vs (m, fn). Visualises the implied restoring system.
T = T(T.status == "ok", :);
if isempty(T); return; end

f = figure('Visible', 'off', 'Color', 'w', 'Position', [50 50 1100 500]);
subplot(1,2,1);
scatter(T.fn_target_Hz, T.k_eff_N_per_m, 30, T.m_kg, 'filled');
cb = colorbar; cb.Label.String = 'mass [kg]';
xlabel('f_n target [Hz]'); ylabel('k_{eff} = m (2\pi f_n)^2  [N/m]');
title('Implied restoring stiffness across Stage 1');
set(gca, 'YScale', 'log');
grid on; box on;

subplot(1,2,2);
% Heatmap of best Pavail in (m, fn) plane (max across nCoils).
massList = cfg.stage1.massGrid_kg;
fnList   = cfg.stage1.fnGrid_Hz;
Pmap = NaN(numel(massList), numel(fnList));
for ii = 1:numel(massList)
    for jj = 1:numel(fnList)
        sub = T(T.m_kg == massList(ii) & T.fn_target_Hz == fnList(jj), :);
        if ~isempty(sub); Pmap(ii, jj) = max(sub.Pavail_mean_W, [], 'omitnan'); end
    end
end
imagesc(fnList, massList, Pmap); axis xy;
cb = colorbar; cb.Label.String = 'best P_{avail} [W]';
xlabel('f_n target [Hz]'); ylabel('mass [kg]');
title('Best Stage 1 P_{avail} over (m, f_n), max across N_{coils}');
grid on; box on;
print(f, fullfile(outDir, 'fig_v2_07_required_stiffness_map.png'), ...
    '-dpng', sprintf('-r%d', cfg.execution.figureDPI));
close(f);
end


%% ===================================================================== %%
%%                              SUMMARY                                  %%
%% ===================================================================== %%
function s = build_summary_v2(T1, T2, T3a, T3b, bestRow_S1, cfg)
s = struct();
s.created = datestr(now);
s.targetPower_W = cfg.limits.targetPower_W;
s.packagingLimit_m = cfg.limits.packagingLimit_m;
s.maxCoilCurrent_A = cfg.limits.maxCoilCurrent_A;

s.excitation = cfg.excitation;
s.validated = cfg.validated;

s.stage1 = struct( ...
    'nCoilsGrid', cfg.stage1.nCoilsGrid, ...
    'fnGrid_Hz', cfg.stage1.fnGrid_Hz, ...
    'massGrid_kg', cfg.stage1.massGrid_kg, ...
    'connection', cfg.stage1.connection, ...
    'nPoints', height(T1), ...
    'nFeasible', sum(T1.feasible));

s.bestStage1Power_W = NaN;
if ~isempty(bestRow_S1)
    s.bestStage1Power_W = bestRow_S1.Pavail_mean_W;
    s.bestStage1.design = struct( ...
        'nCoils', bestRow_S1.nCoils, ...
        'fn_target_Hz', bestRow_S1.fn_target_Hz, ...
        'm_kg', bestRow_S1.m_kg, ...
        'k_eff_N_per_m', bestRow_S1.k_eff_N_per_m, ...
        'Lrod_required_m', bestRow_S1.Lrod_required_m, ...
        'R_load_opt_Ohm', bestRow_S1.R_load_opt_Ohm);
end

if ~isempty(T2)
    okT2 = T2(T2.status == "ok" & T2.feasible & isfinite(T2.Pavail_mean_W), :);
    if ~isempty(okT2)
        [s.bestStage2Power_W, ~] = max(okT2.Pavail_mean_W);
    else
        s.bestStage2Power_W = NaN;
    end
else
    s.bestStage2Power_W = NaN;
end

if ~isempty(T3a)
    okT3a = T3a(T3a.status == "ok" & T3a.feasible & isfinite(T3a.Pavail_mean_W), :);
    if ~isempty(okT3a)
        [s.bestStage3aPower_W, ~] = max(okT3a.Pavail_mean_W);
    else
        s.bestStage3aPower_W = NaN;
    end
else
    s.bestStage3aPower_W = NaN;
end

% The numbers that should be reported in the thesis.
if ~isempty(T3b)
    okT = T3b(T3b.status == "ok" & T3b.feasible & isfinite(T3b.Pavail_mean_W), :);
    if ~isempty(okT)
        [s.bestLongRerunPower_W, idx] = max(okT.Pavail_mean_W);
        s.bestLongRerun.design = struct( ...
            'nCoils', okT.nCoils(idx), ...
            'fn_target_Hz', okT.fn_target_Hz(idx), ...
            'm_kg', okT.m_kg(idx), ...
            'k_eff_N_per_m', okT.k_eff_N_per_m(idx), ...
            'FcMul', okT.FcMul(idx), ...
            'emMul', okT.emMul(idx), ...
            'Lrod_required_m', okT.Lrod_required_m(idx), ...
            'R_load_opt_Ohm', okT.R_load_opt_Ohm(idx), ...
            'feasible', okT.feasible(idx), ...
            'meetsTargetPower', okT.meetsTargetPower(idx));
        s.targetMetCount_long = sum(okT.meetsTargetPower);
    else
        s.bestLongRerunPower_W = NaN;
        s.targetMetCount_long = 0;
    end
else
    s.bestLongRerunPower_W = NaN;
    s.targetMetCount_long = 0;
end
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
% Persistent per-stage counter. Reset to 0 between stages by checking
% the "tot" reaching boundary.
persistent n lastTot
if isempty(n) || isempty(lastTot) || lastTot ~= c.tot
    n = 0;
    lastTot = c.tot;
end
n = n + 1;
if mod(n, max(1, round(c.tot/20))) == 0 || n == c.tot
    fprintf('  %4d / %4d after %.1f min\n', n, c.tot, toc(c.t0)/60);
end
if n == c.tot; n = 0; end
end


function print_header(cfg)
fprintf('\n========== SCALED DESIGN SWEEP v2 ==========\n');
fprintf('Script folder    : %s\n', cfg.paths.scriptDir);
fprintf('Output folder    : %s\n', cfg.paths.outputDir);
fprintf('PDE field folder : %s\n', cfg.paths.pdeFieldDir);
fprintf('Validated emScale: %.5f\n', cfg.validated.emScaleFactor);
fprintf('Validated Rcoil  : %.3f Ohm\n', cfg.validated.Rcoil_per_branch_Ohm);
fprintf('Validated Fc     : %.3f N    <-- only Fc varies in Stage 2 friction axis\n', cfg.validated.Fc_N);
fprintf('Validated c_visc : %.3f N s/m  <-- held constanat in all stages\n', cfg.validated.c_visc_Ns_per_m);
fprintf('============================================\n\n');
end
