function run_02_replay_em_validation()
%% run_02_replay_em_validation.m
% =====================================================================
% Prescribed-motion electromagnetic replay validation.
%
% Replays measured carriage motion q(t) through the PDE-derived K(q)
% lookup to predict bypass-path power, then compares the predicted mean
% power against the measured bypass-path power from the generator-monitor
% CSV files.
%
% Workflow:
%   PARTITION   Random 80/20 train/holdout split with fixed seed.
%   PASS 1      Fit one magnetic phase offset per run with emScale = 1.
%   DERIVE      Use the circular mean of training-run phase offsets as
%               the global phase.
%   PASS 2      Re-predict all runs using the global phase.
%   SCALE       Fit one global EM scale factor on training runs only,
%               then apply it to all runs (train + holdout).
%
% Outputs:
%   results/00_model_calibration/01_em_replay/em_replay_results.csv
%   results/00_model_calibration/01_em_replay/em_replay_calibration.json
%   results/00_model_calibration/01_em_replay/em_replay_calibration.mat
%   results/00_model_calibration/01_em_replay/fig_predicted_vs_measured.png
%   results/00_model_calibration/01_em_replay/fig_ratio_by_load.png
%   results/00_model_calibration/01_em_replay/fig_ratio_by_period.png
%
% Required folder layout:
%   ch08_ch09_system_model_and_scaling/
%       matlab/model_calibration/run_02_replay_em_validation.m
%       matlab/simulator/helpers/
%           discover_runs.m
%           read_run_signals.m
%           pde_build_lookup.m
%           pde_electrical_model.m
%       data/pde_fields/
%           field_PDE_case_A_coil_window.csv
%           field_PDE_case_A_coil_window.json
%           field_PDE_case_A_full_rod.csv
%           field_PDE_case_A_full_rod.json
%       output_pde_cache/
%
%   The cleaned experiment logs are read from the repository-level
%   experimental_data/ folder (resolved automatically; see
%   resolve_experimental_data_dir.m).
% =====================================================================

close all; clc;

scriptDir = fileparts(mfilename('fullpath'));
addpath(fullfile(scriptDir, '..', 'simulator', 'helpers'), '-begin');

%% ============================== OPTIONS =============================
opt = struct();

% --- Output --------------------------------------------------------
opt.outputFolder              = fullfile('..', '..', 'results', '00_model_calibration', '01_em_replay');
opt.figureDPI                 = 250;

% --- Run discovery / selection -------------------------------------
opt.cleanExperimentsDir       = resolve_experimental_data_dir(scriptDir);
opt.groupsToInclude           = ["steady_state_resonance" ...
                                 "amplitude_sweep" ...
                                 "frequency_sweep" ...
                                 "frequency_sweep_same_amplitude"];

opt.includePathContains       = strings(0,1);
opt.excludePathContains       = strings(0,1);
opt.loadsToInclude_Ohm        = [];
opt.periodsToInclude_s        = [];
opt.amplitudesToInclude_m     = [];
opt.loadTol_Ohm               = 0.30;
opt.periodTol_s               = 0.06;
opt.amplitudeTol_m            = 0.03;
opt.defaultLoad_Ohm           = 9.8;
opt.maxRunsPerCase            = Inf;

% --- Train / holdout split -----------------------------------------
% Set holdoutFraction = 0 to calibrate on all runs.
opt.holdoutFraction           = 0.20;
opt.holdoutRandomSeed         = 42;

% --- Signal processing ---------------------------------------------
opt.resampleDt_s              = [];
opt.qSmoothingWindow_s        = 0.060;
opt.trimFirstCycles           = 1.0;
opt.trimEndCycles             = 0.10;
opt.minimumSamplesAfterTrim   = 50;

% --- PDE field map -------------------------------------------------
opt.pdeFieldDir               = fullfile(scriptDir, '..', '..', 'data', 'pde_fields');
opt.pdeModelMode              = "periodic_window";   % "periodic_window" or "full_rod"
opt.pdeLookupPointsPerPeriod  = 1200;
opt.pdeCacheFolder            = fullfile(scriptDir, '..', '..', 'results', '00_model_calibration', 'pde_cache');
opt.forceRebuildPdeLookup     = false;

% Full-rod settings, only used if opt.pdeModelMode = "full_rod"
opt.fullRodEquilibriumZ_m     = 0.73;
opt.fullRodQPositiveDirection = +1;
opt.fullRodQMin_m             = -0.66;
opt.fullRodQMax_m             =  0.21;
opt.fullRodLookupStep_m       = 1e-4;
opt.fullRodLookupMargin_m     = 0.015;

% --- Electrical model ----------------------------------------------
opt.coilConnection            = "parallel_exact";    % parallel_exact | parallel_simplified | series

% --- Phase-fit grid ------------------------------------------------
opt.phaseFitGridN             = 181;

%% ====================== PROTOTYPE PARAMETERS ========================
p = struct();

p.nCoils                  = 3;
p.turnsPerCoil            = 800;
p.coilID_mm               = 29.2;
p.coilOD_mm               = 45.8;
p.coilActiveLength_mm     = 27.0;
p.coilCenterOffsets_m     = [-0.030, 0.000, +0.030];
p.coilPolarity            = [1, -1, 1];

p.coilRadialLayers        = 16;
p.coilAxialTurnsPerLayer  = 50;
p.magneticPeriod_m        = 0.060;

% Electrical resistances used by the replay model
p.Rparallel_measured_Ohm  = 3.4;
p.Rcoil_Ohm               = p.nCoils * p.Rparallel_measured_Ohm;
p.Rshunt_Ohm              = 0.20;
p.RleadContact_Ohm        = 0.0;

%% ============================== SETUP ===============================
outDir = fullfile(scriptDir, opt.outputFolder);
if ~exist(outDir, 'dir')
    mkdir(outDir);
end

fprintf('\nEM replay validation\n');
fprintf('  script folder       : %s\n', scriptDir);
fprintf('  data folder         : %s\n', opt.cleanExperimentsDir);
fprintf('  PDE export folder   : %s\n', opt.pdeFieldDir);
fprintf('  output folder       : %s\n', outDir);
fprintf('  coil connection     : %s\n', opt.coilConnection);
fprintf('  Rcoil per branch    : %.4g Ohm\n', p.Rcoil_Ohm);
fprintf('  Rparallel bank      : %.4g Ohm\n', p.Rparallel_measured_Ohm);
fprintf('  Rshunt              : %.4g Ohm\n', p.Rshunt_Ohm);
fprintf('  holdout fraction    : %.2f  (seed = %d)\n\n', ...
    opt.holdoutFraction, opt.holdoutRandomSeed);

[csvPath, jsonPath] = find_pde_field_files(opt.pdeFieldDir, opt.pdeModelMode);
opt.pdeFieldCsvPath  = csvPath;
opt.pdeFieldJsonPath = jsonPath;

fprintf('PDE field CSV:\n  %s\n', csvPath);
fprintf('PDE model mode: %s\n\n', opt.pdeModelMode);

p.lookup = pde_build_lookup(csvPath, jsonPath, p, opt);

runs = discover_runs(opt.cleanExperimentsDir, opt);
if isempty(runs)
    error('No runs found. Check opt.cleanExperimentsDir and opt.groupsToInclude.');
end

nRuns = numel(runs);

[trainMask, holdoutMask] = partition_runs(nRuns, ...
                                          opt.holdoutFraction, ...
                                          opt.holdoutRandomSeed);

fprintf('Discovered %d runs.\n', nRuns);
fprintf('Train / holdout      : %d / %d\n', nnz(trainMask), nnz(holdoutMask));

% Print which runs went to holdout for traceability
if any(holdoutMask)
    fprintf('Holdout runs:\n');
    holdoutIdx = find(holdoutMask);
    for k = 1:numel(holdoutIdx)
        fprintf('  [%2d] %s\n', holdoutIdx(k), runs(holdoutIdx(k)).relPath);
    end
end
fprintf('\n');

%% ============================== PASS 1 ==============================
cache             = cell(nRuns, 1);
pass1Phase_m      = NaN(nRuns,1);
pass1PpredMean_W  = NaN(nRuns,1);
pass1PmeasMean_W  = NaN(nRuns,1);

offsetGrid = linspace(-p.magneticPeriod_m/2, ...
                       p.magneticPeriod_m/2, ...
                       opt.phaseFitGridN);

fprintf('--- PASS 1: per-run phase fit ----------------------------\n');
for i = 1:nRuns
    r = runs(i);

    sig = read_run_signals(r, opt);
    if ~sig.hasMeasuredPower
        warning('No measured power column, skipping: %s', r.relPath);
        continue;
    end

    bestPhase = fit_phase_offset(sig, p, opt, offsetGrid);
    Ppred = predict_power(sig, p, opt, bestPhase, 1.0);

    cache{i}             = sig;
    pass1Phase_m(i)      = bestPhase;
    pass1PpredMean_W(i)  = mean(Ppred, 'omitnan');
    pass1PmeasMean_W(i)  = mean(sig.P_meas, 'omitnan');

    if trainMask(i); tag = "train"; else; tag = "holdout"; end
    fprintf('[%3d/%3d %-7s] %s  phase=%+6.2f mm  Pmeas=%.4g W  Ppred=%.4g W\n', ...
        i, nRuns, tag, r.relPath, 1e3*bestPhase, ...
        pass1PmeasMean_W(i), pass1PpredMean_W(i));
end

%% ===================== DERIVE CALIBRATION (TRAIN ONLY) ==============
phaseGood = isfinite(pass1Phase_m) & trainMask;
if nnz(phaseGood) < 1
    error('Pass 1 produced no usable training runs.');
end

phaseGlobal_m = circular_mean_phase(pass1Phase_m(phaseGood), p.magneticPeriod_m);

fprintf('\nGlobal phase offset (train only): %+.3f mm  (n = %d)\n', ...
    1e3*phaseGlobal_m, nnz(phaseGood));

%% ============================== PASS 2 ==============================
fprintf('\n--- PASS 2: fixed global phase, global EM scale -----------\n');
results = init_results_table(nRuns);

for i = 1:nRuns
    r = runs(i);
    sig = cache{i};

    results = fill_run_metadata(results, i, r, p);

    if isempty(sig)
        results.status(i) = "failed_pass1";
        continue;
    end

    [Ppred, elec] = predict_power(sig, p, opt, phaseGlobal_m, 1.0);

    results = fill_run_results(results, i, sig, Ppred, elec, ...
                               phaseGlobal_m, 1.0);
end

% Tag train/holdout split in the results table
results.split = repmat("", nRuns, 1);
results.split(trainMask) = "train";
results.split(holdoutMask) = "holdout";

% Derive emScale from training runs only
m_train_ok = results.status == "ok" & trainMask;
xMeas = results.Pmeas_mean_W(m_train_ok);
yPred = results.Ppred_unscaled_mean_W(m_train_ok);
denom = sum(yPred.^2, 'omitnan');

if denom > eps
    alpha = sum(xMeas .* yPred, 'omitnan') / denom;
    emScale = sqrt(max(alpha, 0));
else
    emScale = 1.0;
end

% Apply emScale uniformly to all successful runs (train + holdout)
m_all_ok = results.status == "ok";
results.emScaleFactorApplied(m_all_ok) = emScale;
results.Ppred_mean_W(m_all_ok)         = emScale^2 * results.Ppred_unscaled_mean_W(m_all_ok);
results.Pmean_error_W(m_all_ok)        = results.Ppred_mean_W(m_all_ok) - results.Pmeas_mean_W(m_all_ok);
results.Pmean_ratio_pred_over_meas(m_all_ok) = ...
    results.Ppred_mean_W(m_all_ok) ./ results.Pmeas_mean_W(m_all_ok);

fprintf('Derived global EM scale factor (train only): %.5f  (n = %d)\n', ...
    emScale, nnz(m_train_ok));

%% =========================== WRITE OUTPUTS ==========================
calib = build_calibration_struct(p, opt, phaseGlobal_m, emScale, ...
                                 pass1Phase_m, pass1PpredMean_W, ...
                                 pass1PmeasMean_W, results, ...
                                 trainMask, holdoutMask);

resultsPath = fullfile(outDir, 'em_replay_results.csv');
jsonPathOut = fullfile(outDir, 'em_replay_calibration.json');
matPathOut  = fullfile(outDir, 'em_replay_calibration.mat');

writetable(results, resultsPath);

fid = fopen(jsonPathOut, 'w');
fprintf(fid, '%s', jsonencode(calib, 'PrettyPrint', true));
fclose(fid);

save(matPathOut, 'calib');

plot_predicted_vs_measured(results, outDir, opt);

plot_ratio_by_key(results, "load_Ohm", "load resistance (Ohm)", ...
    sprintf('Mean-power ratio by load resistance (emScale = %.3f)', emScale), ...
    fullfile(outDir, 'fig_ratio_by_load.png'), opt);

plot_ratio_by_key(results, "period_s", "forcing period (s)", ...
    sprintf('Mean-power ratio by forcing period (emScale = %.3f)', emScale), ...
    fullfile(outDir, 'fig_ratio_by_period.png'), opt);

print_summary(calib);

fprintf('\nOutputs:\n');
fprintf('  %s\n', resultsPath);
fprintf('  %s\n', jsonPathOut);
fprintf('  %s\n', matPathOut);
fprintf('  %s\n', fullfile(outDir, 'fig_predicted_vs_measured.png'));
fprintf('  %s\n', fullfile(outDir, 'fig_ratio_by_load.png'));
fprintf('  %s\n', fullfile(outDir, 'fig_ratio_by_period.png'));
fprintf('\nDone.\n');

end

%% ====================================================================
%%                          LOCAL FUNCTIONS
%% ====================================================================

function [trainMask, holdoutMask] = partition_runs(n, holdoutFraction, seed)
    if holdoutFraction <= 0
        trainMask   = true(n,1);
        holdoutMask = false(n,1);
        return;
    end

    rng(seed);
    nHoldout = max(1, round(n * holdoutFraction));
    perm = randperm(n);
    holdoutIdx = perm(1:nHoldout);

    trainMask = true(n,1);
    trainMask(holdoutIdx) = false;
    holdoutMask = ~trainMask;
end


function bestPhase = fit_phase_offset(sig, p, opt, offsetGrid)
    score = inf(size(offsetGrid));

    for i = 1:numel(offsetGrid)
        Ppred = predict_power(sig, p, opt, offsetGrid(i), 1.0);
        good = isfinite(Ppred) & isfinite(sig.P_meas);
        if nnz(good) > 10
            score(i) = mean((Ppred(good) - sig.P_meas(good)).^2);
        end
    end

    [~, idx] = min(score);
    bestPhase = offsetGrid(idx);
end


function [Ppred, elec] = predict_power(sig, p, opt, phaseOffset_m, emScale)
    pp = p;
    pp.load_Ohm = sig.load_Ohm;

    if isinf(sig.load_Ohm)
        pp.RloadPath_Ohm = inf;
    else
        pp.RloadPath_Ohm = sig.load_Ohm + p.Rshunt_Ohm + p.RleadContact_Ohm;
    end

    oo = opt;
    oo.emScaleFactor = emScale;

    elec = pde_electrical_model(sig.qForK + phaseOffset_m, sig.qdot, pp, oo);
    Ppred = elec.p_bypass_W;
end


function res = init_results_table(n)
    nan_col = NaN(n,1);
    str_col = repmat("", n, 1);

    res = table();

    res.status                       = str_col;
    res.split                        = str_col;
    res.group                        = str_col;
    res.caseName                     = str_col;
    res.relPath                      = str_col;
    res.runId                        = str_col;

    res.load_Ohm                     = nan_col;
    res.period_s                     = nan_col;
    res.commandedAmplitude_m         = nan_col;

    res.phaseOffset_m                = nan_col;
    res.emScaleFactorApplied         = nan_col;

    res.Rcoil_Ohm                    = nan_col;
    res.Rshunt_Ohm                   = nan_col;

    res.duration_s                   = nan_col;
    res.qHalfPeakToPeak_m            = nan_col;
    res.qdotRMS_mps                  = nan_col;

    res.KeqRMS_Vs_per_m              = nan_col;
    res.Vload_rms_V                  = nan_col;
    res.Iload_rms_A                  = nan_col;

    res.Pmeas_mean_W                 = nan_col;
    res.Ppred_unscaled_mean_W        = nan_col;
    res.Ppred_mean_W                 = nan_col;
    res.Pmean_error_W                = nan_col;
    res.Pmean_ratio_pred_over_meas   = nan_col;
end


function res = fill_run_metadata(res, i, r, p)
    res.group(i)                = string(r.group);
    res.caseName(i)             = string(r.caseName);
    res.relPath(i)              = string(r.relPath);
    res.runId(i)                = string(r.runId);
    res.load_Ohm(i)             = r.load_Ohm;
    res.period_s(i)             = r.period_s;
    res.commandedAmplitude_m(i) = r.amplitude_m;
    res.Rcoil_Ohm(i)            = p.Rcoil_Ohm;
    res.Rshunt_Ohm(i)           = p.Rshunt_Ohm;
end


function res = fill_run_results(res, i, sig, Ppred, elec, phaseOffset, emScale)
    res.status(i)                       = "ok";
    res.phaseOffset_m(i)                = phaseOffset;
    res.emScaleFactorApplied(i)         = emScale;
    res.duration_s(i)                   = sig.t(end) - sig.t(1);
    res.qHalfPeakToPeak_m(i)            = 0.5 * (max(sig.q) - min(sig.q));
    res.qdotRMS_mps(i)                  = rms(sig.qdot);

    res.KeqRMS_Vs_per_m(i)              = rms(elec.K_equiv_Vs_per_m);
    res.Vload_rms_V(i)                  = rms(elec.load_voltage_V);
    res.Iload_rms_A(i)                  = rms(elec.load_current_A);

    res.Pmeas_mean_W(i)                 = mean(sig.P_meas, 'omitnan');
    res.Ppred_unscaled_mean_W(i)        = mean(Ppred, 'omitnan');
    res.Ppred_mean_W(i)                 = res.Ppred_unscaled_mean_W(i);
    res.Pmean_error_W(i)                = res.Ppred_mean_W(i) - res.Pmeas_mean_W(i);

    if abs(res.Pmeas_mean_W(i)) > eps
        res.Pmean_ratio_pred_over_meas(i) = ...
            res.Ppred_mean_W(i) / res.Pmeas_mean_W(i);
    end
end


function calib = build_calibration_struct(p, opt, phaseGlobal_m, emScale, ...
        pass1Phase, pass1Ppred, pass1Pmeas, results, trainMask, holdoutMask)

    calib = struct();

    calib.created                         = string(datetime('now'));

    calib.coilConnection                  = string(opt.coilConnection);
    calib.pdeModelMode                    = string(opt.pdeModelMode);
    calib.pdeFieldCsvPath                 = string(opt.pdeFieldCsvPath);
    calib.pdeFieldJsonPath                = string(opt.pdeFieldJsonPath);

    calib.nRuns                           = numel(trainMask);
    calib.holdoutFraction                 = opt.holdoutFraction;
    calib.holdoutRandomSeed               = opt.holdoutRandomSeed;

    % Electrical
    calib.nCoils                          = p.nCoils;
    calib.turnsPerCoil                    = p.turnsPerCoil;
    calib.Rparallel_measured_Ohm          = p.Rparallel_measured_Ohm;
    calib.Rcoil_per_branch_Ohm            = p.Rcoil_Ohm;
    calib.Rshunt_Ohm                      = p.Rshunt_Ohm;
    calib.RleadContact_Ohm                = p.RleadContact_Ohm;

    % Calibrated parameters (frozen, derived from training set only)
    calib.globalPhaseOffset_m             = phaseGlobal_m;
    calib.emScaleFactor                   = emScale;

    % Pass 1 (per-run phase fit) summary, all runs
    g1 = isfinite(pass1Ppred) & isfinite(pass1Pmeas) & pass1Pmeas > 0;
    if any(g1)
        calib.pass1_meanRatio             = mean(pass1Ppred(g1) ./ pass1Pmeas(g1));
        calib.pass1_medianRatio           = median(pass1Ppred(g1) ./ pass1Pmeas(g1));
        calib.pass1_phaseStd_m            = std(pass1Phase(isfinite(pass1Phase)));
    else
        calib.pass1_meanRatio             = NaN;
        calib.pass1_medianRatio           = NaN;
        calib.pass1_phaseStd_m            = NaN;
    end

    % Compute final metrics for train, holdout, and all
    m_ok = results.status == "ok";

    calib = add_metric_block(calib, "train_",   results, m_ok & trainMask);
    calib = add_metric_block(calib, "holdout_", results, m_ok & holdoutMask);
    calib = add_metric_block(calib, "all_",     results, m_ok);
end


function calib = add_metric_block(calib, prefix, results, mask)
    Pm  = results.Pmeas_mean_W(mask);
    Pp  = results.Ppred_mean_W(mask);
    rat = Pp ./ Pm;

    calib.(prefix + "n")                          = nnz(mask);

    if nnz(mask) > 0
        calib.(prefix + "meanMeasuredPower_W")    = mean(Pm, 'omitnan');
        calib.(prefix + "meanPredictedPower_W")   = mean(Pp, 'omitnan');
        calib.(prefix + "meanRatio")              = mean(rat, 'omitnan');
        calib.(prefix + "medianRatio")            = median(rat, 'omitnan');
        calib.(prefix + "stdRatio")               = std(rat, 'omitnan');
        if sum(Pm.^2) > eps
            calib.(prefix + "zeroInterceptSlope_Ppred_over_Pmeas") = ...
                sum(Pm .* Pp) / sum(Pm.^2);
        else
            calib.(prefix + "zeroInterceptSlope_Ppred_over_Pmeas") = NaN;
        end
    else
        calib.(prefix + "meanMeasuredPower_W")    = NaN;
        calib.(prefix + "meanPredictedPower_W")   = NaN;
        calib.(prefix + "meanRatio")              = NaN;
        calib.(prefix + "medianRatio")            = NaN;
        calib.(prefix + "stdRatio")               = NaN;
        calib.(prefix + "zeroInterceptSlope_Ppred_over_Pmeas") = NaN;
    end
end


function phase = circular_mean_phase(offsets, period)
    theta = 2*pi*offsets/period;
    thetaMean = atan2(mean(sin(theta), 'omitnan'), ...
                      mean(cos(theta), 'omitnan'));

    phase = thetaMean * period / (2*pi);
    phase = mod(phase + period/2, period) - period/2;
end


function plot_predicted_vs_measured(results, outDir, opt)
    m = results.status == "ok" & ...
        isfinite(results.Pmeas_mean_W) & ...
        isfinite(results.Ppred_mean_W) & ...
        results.Pmeas_mean_W > 0;

    if nnz(m) < 1
        return;
    end

    isTrain   = m & (results.split == "train");
    isHoldout = m & (results.split == "holdout");

    x_all = results.Pmeas_mean_W(m);
    y_all = results.Ppred_mean_W(m);
    beta  = sum(x_all.*y_all) / max(sum(x_all.^2), eps);

    fig = figure('Color','w', 'Name', 'Predicted vs measured');

    if any(isTrain)
        scatter(results.Pmeas_mean_W(isTrain), ...
                results.Ppred_mean_W(isTrain), ...
                42, 'o', 'filled', ...
                'MarkerFaceAlpha', 0.85, ...
                'DisplayName', sprintf('train (n = %d)', nnz(isTrain)));
        hold on;
    end

    if any(isHoldout)
        scatter(results.Pmeas_mean_W(isHoldout), ...
                results.Ppred_mean_W(isHoldout), ...
                90, 'd', 'filled', ...
                'MarkerEdgeColor', 'k', 'LineWidth', 0.6, ...
                'DisplayName', sprintf('holdout (n = %d)', nnz(isHoldout)));
        hold on;
    end

    mx = max([x_all; y_all]) * 1.08;

    plot([0 mx], [0 mx], 'k--', 'LineWidth', 1.2, ...
        'DisplayName', '1:1');

    plot([0 mx], beta.*[0 mx], '-', 'LineWidth', 1.1, ...
        'DisplayName', sprintf('zero-intercept fit: P_{pred} = %.3f P_{meas}', beta));

    grid on;
    axis equal;
    xlim([0 mx]);
    ylim([0 mx]);

    xlabel('measured mean bypass-path power (W)');
    ylabel('predicted mean bypass-path power (W)');
    title(sprintf('EM replay (calibration: train only); N = %d runs', nnz(m)));
    legend('Location','northwest');

    exportgraphics(fig, fullfile(outDir, 'fig_predicted_vs_measured.png'), ...
                   'Resolution', opt.figureDPI);
    close(fig);
end


function plot_ratio_by_key(results, keyName, xLabel, plotTitle, outPath, opt)
    m = results.status == "ok" & ...
        isfinite(results.Pmean_ratio_pred_over_meas) & ...
        isfinite(results.(keyName));

    if nnz(m) < 1
        return;
    end

    keys = results.(keyName)(m);
    rat  = results.Pmean_ratio_pred_over_meas(m);

    [u, ~, ic] = unique(round(keys*1000)/1000);

    meanR = NaN(numel(u),1);
    stdR  = NaN(numel(u),1);
    nR    = zeros(numel(u),1);

    for k = 1:numel(u)
        meanR(k) = mean(rat(ic == k), 'omitnan');
        stdR(k)  = std(rat(ic == k), 'omitnan');
        nR(k)    = nnz(ic == k);
    end

    fig = figure('Color','w', 'Name', plotTitle);

    errorbar(u, meanR, stdR, 'o-', ...
        'LineWidth', 1.2, ...
        'MarkerSize', 7);

    hold on;

    yline(1, 'k--', 'LineWidth', 1.0);

    grid on;

    xlabel(xLabel);
    ylabel('mean predicted / measured power');
    title(plotTitle);

    for k = 1:numel(u)
        text(u(k), meanR(k) + 0.5*max(stdR(k), 0.005), sprintf('n=%d', nR(k)), ...
            'HorizontalAlignment','center', ...
            'FontSize', 8);
    end

    exportgraphics(fig, outPath, 'Resolution', opt.figureDPI);
    close(fig);
end


function print_summary(calib)
    fprintf('\n=================== EM REPLAY SUMMARY ======================\n');
    fprintf('Total runs                        : %d\n', calib.nRuns);
    fprintf('Train / holdout                   : %d / %d (seed = %d, fraction = %.2f)\n', ...
        calib.train_n, calib.holdout_n, ...
        calib.holdoutRandomSeed, calib.holdoutFraction);
    fprintf('Rcoil per branch                  : %.4g Ohm\n', calib.Rcoil_per_branch_Ohm);
    fprintf('Rparallel measured                : %.4g Ohm\n', calib.Rparallel_measured_Ohm);
    fprintf('Global phase offset (train only)  : %+.3f mm\n', 1e3*calib.globalPhaseOffset_m);
    fprintf('EM scale factor (train only)      : %.5f\n', calib.emScaleFactor);

    fprintf('\nPass 1 mean / median ratio        : %.5f / %.5f\n', ...
        calib.pass1_meanRatio, calib.pass1_medianRatio);
    fprintf('Pass 1 phase std                  : %.3f mm\n', 1e3*calib.pass1_phaseStd_m);

    print_metric_block('Train set',   calib, "train_");

    if calib.holdout_n > 0
        print_metric_block('Holdout set', calib, "holdout_");
    end

    print_metric_block('All runs',    calib, "all_");

    fprintf('=============================================================\n');
end


function print_metric_block(label, calib, prefix)
    fprintf('\n%s (n = %d)\n', label, calib.(prefix + "n"));
    fprintf('  mean measured power             : %.5g W\n', calib.(prefix + "meanMeasuredPower_W"));
    fprintf('  mean predicted power            : %.5g W\n', calib.(prefix + "meanPredictedPower_W"));
    fprintf('  mean ratio                      : %.5f\n', calib.(prefix + "meanRatio"));
    fprintf('  median ratio                    : %.5f\n', calib.(prefix + "medianRatio"));
    fprintf('  std ratio                       : %.5f\n', calib.(prefix + "stdRatio"));
    fprintf('  zero-intercept slope            : %.5f\n', calib.(prefix + "zeroInterceptSlope_Ppred_over_Pmeas"));
end


function [csvPath, jsonPath] = find_pde_field_files(fieldDir, modeStr)
    if string(modeStr) == "full_rod"
        baseName = 'field_PDE_case_A_full_rod';
    else
        baseName = 'field_PDE_case_A_coil_window';
    end

    csvPath  = string(fullfile(fieldDir, baseName + ".csv"));
    jsonPath = string(fullfile(fieldDir, baseName + ".json"));

    if ~isfile(csvPath)
        error('Could not find PDE field CSV: %s', csvPath);
    end

    if ~isfile(jsonPath)
        error('Could not find PDE field JSON: %s', jsonPath);
    end
end