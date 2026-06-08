function run_01_S1_linked_mass_sinusoid()
%% run_01_S1_linked_mass_sinusoid.m
% =====================================================================
% Forward scaling sweep for Chapter 8.
%
% Purpose:
%   Runs a packaging-constrained design-space sweep using the validated
%   single-design simulator simulate_scaled_harvester.m. The script varies
%   scaled design variables, calls the simulator for each design point,
%   optimises external load, filters infeasible points, and writes the
%   tables used for the Chapter 8 scaling discussion.
%
% Main sweep variables:
%   Ncoil                 number of identical prototype coils
%   fn_target_Hz          target effective natural frequency
%
% Default design family:
%   Same magnetic rod period, same prototype coil geometry, same branch
%   resistance model, same PDE field map, more active coils along the rod.
%   Carriage length and moving mass are linked to coil count by editable
%   rules in default_config().
%
% Required repository-relative files:
%   simulator/old_versions/simulate_scaled_harvester.m
%   simulator/helpers/
%   ../data/pde_fields/
%   ../results/00_model_calibration/01_em_replay/em_replay_calibration.json
%   ../results/00_model_calibration/02_coupled_validation_final_cycle_resolved/coupled_validation_summary.json
%
% Output folder:
%   ../results/01_S1_linked_mass_sinusoid/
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

cfg = default_config(scriptDir);

assert_file_exists(fullfile(scriptDir, 'simulator', 'old_versions', 'simulate_scaled_harvester.m'), ...
    'simulate_scaled_harvester.m not found at simulator/old_versions/simulate_scaled_harvester.m.');
assert_file_exists(cfg.paths.emCalibrationJson, ...
    'Run model_calibration/run_02_replay_em_validation.m first.');
assert_file_exists(cfg.paths.coupledSummaryJson, ...
    'Run model_calibration/run_03_validate_coupled_model.m first.');

emCalib = read_json_file(cfg.paths.emCalibrationJson);
cvCalib = read_json_file(cfg.paths.coupledSummaryJson);
cfg     = inherit_validated_parameters(cfg, emCalib, cvCalib);
check_validated_parameter_consistency(cfg);

outDir = cfg.paths.outputDir;
if ~exist(outDir, 'dir')
    mkdir(outDir);
else
    warning('Output folder already exists: %s. Existing files may be overwritten.', outDir);
end

write_text_file(fullfile(outDir, 'scaled_sweep_config.json'), ...
    jsonencode(make_config_export(cfg), 'PrettyPrint', true));

print_header(cfg, emCalib, cvCalib);

% One serial warm-up call builds/loads the PDE cache before any optional
% parallel loop. This avoids multiple workers trying to create the same
% cache file at the same time.
fprintf('Warm-up run / PDE cache check...\n');
caseNom = cfg.sensitivityCases(1);
warmDesign = make_design(cfg, cfg.sweep.nCoilsGrid(1), cfg.sweep.fnGrid_Hz(1), caseNom);
warmExc    = make_excitation(cfg);
warmOpt    = make_opt(cfg, caseNom, warmDesign);

% The warm-up is only meant to build/load the PDE lookup cache and catch
% path/configuration errors before parfor starts. Do not do the full
% 25-load optimisation here; that can make the script look frozen before
% the actual parallel sweep begins.
warmExc.R_load_search = false;
warmExc.R_load_range_Ohm = 9.8;
warmExc.R_load_Ohm = 9.8;
warmOpt.nWarmupPeriods = 1;
warmOpt.nSimPeriods = 1;

tWarm = tic;
try
    simulate_scaled_harvester(warmDesign, warmExc, warmOpt);
catch ME
    error(['Warm-up simulation failed. Check matlab/simulator/helpers/, data/pde_fields/, and ' ...
           'the validation output folders.\n\nOriginal error:\n%s'], getReport(ME, 'extended', 'hyperlinks', 'off'));
end
fprintf('Warm-up OK in %.1f s.\n', toc(tWarm));

if cfg.execution.prebuildPdeCaches
    prebuild_design_pde_caches(cfg, caseNom);
end

print_offset_strategy(cfg);
fprintf('\n');

% Progress counters updated through parallel.pool.DataQueue callbacks when
% parfor is active. They live in the main function workspace so the nested
% callback functions at the end of this file can update the command window.
nominalDone = 0;
nominalTotal = 0;
nominalTimer = [];
sensitivityDone = 0;
sensitivityTotal = 0;
sensitivityTimer = [];

%% =========================== NOMINAL SWEEP ==========================
resultsPath = fullfile(outDir, 'scaled_sweep_results.csv');

if cfg.execution.sensitivityOnlyFromExistingResults
    assert_file_exists(resultsPath, ...
        'Cannot run sensitivity-only mode because scaled_sweep_results.csv does not exist. Run the nominal sweep first.');
    fprintf('Sensitivity-only mode: loading existing nominal sweep results:\n  %s\n', resultsPath);
    T = readtable(resultsPath, 'TextType', 'string');
    elapsed_s = NaN;
    fprintf('Loaded %d nominal design rows. Nominal sweep and nominal plots skipped.\n\n', height(T));
else
    [Nmat, Fmat] = ndgrid(cfg.sweep.nCoilsGrid(:), cfg.sweep.fnGrid_Hz(:));
    nPoints = numel(Nmat);
    rows = cell(nPoints, 1);

    fprintf('Running nominal scaling sweep: %d design points.\n', nPoints);
    fprintf('  Ncoil grid : %s\n', mat2str(cfg.sweep.nCoilsGrid));
    fprintf('  fn grid    : %.3g to %.3g Hz (%d values)\n', ...
        min(cfg.sweep.fnGrid_Hz), max(cfg.sweep.fnGrid_Hz), numel(cfg.sweep.fnGrid_Hz));
    fprintf('  excitation : A = %.3g m, T = %.3g s\n', ...
        cfg.excitation.A_base_m, cfg.excitation.T_base_s);
    fprintf('  load search: %d R values from %.3g to %.3g ohm\n\n', ...
        numel(cfg.excitation.R_load_range_Ohm), min(cfg.excitation.R_load_range_Ohm), ...
        max(cfg.excitation.R_load_range_Ohm));

    nominalDone = 0;
    nominalTotal = nPoints;
    nominalTimer = tic;

    if cfg.execution.useParallel && parallel_available()
        pool = ensure_parallel_pool(cfg);
        fprintf('Using parfor with %d workers for nominal sweep.\n', pool.NumWorkers);

        dqNom = parallel.pool.DataQueue;
        afterEach(dqNom, @update_nominal_progress);

        parfor ii = 1:nPoints
            rows{ii} = run_one_design_point(cfg, Nmat(ii), Fmat(ii), caseNom, ii, nPoints);
            send(dqNom, ii);
        end
    else
        if cfg.execution.useParallel
            warning('Parallel requested but Parallel Computing Toolbox is not available. Falling back to serial loop.');
        end
        for ii = 1:nPoints
            rows{ii} = run_one_design_point(cfg, Nmat(ii), Fmat(ii), caseNom, ii, nPoints);
            nominalDone = ii;
            if should_print_progress(nominalDone, nominalTotal, cfg.execution.printEvery)
                fprintf('  %4d / %4d complete after %.1f min.\n', ...
                    nominalDone, nominalTotal, toc(nominalTimer)/60);
            end
        end
    end
    elapsed_s = toc(nominalTimer);
    fprintf('\nNominal sweep finished in %.1f min.\n\n', elapsed_s/60);

    S = [rows{:}].';
    T = struct2table(S);
    writetable(T, resultsPath);
    print_failure_summary(T);

    plot_main_figures(T, cfg, outDir);
    plot_debug_figures(T, cfg, outDir);
end

%% ===================== TOP CANDIDATES + SENSITIVITY =================
topT = select_top_candidates(T, cfg);
if isempty(topT)
    warning('No feasible candidate found. Sensitivity sweep and representative time-series plot skipped.');
    sensT = table();
else
    topPath = fullfile(outDir, 'top_scaled_candidates.csv');
    writetable(topT, topPath);

    fprintf('Running sensitivity cases for %d selected candidates.\n', height(topT));
    nCand = height(topT);
    nCases = numel(cfg.sensitivityCases);
    nSensPoints = nCand * nCases;
    sensRows = cell(nSensPoints, 1);

    sensitivityDone = 0;
    sensitivityTotal = nSensPoints;
    sensitivityTimer = tic;

    if cfg.execution.useParallel && parallel_available()
        pool = ensure_parallel_pool(cfg);
        fprintf('Using parfor with %d workers for candidate sensitivity sweep: %d points.\n', ...
            pool.NumWorkers, nSensPoints);

        dqSens = parallel.pool.DataQueue;
        afterEach(dqSens, @update_sensitivity_progress);

        parfor jj = 1:nSensPoints
            [ic, isens] = ind2sub([nCand, nCases], jj);
            sensRows{jj} = run_candidate_sensitivity_point(cfg, topT(ic,:), ...
                cfg.sensitivityCases(isens), ic, isens, nSensPoints);
            send(dqSens, jj);
        end
    else
        if cfg.execution.useParallel
            warning('Parallel requested but Parallel Computing Toolbox is not available. Falling back to serial sensitivity loop.');
        end
        for jj = 1:nSensPoints
            [ic, isens] = ind2sub([nCand, nCases], jj);
            sensRows{jj} = run_candidate_sensitivity_point(cfg, topT(ic,:), ...
                cfg.sensitivityCases(isens), ic, isens, nSensPoints);
            sensitivityDone = jj;
            if should_print_progress(sensitivityDone, sensitivityTotal, cfg.execution.printEvery)
                fprintf('  sensitivity %4d / %4d complete after %.1f min.\n', ...
                    sensitivityDone, sensitivityTotal, toc(sensitivityTimer)/60);
            end
        end
    end

    sensS = [sensRows{:}].';
    sensT = struct2table(sensS);
    sensPath = fullfile(outDir, 'candidate_sensitivity_results.csv');
    writetable(sensT, sensPath);

    plot_candidate_sensitivity(sensT, cfg, outDir);
    write_representative_timeseries(topT, sensT, cfg, outDir);
end

summary = build_summary_struct(T, topT, sensT, cfg, elapsed_s);
write_text_file(fullfile(outDir, 'scaled_sweep_summary.json'), ...
    jsonencode(summary, 'PrettyPrint', true));

fprintf('\nOutputs written to:\n  %s\n', outDir);
fprintf('Key files:\n');
fprintf('  %s\n', resultsPath);
fprintf('  %s\n', fullfile(outDir, 'top_scaled_candidates.csv'));
fprintf('  %s\n', fullfile(outDir, 'candidate_sensitivity_results.csv'));
fprintf('  %s\n', fullfile(outDir, 'scaled_sweep_summary.json'));
fprintf('\nDone.\n');

    function update_nominal_progress(~)
        nominalDone = nominalDone + 1;
        if should_print_progress(nominalDone, nominalTotal, cfg.execution.printEvery)
            fprintf('  %4d / %4d complete after %.1f min.\n', ...
                nominalDone, nominalTotal, toc(nominalTimer)/60);
        end
    end

    function update_sensitivity_progress(~)
        sensitivityDone = sensitivityDone + 1;
        if should_print_progress(sensitivityDone, sensitivityTotal, cfg.execution.printEvery)
            fprintf('  sensitivity %4d / %4d complete after %.1f min.\n', ...
                sensitivityDone, sensitivityTotal, toc(sensitivityTimer)/60);
        end
    end

end

%% ====================================================================
%%                              CONFIG
%% ====================================================================

function cfg = default_config(scriptDir)
    cfg = struct();

    cfg.paths = struct();
    cfg.paths.scriptDir = scriptDir;
    cfg.paths.outputDir = fullfile(scriptDir, '..', 'results', '01_S1_linked_mass_sinusoid');
    cfg.paths.emCalibrationJson = fullfile(scriptDir, '..', 'results', '00_model_calibration', '01_em_replay', 'em_replay_calibration.json');
    cfg.paths.coupledSummaryJson = fullfile(scriptDir, '..', 'results', '00_model_calibration', '02_coupled_validation_final_cycle_resolved', 'coupled_validation_summary.json');
    cfg.paths.pdeFieldDir = fullfile(scriptDir, '..', 'data', 'pde_fields');
    cfg.paths.pdeCacheFolder = fullfile(cfg.paths.outputDir, 'pde_cache');

    % Sweep resolution. Increase these after the workflow is confirmed.
    cfg.sweep = struct();
    cfg.sweep.nCoilsGrid = 3:3:30;
    cfg.sweep.fnGrid_Hz  = 0.15:0.05:0.85;

    % Primary imposed-motion case. This is a bench-side forcing input,
    % not a full hydrodynamic buoy prediction. Change here to test another
    % imposed base-motion assumption.
    cfg.excitation = struct();
    cfg.excitation.label = "A0p25_T4p0";
    cfg.excitation.mode = "sinusoid";
    cfg.excitation.A_base_m = 0.25;
    cfg.excitation.T_base_s = 4.0;
    cfg.excitation.R_load_search = true;
    cfg.excitation.R_load_range_Ohm = logspace(-1, 4, 25);  % external load only

    % Numerical settings for the sweep. dt = 2 ms is usually enough for
    % broad design-space ranking. Tighten to 1 ms for final figures.
    cfg.numerics = struct();
    cfg.numerics.dt_s = 0.002;
    cfg.numerics.nWarmupPeriods = 3;
    cfg.numerics.nSimPeriods = 16;
    cfg.numerics.vSmooth_mps = 0.004;

    % Feasibility limits. These are design-screening limits, not claims
    % that the chosen design is fully build-ready.
    cfg.limits = struct();
    cfg.limits.packagingLimit_m = 1.80;
    cfg.limits.targetPower_W = 10.0;
    cfg.limits.maxCoilCurrent_A = 5.0;

    % Physically linked design-family assumptions.
    cfg.design = struct();
    cfg.design.prototypeNCoils = 3;
    cfg.design.prototypeMass_kg = 6.5;
    cfg.design.prototypeCarriageLength_m = 0.14;
    cfg.design.coilPitch_m = 0.030;
    cfg.design.coilActiveLength_m = 0.027;
    cfg.design.nonActiveStructureMargin_m = ...
        cfg.design.prototypeCarriageLength_m - ...
        (cfg.design.coilActiveLength_m + ...
        (cfg.design.prototypeNCoils - 1)*cfg.design.coilPitch_m);
    cfg.design.endMargin_m = 0.05;
    cfg.design.k3_N_per_m3 = 0.0;

    % The Chapter-4 coil-window PDE field map covers one representative
    % magnetic period, not the physical span of a 30-coil carriage. In
    % periodic_window mode, fold electrical offsets modulo the 60 mm
    % magnetic period before calling pde_build_lookup. Packaging and mass
    % calculations still use the true unfolded coil count and carriage
    % length. Disable only if using a genuinely wide/full-rod PDE field map.
    cfg.design.foldCoilOffsetsForPeriodicPde = true;

    % Mass law. This is deliberately transparent and editable. The default
    % preserves the 6.5 kg prototype at N = 3 while letting longer coil
    % carriages become heavier. If you want to isolate generator scaling
    % from inertial-mass scaling, set cfg.design.massMode = "constant".
    cfg.design.massMode = "linked_to_coil_count"; % constant | linked_to_coil_count
    cfg.design.fixedMass_kg = 5.0;
    cfg.design.massPerCoilModule_kg = ...
        (cfg.design.prototypeMass_kg - cfg.design.fixedMass_kg) / cfg.design.prototypeNCoils;

    % Coil geometry: fixed to the validated prototype coil family. Do not
    % change turns/OD/ID here unless you also replace the resistance/mass
    % model with a proper coil-design model.
    cfg.coil = struct();
    cfg.coil.turnsPerCoil = 800;
    cfg.coil.coilID_mm = 29.2;
    cfg.coil.coilOD_mm = 45.8;
    cfg.coil.coilActiveLength_mm = 27.0;
    cfg.coil.coilRadialLayers = 16;
    cfg.coil.coilAxialTurnsPerLayer = 50;
    cfg.coil.magneticPeriod_m = 0.060;

    % Execution.
    % This machine is an 8-core / 16-thread Ryzen 7 5800H with 32 GB RAM.
    % Use one MATLAB worker per physical core by default. This is usually
    % faster and more stable for CPU-heavy ODE/load-search sweeps than
    % trying to use all 16 logical threads.
    cfg.execution = struct();
    cfg.execution.useParallel = true;
    cfg.execution.numWorkers = 8;
    cfg.execution.prebuildPdeCaches = true;

    % Set true only after a complete nominal sweep has produced
    % ../results/01_S1_linked_mass_sinusoid/scaled_sweep_results.csv. This reruns the top-candidate
    % sensitivity stage without repeating the 150-point nominal sweep.
    cfg.execution.sensitivityOnlyFromExistingResults = false;

    cfg.execution.printEvery = 10;
    cfg.execution.figureDPI = 250;

    % Candidate selection. Keep the sensitivity stage small by default. After a
    % complete nominal sweep, increase this value and set
    % cfg.execution.sensitivityOnlyFromExistingResults = true to run a larger
    % top-candidate sensitivity stage without repeating the nominal sweep.
    cfg.top = struct();
    cfg.top.nTopCandidates = 4;
    cfg.top.preferTargetMeetingDesigns = true;

    % Nominal validated parameters are overwritten by inherit_validated_parameters().
    cfg.validated = struct();
    cfg.validated.Rcoil_per_branch_Ohm = 10.2;
    cfg.validated.Rshunt_Ohm = 0.2;
    cfg.validated.RleadContact_Ohm = 0.0;
    cfg.validated.emScaleFactor = 0.951718469606969;
    cfg.validated.coilConnection = "parallel_exact";
    cfg.validated.pdeModelMode = "periodic_window";
    cfg.validated.c_visc_Ns_per_m = 3.40;
    cfg.validated.Fc_N = 0.95;
    cfg.validated.m_ref_kg = 6.5;
    cfg.validated.carriageLength_ref_m = 0.14;

    % Sensitivity cases. The nominal case must remain first.
    cfg.sensitivityCases = make_sensitivity_cases();
end

function cases = make_sensitivity_cases()
    cases = repmat(struct( ...
        'name', "", ...
        'emScaleMultiplier', 1.0, ...
        'cViscMultiplier', 1.0, ...
        'FcMultiplier', 1.0, ...
        'RcoilMultiplier', 1.0, ...
        'Fc_scaling_rule', "none"), 6, 1);

    cases(1).name = "nominal";

    cases(2).name = "low_EM_minus_5pct";
    cases(2).emScaleMultiplier = 0.95;

    cases(3).name = "high_mechanical_loss_plus_25pct";
    cases(3).cViscMultiplier = 1.25;
    cases(3).FcMultiplier = 1.25;

    cases(4).name = "friction_scales_with_mass";
    cases(4).Fc_scaling_rule = "proportional_to_mass";

    cases(5).name = "friction_scales_with_carriage_length";
    cases(5).Fc_scaling_rule = "proportional_to_carriage_length";

    cases(6).name = "combined_pessimistic";
    cases(6).emScaleMultiplier = 0.90;
    cases(6).cViscMultiplier = 1.50;
    cases(6).FcMultiplier = 1.50;
    cases(6).RcoilMultiplier = 1.10;
    cases(6).Fc_scaling_rule = "proportional_to_carriage_length";
end

function cfg = inherit_validated_parameters(cfg, emCalib, cvCalib)
    cfg.validated.Rcoil_per_branch_Ohm = getfield_default(emCalib, 'Rcoil_per_branch_Ohm', cfg.validated.Rcoil_per_branch_Ohm);
    cfg.validated.Rshunt_Ohm          = getfield_default(emCalib, 'Rshunt_Ohm', cfg.validated.Rshunt_Ohm);
    cfg.validated.RleadContact_Ohm    = getfield_default(emCalib, 'RleadContact_Ohm', cfg.validated.RleadContact_Ohm);
    cfg.validated.emScaleFactor       = getfield_default(emCalib, 'emScaleFactor', cfg.validated.emScaleFactor);

    if isfield(emCalib, 'coilConnection')
        cfg.validated.coilConnection = string(emCalib.coilConnection);
    end
    if isfield(emCalib, 'pdeModelMode')
        cfg.validated.pdeModelMode = string(emCalib.pdeModelMode);
    end

    cfg.validated.c_visc_Ns_per_m = getfield_default(cvCalib, 'c_visc_Ns_per_m', cfg.validated.c_visc_Ns_per_m);
    cfg.validated.Fc_N            = getfield_default(cvCalib, 'Fc_N', cfg.validated.Fc_N);
    cfg.validated.m_ref_kg        = getfield_default(cvCalib, 'm_kg', cfg.validated.m_ref_kg);
    cfg.validated.carriageLength_ref_m = cfg.design.prototypeCarriageLength_m;
end

%% ====================================================================
%%                         DESIGN / OPTIONS
%% ====================================================================

function design = make_design(cfg, nCoils, fn_Hz, sensCase)
    design = struct();
    design.nCoils = double(nCoils);
    design.fn_target_Hz = double(fn_Hz);

    design.carriageLength_m = carriage_length_from_ncoils(cfg, nCoils);
    design.m_kg = mass_from_ncoils(cfg, nCoils);
    design.endMargin_m = cfg.design.endMargin_m;
    design.k3_N_per_m3 = cfg.design.k3_N_per_m3;

    design.c_visc_Ns_per_m = cfg.validated.c_visc_Ns_per_m * sensCase.cViscMultiplier;
    design.Fc_N = cfg.validated.Fc_N * sensCase.FcMultiplier;
    design.Fc_scaling_rule = char(sensCase.Fc_scaling_rule);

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
            lower(string(cfg.validated.pdeModelMode)) == "periodic_window"
        design.coilCenterOffsets_m = fold_offsets_to_period(offsetsUnfolded_m, ...
            cfg.coil.magneticPeriod_m);
    end
    design.coilPolarity = make_alternating_polarity(nCoils);
end

function excitation = make_excitation(cfg)
    excitation = struct();
    excitation.mode = char(cfg.excitation.mode);
    excitation.A_base_m = cfg.excitation.A_base_m;
    excitation.T_base_s = cfg.excitation.T_base_s;
    excitation.R_load_search = cfg.excitation.R_load_search;
    excitation.R_load_range_Ohm = cfg.excitation.R_load_range_Ohm;
    excitation.R_load_Ohm = 9.8;  % ignored when R_load_search = true
end

function opt = make_opt(cfg, sensCase, design)
    opt = struct();
    opt.dt_s = cfg.numerics.dt_s;
    opt.nWarmupPeriods = cfg.numerics.nWarmupPeriods;
    opt.nSimPeriods = cfg.numerics.nSimPeriods;
    opt.vSmooth_mps = cfg.numerics.vSmooth_mps;

    opt.coilConnection = char(cfg.validated.coilConnection);
    opt.pdeModelMode = char(cfg.validated.pdeModelMode);
    opt.Rcoil_per_branch_Ohm = cfg.validated.Rcoil_per_branch_Ohm * sensCase.RcoilMultiplier;
    opt.Rshunt_Ohm = cfg.validated.Rshunt_Ohm;
    opt.RleadContact_Ohm = cfg.validated.RleadContact_Ohm;
    opt.emScaleFactor = cfg.validated.emScaleFactor * sensCase.emScaleMultiplier;

    % simulate_scaled_harvester.m normally re-reads the EM replay JSON if
    % opt.emCalibrationJsonPath points to a real file. Disable that here,
    % because this sweep has already inherited the validated parameters and
    % must be able to apply sensitivity multipliers to emScale/Rcoil.
    opt.emCalibrationJsonPath = fullfile(cfg.paths.outputDir, ...
        '__do_not_reapply_em_calibration__.json');

    opt.pdeFieldDir = cfg.paths.pdeFieldDir;
    opt.pdeFieldCsvPath = fullfile(cfg.paths.pdeFieldDir, 'field_PDE_case_A_coil_window.csv');
    opt.pdeFieldJsonPath = fullfile(cfg.paths.pdeFieldDir, 'field_PDE_case_A_coil_window.json');

    % IMPORTANT FOR PARFOR:
    % simulate_scaled_harvester.m writes the PDE lookup to a fixed filename
    % inside opt.pdeCacheFolder. Therefore this sweep must key the folder by
    % the coil layout. The layout is determined by nCoils for this design
    % family, while fn and sensitivity multipliers do not change the PDE
    % lookup. Shared per-N folders allow the caches to be prebuilt once before
    % parfor and then read by all workers without repeated rebuilds.
    opt.pdeCacheFolder = make_design_cache_folder(cfg.paths.pdeCacheFolder, design);

    opt.pdeLookupPointsPerPeriod = 1200;
    opt.forceRebuildPdeLookup = false;

    opt.packagingLimit_m = cfg.limits.packagingLimit_m;
    opt.targetPower_W = cfg.limits.targetPower_W;
    opt.maxCoilCurrent_A = cfg.limits.maxCoilCurrent_A;

    opt.m_ref_kg = cfg.validated.m_ref_kg;
    opt.carriageLength_ref_m = cfg.validated.carriageLength_ref_m;
    opt.Fc_ref_N = cfg.validated.Fc_N * sensCase.FcMultiplier;

    opt.figureDPI = cfg.execution.figureDPI;
end

function cacheFolder = make_design_cache_folder(cacheRoot, design)
    % Return a cache folder unique to the coil layout.
    % For this sweep, nCoils defines the folded offset vector and polarity.
    % Keeping one cache per N avoids two problems:
    %   1) workers overwriting each other when layouts differ;
    %   2) workers repeatedly rebuilding because a previous point used a
    %      different N in the same fixed cache file.
    nCoils = round(double(design.nCoils));
    cacheFolder = fullfile(cacheRoot, sprintf('cache_N%02d', nCoils));

    if ~exist(cacheFolder, 'dir')
        mkdir(cacheFolder);
    end
end

function prebuild_design_pde_caches(cfg, sensCase)
    % Build/load one PDE lookup for each coil count before parfor starts.
    % This makes the worker phase mostly read-only with respect to the PDE
    % cache and avoids repeated "Building PDE electromagnetic lookup" output.
    nList = unique(cfg.sweep.nCoilsGrid(:).');
    fprintf('Prebuilding/checking PDE caches for %d coil-count layouts before parfor...\n', numel(nList));

    tPre = tic;
    for kk = 1:numel(nList)
        nCoils = nList(kk);
        design = make_design(cfg, nCoils, cfg.sweep.fnGrid_Hz(1), sensCase);
        excitation = make_excitation(cfg);
        opt = make_opt(cfg, sensCase, design);

        excitation.R_load_search = false;
        excitation.R_load_range_Ohm = 9.8;
        excitation.R_load_Ohm = 9.8;
        opt.nWarmupPeriods = 1;
        opt.nSimPeriods = 1;

        fprintf('  PDE cache %2d/%2d: N=%d...\n', kk, numel(nList), nCoils);
        simulate_scaled_harvester(design, excitation, opt);
    end

    fprintf('PDE cache prebuild/check complete in %.1f s.\n', toc(tPre));
end

function L = carriage_length_from_ncoils(cfg, nCoils)
    L = cfg.design.coilActiveLength_m + ...
        (double(nCoils) - 1) * cfg.design.coilPitch_m + ...
        cfg.design.nonActiveStructureMargin_m;
    L = max(L, cfg.design.prototypeCarriageLength_m);
end

function m = mass_from_ncoils(cfg, nCoils)
    switch lower(string(cfg.design.massMode))
        case "constant"
            m = cfg.design.prototypeMass_kg;
        case "linked_to_coil_count"
            m = cfg.design.fixedMass_kg + double(nCoils) * cfg.design.massPerCoilModule_kg;
        otherwise
            error('Unknown cfg.design.massMode: %s', char(cfg.design.massMode));
    end
end

function offsets = make_coil_offsets(nCoils, pitch_m)
    offsets = ((1:double(nCoils)) - (double(nCoils) + 1)/2) * pitch_m;
end

function folded = fold_offsets_to_period(offsets, period_m)
    if ~isfinite(period_m) || period_m <= 0
        error('Cannot fold coil offsets: invalid magnetic period %.6g m.', period_m);
    end
    folded = offsets - period_m .* round(offsets ./ period_m);

    % Numerical cleanup only: avoid tiny values such as 6.9e-18 in cache
    % signatures and printed diagnostics.
    folded(abs(folded) < 1e-12) = 0;
end

function polarity = make_alternating_polarity(nCoils)
    polarity = ones(1, double(nCoils));
    polarity(2:2:end) = -1;
end

%% ====================================================================
%%                              RUNNERS
%% ====================================================================

function row = run_one_design_point(cfg, nCoils, fn_Hz, sensCase, idx, nTotal)
    design = make_design(cfg, nCoils, fn_Hz, sensCase);
    excitation = make_excitation(cfg);
    opt = make_opt(cfg, sensCase, design);

    try
        r = simulate_scaled_harvester(design, excitation, opt);
        row = pack_result_row(r, cfg, sensCase, idx, nTotal, "nominal_sweep", "");
    catch ME
        row = pack_failed_row(design, excitation, opt, cfg, sensCase, idx, nTotal, ...
            "nominal_sweep", ME.message);
    end
end

function row = run_candidate_sensitivity_point(cfg, candidateRow, sensCase, candidateIndex, sensitivityIndex, nTotal)
    nCoils = candidateRow.nCoils;
    fn_Hz  = candidateRow.fn_target_Hz;
    design = make_design(cfg, nCoils, fn_Hz, sensCase);
    excitation = make_excitation(cfg);
    opt = make_opt(cfg, sensCase, design);

    idx = (candidateIndex - 1) * numel(cfg.sensitivityCases) + sensitivityIndex;

    try
        r = simulate_scaled_harvester(design, excitation, opt);
        row = pack_result_row(r, cfg, sensCase, idx, nTotal, "candidate_sensitivity", candidateRow.candidateID);
    catch ME
        row = pack_failed_row(design, excitation, opt, cfg, sensCase, idx, nTotal, ...
            "candidate_sensitivity", ME.message);
        row.candidateID = candidateRow.candidateID;
    end
end

function row = pack_result_row(r, cfg, sensCase, idx, nTotal, sweepType, candidateID)
    d = r.design;
    row = base_row_template(d, r.excitation, r.opt, cfg, sensCase, idx, nTotal, sweepType, candidateID);

    row.status = string(r.status);
    row.message = string(r.message);
    row.Pavail_mean_W = r.Pavail_mean_W;
    row.Pavail_std_W = r.Pavail_std_W;
    row.Pbypass_mean_W = r.Pbypass_mean_W;
    row.Vload_rms_V = r.Vload_rms_V;
    row.Vload_peak_V = r.Vload_peak_V;
    row.Iload_rms_A = r.Iload_rms_A;
    row.Iload_peak_A = r.Iload_peak_A;
    row.Icoil_rms_A_max = r.Icoil_rms_A_max;
    row.qPeakToPeak_m = r.qPeakToPeak_m;
    row.qMin_m = r.qMin_m;
    row.qMax_m = r.qMax_m;
    row.c_em_eff_Ns_per_m = r.c_em_eff_Ns_per_m;
    row.c_coulomb_equiv_Ns_per_m = r.c_coulomb_equiv_Ns_per_m;
    row.c_total_eff_Ns_per_m = r.c_total_eff_Ns_per_m;
    row.zeta_eff = r.zeta_eff;
    row.Lrod_required_m = r.Lrod_required_m;
    row.rodLengthFeasible = logical(r.rodLengthFeasible);
    row.currentFeasible = logical(r.currentFeasible);
    row.qStopViolation = logical(r.qStopViolation);
    row.meetsTargetPower = logical(r.meetsTargetPower);
    row.feasible = logical(r.feasible);
    row.R_load_opt_Ohm = r.R_load_opt_Ohm;
    row.R_load_Ohm = r.R_load_Ohm;
end

function row = pack_failed_row(design, excitation, opt, cfg, sensCase, idx, nTotal, sweepType, message)
    row = base_row_template(design, excitation, opt, cfg, sensCase, idx, nTotal, sweepType, "");
    row.status = "failed";
    row.message = string(message);
end

function row = base_row_template(design, excitation, opt, cfg, sensCase, idx, nTotal, sweepType, candidateID)
    row = struct();
    row.index = double(idx);
    row.nTotal = double(nTotal);
    row.sweepType = string(sweepType);
    row.sensitivityCase = string(sensCase.name);
    row.candidateID = string(candidateID);

    row.status = "";
    row.message = "";

    row.nCoils = double(design.nCoils);
    row.fn_target_Hz = double(design.fn_target_Hz);
    row.m_kg = double(design.m_kg);
    row.carriageLength_m = double(design.carriageLength_m);
    row.endMargin_m = double(design.endMargin_m);
    row.k_eff_N_per_m = design.m_kg * (2*pi*design.fn_target_Hz)^2;
    row.k3_N_per_m3 = double(design.k3_N_per_m3);
    row.c_visc_Ns_per_m = double(design.c_visc_Ns_per_m);
    row.Fc_N_input = double(design.Fc_N);
    row.Fc_scaling_rule = string(design.Fc_scaling_rule);

    row.turnsPerCoil = double(design.turnsPerCoil);
    row.coilID_mm = double(design.coilID_mm);
    row.coilOD_mm = double(design.coilOD_mm);
    row.coilActiveLength_mm = double(design.coilActiveLength_mm);
    row.coilPitch_m = double(design.coilPitch_m);

    row.A_base_m = double(excitation.A_base_m);
    row.T_base_s = double(excitation.T_base_s);
    row.excitationLabel = string(cfg.excitation.label);

    row.Rcoil_per_branch_Ohm = double(opt.Rcoil_per_branch_Ohm);
    row.Rshunt_Ohm = double(opt.Rshunt_Ohm);
    row.emScaleFactor = double(opt.emScaleFactor);
    row.coilConnection = string(opt.coilConnection);
    row.pdeModelMode = string(opt.pdeModelMode);

    row.Pavail_mean_W = NaN;
    row.Pavail_std_W = NaN;
    row.Pbypass_mean_W = NaN;
    row.Vload_rms_V = NaN;
    row.Vload_peak_V = NaN;
    row.Iload_rms_A = NaN;
    row.Iload_peak_A = NaN;
    row.Icoil_rms_A_max = NaN;
    row.qPeakToPeak_m = NaN;
    row.qMin_m = NaN;
    row.qMax_m = NaN;
    row.c_em_eff_Ns_per_m = NaN;
    row.c_coulomb_equiv_Ns_per_m = NaN;
    row.c_total_eff_Ns_per_m = NaN;
    row.zeta_eff = NaN;
    row.Lrod_required_m = NaN;
    row.rodLengthFeasible = false;
    row.currentFeasible = false;
    row.qStopViolation = true;
    row.meetsTargetPower = false;
    row.feasible = false;
    row.R_load_opt_Ohm = NaN;
    row.R_load_Ohm = NaN;
end

%% ====================================================================
%%                         CANDIDATE SELECTION
%% ====================================================================

function topT = select_top_candidates(T, cfg)
    mBase = T.status == "ok" & T.feasible & isfinite(T.Pavail_mean_W);
    mTarget = mBase & T.meetsTargetPower;

    if cfg.top.preferTargetMeetingDesigns && any(mTarget)
        m = mTarget;
    else
        m = mBase;
        if ~any(mTarget)
            warning('No feasible design met %.2f W. Top candidates selected from feasible designs only.', cfg.limits.targetPower_W);
        end
    end

    if ~any(m)
        topT = table();
        return;
    end

    cand = T(m, :);
    cand = sortrows(cand, 'Pavail_mean_W', 'descend');
    nTop = min(cfg.top.nTopCandidates, height(cand));
    topT = cand(1:nTop, :);
    topT.candidateID = compose("C%02d", (1:nTop).');
    topT = movevars(topT, 'candidateID', 'Before', 1);
end

%% ====================================================================
%%                              PLOTS
%% ====================================================================

function plot_main_figures(T, cfg, outDir)
    N = cfg.sweep.nCoilsGrid(:);
    F = cfg.sweep.fnGrid_Hz(:);
    [Fgrid, Ngrid] = meshgrid(F, N);

    Pmap   = table_to_grid(T, 'Pavail_mean_W', cfg);
    Lmap   = table_to_grid(T, 'Lrod_required_m', cfg);
    Rmap   = table_to_grid(T, 'R_load_opt_Ohm', cfg);
    Feas   = table_to_grid(T, 'feasible', cfg) > 0;

    % --- Figure 1: feasible power map --------------------------------
    Pplot = Pmap;
    Pplot(~Feas) = NaN;
    fig = figure('Color','w', 'Name', 'Power map: Ncoil vs fn');
    ax = axes(fig);
    h = imagesc(ax, F, N, Pplot);
    set(ax, 'YDir', 'normal');
    set(h, 'AlphaData', isfinite(Pplot));
    ax.Color = [0.88 0.88 0.88];
    hold(ax, 'on');
    contour(ax, Fgrid, Ngrid, Pmap, [cfg.limits.targetPower_W cfg.limits.targetPower_W], ...
        'k', 'LineWidth', 1.5);
    contour(ax, Fgrid, Ngrid, Lmap, [cfg.limits.packagingLimit_m cfg.limits.packagingLimit_m], ...
        'k--', 'LineWidth', 1.2);
    plot_infeasible_marks(ax, F, N, Feas);
    xlabel(ax, 'target natural frequency f_n (Hz)');
    ylabel(ax, 'number of coils N_{coil}');
    title(ax, sprintf('Feasible available power, A = %.2f m, T = %.1f s', ...
        cfg.excitation.A_base_m, cfg.excitation.T_base_s));
    cb = colorbar(ax); ylabel(cb, 'mean available load power (W)');
    grid(ax, 'on');
    exportgraphics(fig, fullfile(outDir, 'fig_01_power_map_ncoils_fn.png'), 'Resolution', cfg.execution.figureDPI);
    close(fig);

    % --- Figure 2: required rod length / packaging map ----------------
    fig = figure('Color','w', 'Name', 'Required rod length map');
    ax = axes(fig);
    h = imagesc(ax, F, N, Lmap);
    set(ax, 'YDir', 'normal');
    set(h, 'AlphaData', isfinite(Lmap));
    ax.Color = [0.88 0.88 0.88];
    hold(ax, 'on');
    contour(ax, Fgrid, Ngrid, Lmap, [cfg.limits.packagingLimit_m cfg.limits.packagingLimit_m], ...
        'k', 'LineWidth', 1.5);
    contour(ax, Fgrid, Ngrid, Pmap, [cfg.limits.targetPower_W cfg.limits.targetPower_W], ...
        'k--', 'LineWidth', 1.2);
    plot_infeasible_marks(ax, F, N, Feas);
    xlabel(ax, 'target natural frequency f_n (Hz)');
    ylabel(ax, 'number of coils N_{coil}');
    title(ax, 'Required rod length and packaging limit');
    cb = colorbar(ax); ylabel(cb, 'required rod length (m)');
    grid(ax, 'on');
    exportgraphics(fig, fullfile(outDir, 'fig_02_required_rod_length_map.png'), 'Resolution', cfg.execution.figureDPI);
    close(fig);

    % --- Figure 3: Pareto plot ---------------------------------------
    m = T.status == "ok" & isfinite(T.Pavail_mean_W) & isfinite(T.Lrod_required_m);
    fig = figure('Color','w', 'Name', 'Pareto: power vs rod length');
    ax = axes(fig);
    scatter(ax, T.Lrod_required_m(m), T.Pavail_mean_W(m), ...
        20 + 3*T.nCoils(m), T.fn_target_Hz(m), 'filled', ...
        'MarkerFaceAlpha', 0.75, 'MarkerEdgeAlpha', 0.25);
    hold(ax, 'on');
    yline(ax, cfg.limits.targetPower_W, 'k--', 'LineWidth', 1.2);
    xline(ax, cfg.limits.packagingLimit_m, 'k--', 'LineWidth', 1.2);
    xlabel(ax, 'required rod length (m)');
    ylabel(ax, 'mean available load power (W)');
    title(ax, 'Power versus packaging cost');
    cb = colorbar(ax); ylabel(cb, 'target natural frequency f_n (Hz)');
    text(ax, 0.02, 0.98, 'marker size \propto N_{coil}', ...
        'Units', 'normalized', 'VerticalAlignment', 'top', ...
        'BackgroundColor', 'w', 'Margin', 4);
    grid(ax, 'on');
    exportgraphics(fig, fullfile(outDir, 'fig_03_pareto_power_vs_rod_length.png'), 'Resolution', cfg.execution.figureDPI);
    close(fig);

    % --- Figure 4: optimal external load map -------------------------
    Rplot = log10(Rmap);
    Rplot(~Feas) = NaN;
    fig = figure('Color','w', 'Name', 'Optimal load map');
    ax = axes(fig);
    h = imagesc(ax, F, N, Rplot);
    set(ax, 'YDir', 'normal');
    set(h, 'AlphaData', isfinite(Rplot));
    ax.Color = [0.88 0.88 0.88];
    hold(ax, 'on');
    contour(ax, Fgrid, Ngrid, Pmap, [cfg.limits.targetPower_W cfg.limits.targetPower_W], ...
        'k', 'LineWidth', 1.4);
    plot_infeasible_marks(ax, F, N, Feas);
    xlabel(ax, 'target natural frequency f_n (Hz)');
    ylabel(ax, 'number of coils N_{coil}');
    title(ax, 'Load resistance selected by per-design optimisation');
    cb = colorbar(ax); ylabel(cb, 'log_{10}(R_{load,opt} / \Omega)');
    grid(ax, 'on');
    exportgraphics(fig, fullfile(outDir, 'fig_04_optimal_load_resistance_map.png'), 'Resolution', cfg.execution.figureDPI);
    close(fig);
end

function plot_debug_figures(T, cfg, outDir)
    N = cfg.sweep.nCoilsGrid(:);
    F = cfg.sweep.fnGrid_Hz(:);
    [Fgrid, Ngrid] = meshgrid(F, N); %#ok<ASGLU>

    save_map(T, cfg, outDir, 'Icoil_rms_A_max', 'fig_debug_current_map.png', ...
        'Per-coil RMS current', 'I_{coil,rms,max} (A)');
    save_map(T, cfg, outDir, 'Vload_rms_V', 'fig_debug_voltage_map.png', ...
        'Load RMS voltage', 'V_{load,rms} (V)');
    save_map(T, cfg, outDir, 'qPeakToPeak_m', 'fig_debug_stroke_map.png', ...
        'Carriage peak-to-peak stroke', 'q_{pp} (m)');
    save_map(T, cfg, outDir, 'zeta_eff', 'fig_debug_damping_map.png', ...
        'Effective damping ratio', '\zeta_{eff} (-)');
    save_map(T, cfg, outDir, 'k_eff_N_per_m', 'fig_debug_required_stiffness_map.png', ...
        'Required effective linear stiffness', 'k_{eff} (N/m)');

    % Feasibility flag map: 0 = failed/infeasible, 1 = feasible, 2 = feasible + target.
    Feas = table_to_grid(T, 'feasible', cfg) > 0;
    Target = table_to_grid(T, 'meetsTargetPower', cfg) > 0;
    flagMap = zeros(numel(N), numel(F));
    flagMap(Feas) = 1;
    flagMap(Feas & Target) = 2;

    fig = figure('Color','w', 'Name', 'Feasibility flags');
    ax = axes(fig);
    imagesc(ax, F, N, flagMap);
    set(ax, 'YDir', 'normal');
    xlabel(ax, 'target natural frequency f_n (Hz)');
    ylabel(ax, 'number of coils N_{coil}');
    title(ax, 'Feasibility flags: 0=infeasible, 1=feasible, 2=feasible and >= target');
    cb = colorbar(ax); ylabel(cb, 'flag');
    set_color_limits(ax, [0 2]);
    grid(ax, 'on');
    exportgraphics(fig, fullfile(outDir, 'fig_debug_feasibility_flags.png'), 'Resolution', cfg.execution.figureDPI);
    close(fig);
end

function save_map(T, cfg, outDir, valueName, fileName, plotTitle, cbarLabel)
    N = cfg.sweep.nCoilsGrid(:);
    F = cfg.sweep.fnGrid_Hz(:);
    M = table_to_grid(T, valueName, cfg);
    fig = figure('Color','w', 'Name', plotTitle);
    ax = axes(fig);
    h = imagesc(ax, F, N, M);
    set(ax, 'YDir', 'normal');
    set(h, 'AlphaData', isfinite(M));
    ax.Color = [0.88 0.88 0.88];
    xlabel(ax, 'target natural frequency f_n (Hz)');
    ylabel(ax, 'number of coils N_{coil}');
    title(ax, plotTitle);
    cb = colorbar(ax); ylabel(cb, cbarLabel);
    grid(ax, 'on');
    exportgraphics(fig, fullfile(outDir, fileName), 'Resolution', cfg.execution.figureDPI);
    close(fig);
end

function plot_candidate_sensitivity(sensT, cfg, outDir)
    if isempty(sensT); return; end

    candIDs = unique(sensT.candidateID, 'stable');
    caseNames = string({cfg.sensitivityCases.name});
    P = NaN(numel(candIDs), numel(caseNames));

    for i = 1:numel(candIDs)
        for j = 1:numel(caseNames)
            m = sensT.candidateID == candIDs(i) & sensT.sensitivityCase == caseNames(j);
            if any(m)
                P(i,j) = sensT.Pavail_mean_W(find(m, 1, 'first'));
            end
        end
    end

    fig = figure('Color','w', 'Name', 'Candidate sensitivity');
    ax = axes(fig);
    bar(ax, P, 'grouped');
    hold(ax, 'on');
    yline(ax, cfg.limits.targetPower_W, 'k--', 'LineWidth', 1.2);
    grid(ax, 'on');
    xlabel(ax, 'candidate design');
    ylabel(ax, 'mean available load power (W)');
    title(ax, 'Sensitivity of selected scaled candidates');
    xticks(ax, 1:numel(candIDs));
    xticklabels(ax, candIDs);
    legend(ax, caseNames, 'Location', 'bestoutside', 'Interpreter', 'none');
    exportgraphics(fig, fullfile(outDir, 'fig_05_candidate_sensitivity.png'), 'Resolution', cfg.execution.figureDPI);
    close(fig);
end

function write_representative_timeseries(topT, sensT, cfg, outDir)
    if isempty(topT); return; end

    % Choose the candidate with the best worst-case power across sensitivity
    % cases. If sensitivity failed for some reason, fall back to the best
    % nominal top candidate.
    chosenID = topT.candidateID(1);
    if ~isempty(sensT)
        candIDs = unique(sensT.candidateID, 'stable');
        worstP = NaN(numel(candIDs), 1);
        for i = 1:numel(candIDs)
            m = sensT.candidateID == candIDs(i) & sensT.status == "ok" & isfinite(sensT.Pavail_mean_W);
            if any(m)
                worstP(i) = min(sensT.Pavail_mean_W(m));
            end
        end
        [~, idxBest] = max(worstP);
        if isfinite(worstP(idxBest))
            chosenID = candIDs(idxBest);
        end
    end

    row = topT(topT.candidateID == chosenID, :);
    if isempty(row); row = topT(1,:); end

    sensCase = cfg.sensitivityCases(1); % nominal trace for the chosen candidate
    design = make_design(cfg, row.nCoils(1), row.fn_target_Hz(1), sensCase);
    excitation = make_excitation(cfg);
    opt = make_opt(cfg, sensCase, design);
    r = simulate_scaled_harvester(design, excitation, opt);

    t = r.t_s(:);
    if isfield(r, 'y_base_m') && numel(r.y_base_m) == numel(t)
        y = r.y_base_m(:);
    else
        y = cfg.excitation.A_base_m .* sin(2*pi.*t./cfg.excitation.T_base_s);
    end

    TS = table(t, y, r.q_m(:), r.qdot_mps(:), r.Vload_V(:), r.Iload_A(:), r.Pavail_W(:), ...
        'VariableNames', {'t_s','base_y_m','q_m','qdot_mps','Vload_V','Iload_A','Pavail_W'});
    writetable(TS, fullfile(outDir, 'representative_scaled_candidate_timeseries.csv'));

    fig = figure('Color','w', 'Name', 'Representative scaled candidate time series');
    tl = tiledlayout(fig, 2, 1, 'TileSpacing', 'compact');

    ax1 = nexttile(tl);
    plot(ax1, t, y, 'k-', 'LineWidth', 1.0, 'DisplayName', 'base input');
    hold(ax1, 'on');
    plot(ax1, t, r.q_m, 'LineWidth', 1.1, 'DisplayName', 'simulated carriage');
    grid(ax1, 'on');
    ylabel(ax1, 'displacement (m)');
    title(ax1, sprintf('Representative candidate %s: N=%d, f_n=%.3f Hz, R_{load}=%.3g \Omega', ...
        char(chosenID), row.nCoils(1), row.fn_target_Hz(1), r.R_load_opt_Ohm));
    legend(ax1, 'Location', 'best');

    ax2 = nexttile(tl);
    plot(ax2, t, r.Pavail_W, 'LineWidth', 1.0);
    grid(ax2, 'on');
    xlabel(ax2, 'time (s)');
    ylabel(ax2, 'available load power (W)');
    title(ax2, sprintf('Mean available load power = %.3g W', r.Pavail_mean_W));

    exportgraphics(fig, fullfile(outDir, 'fig_06_representative_scaled_timeseries.png'), 'Resolution', cfg.execution.figureDPI);
    close(fig);
end

function plot_infeasible_marks(ax, F, N, Feas)
    [rr, cc] = find(~Feas);
    if isempty(rr); return; end
    scatter(ax, F(cc), N(rr), 20, 'kx', 'LineWidth', 0.8);
end

function M = table_to_grid(T, valueName, cfg)
    N = cfg.sweep.nCoilsGrid(:);
    F = cfg.sweep.fnGrid_Hz(:);
    M = NaN(numel(N), numel(F));
    for i = 1:height(T)
        ni = find(N == T.nCoils(i), 1, 'first');
        fi = find(abs(F - T.fn_target_Hz(i)) < 1e-12, 1, 'first');
        if isempty(ni) || isempty(fi); continue; end
        val = T.(valueName)(i);
        if islogical(val)
            M(ni,fi) = double(val);
        else
            M(ni,fi) = double(val);
        end
    end
end


function set_color_limits(ax, lims)
    % MATLAB has moved from caxis to clim, but keeping this wrapper avoids
    % version-specific edits if the script is run on an older installation.
    try
        clim(ax, lims);
    catch
        caxis(ax, lims);
    end
end

%% ====================================================================
%%                             SUMMARY
%% ====================================================================

function summary = build_summary_struct(T, topT, sensT, cfg, elapsed_s)
    summary = struct();
    summary.created = char(datetime('now'));
    summary.elapsed_s = elapsed_s;
    summary.outputFolder = cfg.paths.outputDir;
    summary.excitation = cfg.excitation;
    summary.nSweepPoints = height(T);
    summary.nStatusOk = nnz(T.status == "ok");
    summary.nFeasible = nnz(T.feasible);
    summary.nFeasibleMeetingTarget = nnz(T.feasible & T.meetsTargetPower);
    summary.targetPower_W = cfg.limits.targetPower_W;
    summary.packagingLimit_m = cfg.limits.packagingLimit_m;
    summary.maxCoilCurrent_A = cfg.limits.maxCoilCurrent_A;
    summary.validated = cfg.validated;

    m = T.status == "ok" & isfinite(T.Pavail_mean_W);
    if any(m)
        [bestP, idxLocal] = max(T.Pavail_mean_W(m));
        idxAll = find(m);
        idxBest = idxAll(idxLocal);
        summary.bestNominalPower_W = bestP;
        summary.bestNominal_nCoils = T.nCoils(idxBest);
        summary.bestNominal_fn_Hz = T.fn_target_Hz(idxBest);
        summary.bestNominal_Lrod_m = T.Lrod_required_m(idxBest);
        summary.bestNominal_feasible = T.feasible(idxBest);
    else
        summary.bestNominalPower_W = NaN;
    end

    summary.nTopCandidates = height(topT);
    summary.nSensitivityRows = height(sensT);
end

function exportCfg = make_config_export(cfg)
    exportCfg = cfg;
    % Function handles are not used in cfg, but paths as strings/chars are
    % all JSON-safe. This wrapper exists so future non-JSON fields can be
    % stripped in one place.
end

function print_header(cfg, emCalib, cvCalib)
    fprintf('\n==================== SCALED DESIGN SWEEP ====================\n');
    fprintf('Script folder       : %s\n', cfg.paths.scriptDir);
    fprintf('Output folder       : %s\n', cfg.paths.outputDir);
    fprintf('PDE field folder    : %s\n', cfg.paths.pdeFieldDir);
    fprintf('\nInherited validation parameters:\n');
    fprintf('  EM replay runs                  : %d\n', getfield_default(emCalib, 'nRuns', NaN));
    fprintf('  Coupled validation runs          : %d\n', getfield_default(cvCalib, 'nRuns', NaN));
    fprintf('  Rcoil per branch                 : %.4g Ohm\n', cfg.validated.Rcoil_per_branch_Ohm);
    fprintf('  emScaleFactor                    : %.5f\n', cfg.validated.emScaleFactor);
    fprintf('  c_visc                           : %.4g N s/m\n', cfg.validated.c_visc_Ns_per_m);
    fprintf('  Fc                               : %.4g N\n', cfg.validated.Fc_N);
    fprintf('  coil connection                  : %s\n', char(cfg.validated.coilConnection));
    fprintf('  PDE mode                         : %s\n', char(cfg.validated.pdeModelMode));
    fprintf('\nScope reminder: imposed base motion only; no buoy hydrodynamic feedback.\n');
    fprintf('==============================================================\n\n');
end


function check_validated_parameter_consistency(cfg)
    % Guard against accidentally using a stale coupled-validation summary
    % generated before the cycle-resolved loss parameters were locked.
    FcExpected = 0.95;
    cExpected  = 3.40;
    if abs(cfg.validated.Fc_N - FcExpected) > 0.20 || ...
            abs(cfg.validated.c_visc_Ns_per_m - cExpected) > 0.50
        warning(['Inherited friction parameters differ substantially from ' ...
                 'the cycle-resolved baseline (Fc=%.2f N, c_visc=%.2f N s/m). ' ...
                 'Got Fc=%.4g N and c_visc=%.4g N s/m. Re-run ' ...
                 'validate_coupled_model.m with the cycle-resolved values ' ...
                 'to regenerate:\n  %s'], ...
                 FcExpected, cExpected, cfg.validated.Fc_N, ...
                 cfg.validated.c_visc_Ns_per_m, cfg.paths.coupledSummaryJson);
    end
end

function print_offset_strategy(cfg)
    if lower(string(cfg.validated.pdeModelMode)) ~= "periodic_window"
        fprintf('Coil-offset strategy: full-rod mode; physical coil offsets are not folded.\n');
        return;
    end

    nMin = cfg.sweep.nCoilsGrid(1);
    nMax = cfg.sweep.nCoilsGrid(end);
    offMin = make_coil_offsets(nMin, cfg.design.coilPitch_m);
    offMax = make_coil_offsets(nMax, cfg.design.coilPitch_m);

    if cfg.design.foldCoilOffsetsForPeriodicPde
        foldMin = fold_offsets_to_period(offMin, cfg.coil.magneticPeriod_m);
        foldMax = fold_offsets_to_period(offMax, cfg.coil.magneticPeriod_m);
        fprintf(['Coil-offset strategy: periodic-window PDE lookup with offsets ' ...
                 'folded modulo %.1f mm.\n'], 1e3*cfg.coil.magneticPeriod_m);
        fprintf('  N=%d physical offset span: %.1f to %.1f mm; PDE offsets: %.1f to %.1f mm.\n', ...
            nMin, 1e3*min(offMin), 1e3*max(offMin), 1e3*min(foldMin), 1e3*max(foldMin));
        fprintf('  N=%d physical offset span: %.1f to %.1f mm; PDE offsets: %.1f to %.1f mm.\n', ...
            nMax, 1e3*min(offMax), 1e3*max(offMax), 1e3*min(foldMax), 1e3*max(foldMax));
    else
        warning(['Periodic-window PDE mode is active, but coil-offset folding is disabled. ' ...
                 'Large Ncoil values may fail with "PDE field map too small" unless the ' ...
                 'field export covers the full physical coil span.']);
    end
end

function print_failure_summary(T)
    nFailed = nnz(T.status == "failed");
    if nFailed == 0
        fprintf('Nominal sweep failure summary: 0 failed design points.\n\n');
        return;
    end

    nPde = nnz(T.status == "failed" & contains(T.message, "PDE field map too small"));
    fprintf('Nominal sweep failure summary: %d/%d failed design points.\n', nFailed, height(T));
    fprintf('  PDE field-map extent failures: %d\n', nPde);
    if nPde > 0
        fprintf(['  These failures usually mean coil offsets were not folded for a ' ...
                 'periodic-window PDE field map, or the field export is too narrow.\n']);
    end
    fprintf('\n');
end

%% ====================================================================
%%                              HELPERS
%% ====================================================================

function tf = should_print_progress(nDone, nTotal, printEvery)
    if isempty(printEvery) || ~isfinite(printEvery) || printEvery < 1
        printEvery = 1;
    end
    printEvery = max(1, floor(double(printEvery)));
    tf = (mod(nDone, printEvery) == 0) || (nDone == nTotal);
end

function S = read_json_file(path)
    txt = fileread(path);
    S = jsondecode(txt);
end

function write_text_file(path, txt)
    fid = fopen(path, 'w');
    if fid < 0
        error('Could not open file for writing: %s', path);
    end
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

function pool = ensure_parallel_pool(cfg)
    if ~parallel_available()
        error('Parallel Computing Toolbox is not available.');
    end

    requestedWorkers = cfg.execution.numWorkers;
    if isempty(requestedWorkers) || ~isfinite(requestedWorkers) || requestedWorkers < 1
        requestedWorkers = feature('numcores');
    end
    requestedWorkers = max(1, floor(double(requestedWorkers)));

    cluster = parcluster('local');
    requestedWorkers = min(requestedWorkers, cluster.NumWorkers);

    pool = gcp('nocreate');
    if isempty(pool)
        fprintf('Starting local parallel pool with %d workers...\n', requestedWorkers);
        tPool = tic;
        pool = parpool(cluster, requestedWorkers);
        fprintf('Parallel pool ready in %.1f s.\n', toc(tPool));
    elseif pool.NumWorkers ~= requestedWorkers
        fprintf('Restarting parallel pool: existing %d workers, requested %d workers.\n', ...
            pool.NumWorkers, requestedWorkers);
        delete(pool);
        fprintf('Starting local parallel pool with %d workers...\n', requestedWorkers);
        tPool = tic;
        pool = parpool(cluster, requestedWorkers);
        fprintf('Parallel pool ready in %.1f s.\n', toc(tPool));
    end
end

function ok = parallel_available()
    ok = false;
    try
        ok = logical(license('test', 'Distrib_Computing_Toolbox')) && ...
             ~isempty(ver('parallel'));
    catch
        ok = false;
    end
end
