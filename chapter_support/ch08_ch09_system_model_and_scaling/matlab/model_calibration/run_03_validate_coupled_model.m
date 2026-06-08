function run_03_validate_coupled_model()
%% run_03_validate_coupled_model.m
% =====================================================================
% Fixed-parameter coupled validation of the harvester model.
%
% Predicts carriage motion q(t) by integrating the coupled equation of
% motion with imposed base excitation, then compares against measured
% q(t) and measured bypass-path power. All model parameters are
% externally identified before this script runs:
%
%   Electrical:
%     Rcoil_per_branch_Ohm    measured terminal branch resistance
%     emScaleFactor           from EM replay calibration (training set)
%
%   Mechanical losses:
%     c_visc_Ns_per_m = 3.40  from cycle-resolved open-circuit
%                             multi-amplitude decay analysis
%     Fc_N            = 0.95  from cycle-resolved open-circuit
%                             multi-amplitude decay analysis
%
%     The group-level envelope projection gave a larger value,
%     Fc ~= 2.67 N. That value is retained only as an upper-bound
%     sensitivity case and is not used as the main coupled-model value.
%
%   Rope:
%     ropeForceScale          derived once from m * (2*pi*fn)^2 / k_static
%
% No parameter is fit during this script. The 80/20 train/holdout split
% from the EM replay calibration is reused so that train/holdout
% statistics stay consistent.
%
% Outputs (in opt.outputFolder):
%   coupled_results.csv
%   coupled_validation_summary.json
%   coupled_validation_summary.mat
%   fig_predicted_vs_measured_power.png
%   fig_predicted_vs_measured_amplitude.png
%   fig_q_r2_by_group.png
%
% Required folder layout:
%   run_02_replay_em_validation.m
%   run_03_validate_coupled_model.m
%   matlab/simulator/helpers/
%       discover_runs.m
%       read_run_signals.m
%       pde_build_lookup.m
%       pde_electrical_model.m
%   data/pde_fields/
%   experimental_data/   (repository-level; resolved automatically, see resolve_experimental_data_dir.m)
%   results/00_model_calibration/01_em_replay/em_replay_calibration.mat   (must exist)
%   output_pde_cache/
% =====================================================================

close all; clc;

scriptDir = fileparts(mfilename('fullpath'));
addpath(fullfile(scriptDir, '..', 'simulator', 'helpers'), '-begin');

%% ============================== OPTIONS =============================
opt = struct();

% --- Output --------------------------------------------------------
opt.outputFolder              = fullfile('..', '..', 'results', '00_model_calibration', '02_coupled_validation_final_cycle_resolved');
opt.figureDPI                 = 250;

% --- Inherits from EM replay calibration ---------------------------
opt.emCalibrationMatPath      = fullfile(scriptDir, '..', '..', 'results', '00_model_calibration', '01_em_replay', ...
                                          'em_replay_calibration.mat');

% --- Run discovery / selection (must match replay) -----------------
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

% Holdout settings (must match the seed used in run_02_replay_em_validation.m
% so that the same runs land in the same set).
opt.holdoutFraction           = 0.20;
opt.holdoutRandomSeed         = 42;

% --- Mechanical loss (locked from cycle-resolved open-circuit decay) -
% Main model: cycle-resolved same-sign extrema-pair fit from the
% multi-amplitude open-circuit free-decay campaign.
opt.c_visc_Ns_per_m           = 3.40;
opt.Fc_N                      = 0.95;
opt.vSmooth_mps               = 0.004;
opt.target_fn_Hz              = 0.823;

% --- Base input (harmonic fit of measured simulator motion) --------
opt.harmonicsKept             = 1:5;
opt.baseFitTrimFirstCycles    = 1.0;
opt.baseFitTrimEndCycles      = 0.10;

% --- ODE integration -----------------------------------------------
opt.dt_s                      = 1e-3;
opt.warmupPeriods             = 2.0;

% --- Coupled EM phase convention -----------------------------------
% This is deliberately separate from emCalib.globalPhaseOffset_m.
% The replay offset aligns logged measured q(t) with the PDE magnetic phase.
% The coupled offset defines the magnetic phase of the model's q = 0 rope
% equilibrium relative to the PDE lookup. Keep at 0.0 unless deliberately
% running an A/B coordinate-frame check.
opt.coupledMagneticPhaseOffset_m = 0.0;

% --- Signal processing for measured comparison ---------------------
opt.resampleDt_s              = [];
opt.qSmoothingWindow_s        = 0.060;
opt.trimFirstCycles           = 1.0;
opt.trimEndCycles             = 0.10;
opt.minimumSamplesAfterTrim   = 50;

% --- PDE field map -------------------------------------------------
opt.pdeFieldDir               = fullfile(scriptDir, '..', '..', 'data', 'pde_fields');
opt.pdeLookupPointsPerPeriod  = 1200;
opt.pdeCacheFolder            = fullfile(scriptDir, '..', '..', 'results', '00_model_calibration', 'pde_cache');
opt.forceRebuildPdeLookup     = false;

% Full-rod settings, only used if pdeModelMode = "full_rod"
opt.fullRodEquilibriumZ_m     = 0.73;
opt.fullRodQPositiveDirection = +1;
opt.fullRodQMin_m             = -0.66;
opt.fullRodQMax_m             =  0.21;
opt.fullRodLookupStep_m       = 1e-4;
opt.fullRodLookupMargin_m     = 0.015;

%% ====================== PROTOTYPE PARAMETERS ========================
p = struct();

% Geometry / EM (must match replay)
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

% Mechanical
p.m_kg                    = 6.5;
p.g_mps2                  = 9.81;

% Rope geometry (upper-rope-only configuration, Section 5.2.4)
p.nRopes                  = 2;
p.ropeAxialGapEq_m        = 0.660;     % equilibrium plate-to-carriage distance
p.ropeTransverseOffset_m  = 0.0584;    % hypot((12.5-6.7)cm, (6-6.7)cm)
p.ropePoly_avg_N          = [97.939, -183.753, 132.406];

%% ============================== SETUP ===============================
outDir = fullfile(scriptDir, opt.outputFolder);
if exist(outDir, 'dir')
    warning('Output folder already exists: %s. Existing files may be overwritten. Delete it first if you want a fully clean run.', outDir);
else
    mkdir(outDir);
end

fprintf('\nCoupled-model validation\n');
fprintf('  script folder       : %s\n', scriptDir);
fprintf('  data folder         : %s\n', opt.cleanExperimentsDir);
fprintf('  PDE export folder   : %s\n', opt.pdeFieldDir);
fprintf('  output folder       : %s\n', outDir);
fprintf('  EM calibration file : %s\n\n', opt.emCalibrationMatPath);

% --- Load EM calibration --------------------------------------------
if ~isfile(opt.emCalibrationMatPath)
    error(['Could not find EM replay calibration:\n  %s\n' ...
           'Run run_02_replay_em_validation.m first.'], opt.emCalibrationMatPath);
end
S = load(opt.emCalibrationMatPath, 'calib');
emCalib = S.calib;

% Main model uses measured terminal branch resistance and inherited replay
% EM scale. The older 11.7 Ohm effective-resistance case should be retained
% only as a sensitivity/scenario case, not as the default.
p.Rcoil_Ohm               = 10.2;
p.Rparallel_measured_Ohm  = emCalib.Rparallel_measured_Ohm;
p.Rshunt_Ohm              = emCalib.Rshunt_Ohm;
p.RleadContact_Ohm        = emCalib.RleadContact_Ohm;
opt.coilConnection        = char(emCalib.coilConnection);
opt.pdeModelMode          = char(emCalib.pdeModelMode);
opt.emScaleFactor         = emCalib.emScaleFactor;

fprintf('Inherited from EM replay calibration:\n');
fprintf('  Rcoil per branch    : %.4g Ohm\n', p.Rcoil_Ohm);
fprintf('  emScaleFactor       : %.5f\n', opt.emScaleFactor);
fprintf('  PDE model mode      : %s\n', opt.pdeModelMode);
fprintf('  Coil connection     : %s\n', opt.coilConnection);
fprintf('  Replay holdout      : seed = %d, fraction = %.2f\n', ...
    emCalib.holdoutRandomSeed, emCalib.holdoutFraction);
fprintf('  Coupled phase offset: %.6g m (separate from replay phase offset)\n', ...
    opt.coupledMagneticPhaseOffset_m);

if emCalib.holdoutRandomSeed ~= opt.holdoutRandomSeed || ...
   abs(emCalib.holdoutFraction - opt.holdoutFraction) > 1e-9
    warning(['Replay calibration used seed=%d frac=%.2f, but this script ' ...
             'uses seed=%d frac=%.2f. Train/holdout splits will differ.'], ...
             emCalib.holdoutRandomSeed, emCalib.holdoutFraction, ...
             opt.holdoutRandomSeed, opt.holdoutFraction);
end
fprintf('\n');

% --- Build / load PDE K(q) lookup -----------------------------------
[csvPath, jsonPath] = find_pde_field_files(opt.pdeFieldDir, opt.pdeModelMode);
opt.pdeFieldCsvPath  = csvPath;
opt.pdeFieldJsonPath = jsonPath;

p.lookup = pde_build_lookup(csvPath, jsonPath, p, opt);

% --- Build rope model and compute derived rope force scale ---------
p.rope = build_rope_model_from_equilibrium(p);
k_static_unscaled = local_rope_stiffness(p, 1.0);
k_target          = p.m_kg * (2*pi*opt.target_fn_Hz)^2;
p.ropeForceScale  = k_target / k_static_unscaled;

fn_static_Hz = sqrt(k_static_unscaled / p.m_kg) / (2*pi);

fprintf('Rope model:\n');
fprintf('  Equilibrium length   : %.4g m   (free length %.4g m, strain %.4f)\n', ...
    p.rope.Leq_m, p.rope.L0_m, p.rope.eps_eq);
fprintf('  Static stiffness     : %.4g N/m  (fn = %.3f Hz)\n', ...
    k_static_unscaled, fn_static_Hz);
fprintf('  Target stiffness     : %.4g N/m  (fn = %.3f Hz)\n', ...
    k_target, opt.target_fn_Hz);
fprintf('  Derived ropeForceScale (frozen) : %.4f\n\n', p.ropeForceScale);

% --- Discover runs --------------------------------------------------
runs = discover_runs(opt.cleanExperimentsDir, opt);
if isempty(runs)
    error('No runs found. Check opt.cleanExperimentsDir and opt.groupsToInclude.');
end

nRuns = numel(runs);

[trainMask, holdoutMask] = partition_runs(nRuns, ...
                                          opt.holdoutFraction, ...
                                          opt.holdoutRandomSeed);

fprintf('Discovered %d runs. Train / holdout: %d / %d.\n\n', ...
    nRuns, nnz(trainMask), nnz(holdoutMask));

% Bake constant model parameters into p for use in metadata filling
p.run_emScaleFactor    = opt.emScaleFactor;
p.run_c_visc_Ns_per_m  = opt.c_visc_Ns_per_m;
p.run_Fc_N             = opt.Fc_N;

%% ======================= PER-RUN COUPLED SOLVE ======================
results = init_results_table(nRuns);

fprintf('--- Coupled simulation per run ---------------------------\n');
for i = 1:nRuns
    r = runs(i);
    results = fill_run_metadata(results, i, r, p, trainMask(i), holdoutMask(i));

    % Read measured carriage signals
    sig = read_run_signals(r, opt);
    if ~sig.hasMeasuredPower
        warning('No measured power column, skipping: %s', r.relPath);
        results.status(i) = "no_measured_power";
        continue;
    end
    if ~isfinite(r.period_s) || r.period_s <= 0
        warning('No valid period for: %s', r.relPath);
        results.status(i) = "no_period";
        continue;
    end
    if strlength(r.simPath) == 0 || ~isfile(r.simPath)
        warning('No paired wave_sim file: %s', r.relPath);
        results.status(i) = "no_sim_file";
        continue;
    end

    % Build base input from simulator measurement
    base = build_base_input_from_sim(r.simPath, r.period_s, opt, sig);

    % Integrate ODE: warmup + measurement window
    [tSim, qSim, qdotSim] = run_coupled_sim(p, opt, base, sig);

    % Predict electrical from simulated q, qdot
    pCase = p;
    pCase.load_Ohm = sig.load_Ohm;
    if isinf(sig.load_Ohm)
        pCase.RloadPath_Ohm = inf;
    else
        pCase.RloadPath_Ohm = sig.load_Ohm + p.Rshunt_Ohm + p.RleadContact_Ohm;
    end
    qElecSim = qSim + opt.coupledMagneticPhaseOffset_m;
    elec = pde_electrical_model(qElecSim, qdotSim, pCase, opt);

    % Per-run metrics
    qMetrics = compute_q_metrics(sig.t, sig.q, tSim, qSim, r.period_s);
    P_R2 = compute_power_R2(sig.P_meas, elec.p_bypass_W);
    Pmeas_mean_W = mean(sig.P_meas, 'omitnan');
    Ppred_mean_W = mean(elec.p_bypass_W, 'omitnan');

    results.status(i)                    = "ok";
    results.duration_s(i)                = sig.t(end) - sig.t(1);
    results.qHalfPeakToPeak_meas_m(i)    = 0.5*(max(sig.q) - min(sig.q));
    results.qHalfPeakToPeak_pred_m(i)    = 0.5*(max(qSim) - min(qSim));
    results.qdotRMS_meas_mps(i)          = rms(sig.qdot);
    results.qdotRMS_pred_mps(i)          = rms(qdotSim);

    if abs(results.qHalfPeakToPeak_meas_m(i)) > eps
        results.qAmp_ratio_pred_over_meas(i) = ...
            results.qHalfPeakToPeak_pred_m(i) / results.qHalfPeakToPeak_meas_m(i);
    end

    if abs(results.qdotRMS_meas_mps(i)) > eps
        results.qdotRMS_ratio_pred_over_meas(i) = ...
            results.qdotRMS_pred_mps(i) / results.qdotRMS_meas_mps(i);
    end

    results.q_R2(i)                      = qMetrics.R2;
    results.q_amplitude_error_m(i)       = qMetrics.amplitudeError_m;
    results.q_phase_delay_deg(i)         = qMetrics.phaseDelay_deg;
    results.q_RMSE_m(i)                  = qMetrics.RMSE_m;
    results.q1_meas_m(i)                 = qMetrics.q1_meas_m;
    results.q1_pred_m(i)                 = qMetrics.q1_pred_m;
    results.qThd_meas(i)                 = qMetrics.qThd_meas;
    results.qThd_pred(i)                 = qMetrics.qThd_pred;
    results.qMin_pred_m(i)               = min(qSim, [], 'omitnan');
    results.qMax_pred_m(i)               = max(qSim, [], 'omitnan');
    results.A_base_achieved_m(i)         = base.A1_m;
    results.Vload_rms_V(i)               = rms(elec.load_voltage_V);
    results.Iload_rms_A(i)               = rms(elec.load_current_A);
    results.Pmeas_mean_W(i)              = Pmeas_mean_W;
    results.Ppred_mean_W(i)              = Ppred_mean_W;
    results.Pmean_error_W(i)             = Ppred_mean_W - Pmeas_mean_W;
    results.P_R2(i)                      = P_R2;
    if abs(Pmeas_mean_W) > eps
        results.Pmean_ratio_pred_over_meas(i) = Ppred_mean_W / Pmeas_mean_W;
    end

    if trainMask(i); tag = "train"; else; tag = "holdout"; end
    fprintf(['[%3d/%3d %-7s] %s  R2(q)=%.3f  qAmp=%.3f  qdot=%.3f  ' ...
             'Pmeas=%.4g W  Ppred=%.4g W  ratio=%.3f\n'], ...
        i, nRuns, tag, r.relPath, qMetrics.R2, ...
        results.qAmp_ratio_pred_over_meas(i), ...
        results.qdotRMS_ratio_pred_over_meas(i), ...
        Pmeas_mean_W, Ppred_mean_W, results.Pmean_ratio_pred_over_meas(i));
end

%% =========================== WRITE OUTPUTS ==========================
calib = build_summary_struct(p, opt, emCalib, ...
                              k_static_unscaled, k_target, fn_static_Hz, ...
                              results, trainMask, holdoutMask);

resultsPath = fullfile(outDir, 'coupled_results.csv');
jsonPathOut = fullfile(outDir, 'coupled_validation_summary.json');
matPathOut  = fullfile(outDir, 'coupled_validation_summary.mat');

writetable(results, resultsPath);

fid = fopen(jsonPathOut, 'w');
fprintf(fid, '%s', jsonencode(calib, 'PrettyPrint', true));
fclose(fid);

save(matPathOut, 'calib');

plot_predicted_vs_measured_power(results, outDir, opt);
plot_predicted_vs_measured_amplitude(results, outDir, opt);
plot_q_r2_by_group(results, outDir, opt);

print_summary(calib);

fprintf('\nOutputs:\n');
fprintf('  %s\n', resultsPath);
fprintf('  %s\n', jsonPathOut);
fprintf('  %s\n', matPathOut);
fprintf('  %s\n', fullfile(outDir, 'fig_predicted_vs_measured_power.png'));
fprintf('  %s\n', fullfile(outDir, 'fig_predicted_vs_measured_amplitude.png'));
fprintf('  %s\n', fullfile(outDir, 'fig_q_r2_by_group.png'));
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


function [tOut, qOut, qdotOut] = run_coupled_sim(p, opt, base, sig)
% Integrate the coupled equation of motion. Use warmup periods at the
% start to wash out initial-condition transients, then trim to the same
% window as the measurement signals.
    Twarm  = opt.warmupPeriods * sig.period_s;
    tStart = -Twarm;
    tEnd   = sig.t(end);

    t = (tStart : opt.dt_s : tEnd).';
    if t(end) < tEnd
        t(end+1) = tEnd;
    end

    % Bake the run-specific electrical load into p so that rhs_harvester
    % can read it without an extra argument.
    p.run_load_Ohm = sig.load_Ohm;
    if isinf(sig.load_Ohm)
        p.run_RloadPath_Ohm = inf;
    else
        p.run_RloadPath_Ohm = sig.load_Ohm + p.Rshunt_Ohm + p.RleadContact_Ohm;
    end

    x0 = [0; 0];
    X = integrate_rk4(t, x0, base, p, opt);

    % Trim to t >= 0 (drop warmup) and align with sig.t.
    keep = t >= 0;
    tOut = t(keep);
    qOut = X(keep, 1);
    qdotOut = X(keep, 2);

    % Resample to the measurement time grid for direct comparison.
    qOut_resamp    = interp1(tOut, qOut,    sig.t, 'pchip', 'extrap');
    qdotOut_resamp = interp1(tOut, qdotOut, sig.t, 'pchip', 'extrap');
    tOut    = sig.t;
    qOut    = qOut_resamp;
    qdotOut = qdotOut_resamp;
end


function X = integrate_rk4(t, x0, base, p, opt)
    n = numel(t);
    X = zeros(n, 2);
    X(1,:) = x0(:).';
    for ii = 1:n-1
        dt = t(ii+1) - t(ii);
        ti = t(ii);
        xi = X(ii,:).';
        k1 = rhs_harvester(ti,        xi,           base, p, opt);
        k2 = rhs_harvester(ti + dt/2, xi + dt*k1/2, base, p, opt);
        k3 = rhs_harvester(ti + dt/2, xi + dt*k2/2, base, p, opt);
        k4 = rhs_harvester(ti + dt,   xi + dt*k3,   base, p, opt);
        X(ii+1,:) = (xi + dt * (k1 + 2*k2 + 2*k3 + k4) / 6).';
    end
end


function dx = rhs_harvester(t, x, base, p, opt)
    q    = x(1);
    qdot = x(2);
    ydd  = base.ydd(t + base.measurementAbsStart_s);

    Frope = rope_restoring_force(q, p);
    Ffric = opt.Fc_N * tanh(qdot / opt.vSmooth_mps);

    pCase = p;
    pCase.load_Ohm      = p.run_load_Ohm;
    pCase.RloadPath_Ohm = p.run_RloadPath_Ohm;
    optCase = struct( ...
        'coilConnection', opt.coilConnection, ...
        'emScaleFactor',  opt.emScaleFactor);
    qElec = q + opt.coupledMagneticPhaseOffset_m;
    elec = pde_electrical_model(qElec, qdot, pCase, optCase);
    F_em = elec.F_em_N;

    qdd = (-p.m_kg*ydd - opt.c_visc_Ns_per_m*qdot - F_em - Frope - Ffric) / p.m_kg;
    dx  = [qdot; qdd];
end


function rope = build_rope_model_from_equilibrium(p)
    rope.nRopes       = p.nRopes;
    rope.axialEq_m    = p.ropeAxialGapEq_m;
    rope.transverse_m = p.ropeTransverseOffset_m;
    rope.Leq_m        = hypot(rope.axialEq_m, rope.transverse_m);
    rope.cosEq        = rope.axialEq_m / rope.Leq_m;
    rope.Teq_N        = p.m_kg * p.g_mps2 / (p.nRopes * rope.cosEq);

    f = @(eps) rope_tension(eps, p.ropePoly_avg_N) - rope.Teq_N;
    hi = 1.5;
    while f(hi) < 0 && hi < 10
        hi = hi * 2;
    end
    rope.eps_eq    = fzero(f, [0, hi]);
    rope.L0_m      = rope.Leq_m / (1 + rope.eps_eq);
    rope.Fup_eq_N  = p.nRopes * rope.Teq_N * rope.cosEq;
end


function k = local_rope_stiffness(p, scale)
    h = 1e-5;
    Fp = scale * rope_restoring_force_unscaled(+h, p);
    Fm = scale * rope_restoring_force_unscaled(-h, p);
    k = (Fp - Fm) / (2*h);
end


function F = rope_restoring_force(q, p)
    F = rope_restoring_force_unscaled(q, p);
    if isfield(p, 'ropeForceScale')
        F = F * p.ropeForceScale;
    end
end


function F = rope_restoring_force_unscaled(q, p)
    rope = p.rope;
    axial = rope.axialEq_m + q;
    L = hypot(axial, rope.transverse_m);
    eps = max(0, L ./ rope.L0_m - 1);
    T = rope_tension(eps, p.ropePoly_avg_N);
    cosTheta = axial ./ L;
    Fup = p.nRopes .* T .* cosTheta;
    F = Fup - rope.Fup_eq_N;
end


function T = rope_tension(eps, poly)
    eps = max(0, eps);
    T = poly(1).*eps.^3 + poly(2).*eps.^2 + poly(3).*eps;
    T = max(0, T);
end


function base = build_base_input_from_sim(simPath, period_s, opt, sig)
% Read simulator wave-platform position, fit harmonics 1..K, return
% callable y(t) and ydd(t) functions.
    T = readtable(simPath);
    [t, timeCol, hasSharedTimeBase] = read_simulator_time(T);
    [y, ~] = read_simulator_position(T);

    m = isfinite(t) & isfinite(y);
    t = t(m); y = y(m);
    [t, idx] = sort(t);
    y = y(idx);
    keep = [true; diff(t) > 0];
    t = t(keep); y = y(keep);

    if numel(t) < 50
        error('Too few finite simulator-side samples in %s', simPath);
    end

    if hasSharedTimeBase && sig.hasSharedTimeBase
        % Preferred case: both logs use the host receive timestamp, so the
        % base excitation and measured carriage motion share a real clock.
        measurementAbsStart_s = sig.tAbsStart_s;
        timeOrigin_s = min(t(1), sig.tAbsStart_s);
    elseif ~hasSharedTimeBase && ~sig.hasSharedTimeBase
        warning(['No shared host receive timestamp for %s. Falling back to ' ...
                 'local time alignment; base/carriage phase may be unreliable.'], char(simPath));
        measurementAbsStart_s = sig.tAbsStart_s;
        timeOrigin_s = min(t(1), sig.tAbsStart_s);
    else
        warning(['Time-base mismatch for %s. Generator time column is %s ' ...
                 '(shared=%d), simulator time column is %s (shared=%d). ' ...
                 'Falling back to simulator-local phase; base/carriage phase ' ...
                 'alignment is unreliable.'], ...
                 char(simPath), char(sig.timeColumn), sig.hasSharedTimeBase, ...
                 char(timeCol), hasSharedTimeBase);
        measurementAbsStart_s = t(1);
        timeOrigin_s = t(1);
    end

    % Keep the physical absolute/shared time relation between the generator
    % and simulator logs when available. Use a local origin only for numerical
    % conditioning of the harmonic fit and trigonometric evaluations.

    t0 = t(1) + opt.baseFitTrimFirstCycles * period_s;
    t1 = t(end) - opt.baseFitTrimEndCycles * period_s;
    mask = t >= t0 & t <= t1;
    if nnz(mask) >= 50
        tF = t(mask);
        yF = y(mask);
    else
        tF = t;
        yF = y;
    end

    % Remove DC + linear trend so the harmonic fit is well-conditioned.
    % Fit on time relative to timeOrigin_s to avoid huge Unix-time arguments.
    tFrel = tF - timeOrigin_s;
    coeffs = polyfit(tFrel, yF, 1);
    yF = yF - polyval(coeffs, tFrel);

    omega = 2*pi/period_s;
    K = opt.harmonicsKept;
    X = zeros(numel(tFrel), 2*numel(K));
    for k = 1:numel(K)
        X(:, 2*k-1) = sin(K(k)*omega*tFrel);
        X(:, 2*k)   = cos(K(k)*omega*tFrel);
    end
    coef = X \ yF(:);

    base.period_s   = period_s;
    base.simPath    = string(simPath);
    base.omega      = omega;
    base.harmonics  = K(:).';
    base.timeColumn = string(timeCol);
    base.hasSharedTimeBase = hasSharedTimeBase;
    base.timeOrigin_s = timeOrigin_s;
    base.measurementAbsStart_s = measurementAbsStart_s;
    base.sinCoeff   = coef(1:2:end).';
    base.cosCoeff   = coef(2:2:end).';
    base.A1_m       = hypot(base.sinCoeff(1), base.cosCoeff(1));
    base.halfPeakAmp_m = 0.5 * (max(yF) - min(yF));

    % y/ydd expect absolute/shared log time. They internally subtract
    % base.timeOrigin_s so the fitted coefficients remain well-conditioned.
    base.y   = @(ttAbs) eval_harmonic_disp(ttAbs - base.timeOrigin_s, base);
    base.ydd = @(ttAbs) eval_harmonic_accel(ttAbs - base.timeOrigin_s, base);
end


function y = eval_harmonic_disp(tt, base)
    tt = tt(:);
    y = zeros(size(tt));
    for k = 1:numel(base.harmonics)
        w = base.harmonics(k) * base.omega;
        y = y + base.sinCoeff(k)*sin(w*tt) + base.cosCoeff(k)*cos(w*tt);
    end
end


function ydd = eval_harmonic_accel(tt, base)
    tt = tt(:);
    ydd = zeros(size(tt));
    for k = 1:numel(base.harmonics)
        w = base.harmonics(k) * base.omega;
        ydd = ydd - w^2 * (base.sinCoeff(k)*sin(w*tt) + base.cosCoeff(k)*cos(w*tt));
    end
end


function [t, col, hasSharedTimeBase] = read_simulator_time(T)
    hostCandidates  = ["pc_recv_unix_ms", "recv_unix_ms"];
    localCandidates = ["device_t_ms", "sim_t_s", "t_s", "time_s", "timestamp_s"];

    [raw, col] = numeric_col(T, hostCandidates);
    hasSharedTimeBase = strlength(col) > 0 && any(isfinite(raw));

    if ~hasSharedTimeBase
        [raw, col] = numeric_col(T, localCandidates);
    end

    if strlength(col) == 0 || all(~isfinite(raw))
        t = (0:height(T)-1).';
        col = "sample_index";
        hasSharedTimeBase = false;
        return;
    end

    if contains(lower(col), "ms")
        t = raw / 1000;
    else
        t = raw;
    end

    if ~hasSharedTimeBase
        t = t - min(t, [], 'omitnan');
    end
end


function [y, col] = read_simulator_position(T)
    candidates = ["displayed_position_m", "position_m", "wave_reference_m", ...
                  "wave_position_m", "z_base_m"];
    [y, col] = numeric_col(T, candidates);
end


function [x, col] = numeric_col(T, names)
    col = "";
    vars = string(T.Properties.VariableNames);
    for i = 1:numel(names)
        if any(vars == names(i))
            col = names(i);
            break;
        end
    end
    if strlength(col) == 0
        x = NaN(height(T),1);
        return;
    end
    x = T.(char(col));
    if iscell(x) || isstring(x) || ischar(x)
        x = str2double(string(x));
    end
    x = double(x(:));
end


function m = compute_q_metrics(t_meas, q_meas, t_sim, q_sim, period_s)
% q_sim is already on t_meas grid, but accept either way.
    m = struct('R2', NaN, ...
               'RMSE_m', NaN, ...
               'amplitudeError_m', NaN, ...
               'phaseDelay_deg', NaN, ...
               'q1_meas_m', NaN, ...
               'q1_pred_m', NaN, ...
               'qThd_meas', NaN, ...
               'qThd_pred', NaN);

    if numel(t_sim) ~= numel(t_meas) || any(abs(t_sim - t_meas) > 1e-9)
        q_sim = interp1(t_sim, q_sim, t_meas, 'pchip', 'extrap');
    end

    % Subtract DC for both before computing R^2 / RMSE.
    qm = q_meas - mean(q_meas, 'omitnan');
    qs = q_sim  - mean(q_sim,  'omitnan');

    valid = isfinite(t_meas) & isfinite(qm) & isfinite(qs);
    if nnz(valid) < 5
        return;
    end
    t = t_meas(valid);
    qm = qm(valid);
    qs = qs(valid);

    SS_res = sum((qm - qs).^2, 'omitnan');
    SS_tot = sum(qm.^2, 'omitnan');
    if SS_tot > eps
        m.R2 = 1 - SS_res / SS_tot;
    end
    m.RMSE_m = sqrt(SS_res / max(numel(qm), 1));

    % Fundamental amplitude / phase via single-harmonic fit.
    if ~isfinite(period_s) || period_s <= 0
        return;
    end
    omega = 2*pi/period_s;
    Xfit = [sin(omega*t), cos(omega*t)];
    bm = Xfit \ qm(:);
    bs = Xfit \ qs(:);
    Am = hypot(bm(1), bm(2));
    As = hypot(bs(1), bs(2));
    phi_m = atan2(bm(2), bm(1));
    phi_s = atan2(bs(2), bs(1));

    m.q1_meas_m = Am;
    m.q1_pred_m = As;
    m.amplitudeError_m = As - Am;

    % Local wrap-to-pi implementation to avoid toolbox dependency.
    dphi = mod((phi_s - phi_m) + pi, 2*pi) - pi;
    m.phaseDelay_deg = rad2deg(dphi);

    nHarm = 5;
    A_meas = harmonic_amplitudes(t, qm, period_s, nHarm);
    A_pred = harmonic_amplitudes(t, qs, period_s, nHarm);
    if numel(A_meas) >= 2 && A_meas(1) > eps
        m.qThd_meas = sqrt(sum(A_meas(2:end).^2, 'omitnan')) / A_meas(1);
    end
    if numel(A_pred) >= 2 && A_pred(1) > eps
        m.qThd_pred = sqrt(sum(A_pred(2:end).^2, 'omitnan')) / A_pred(1);
    end
end


function A = harmonic_amplitudes(t, y, period_s, nHarm)
    A = NaN(1, nHarm);
    omega = 2*pi/period_s;
    for k = 1:nHarm
        X = [sin(k*omega*t), cos(k*omega*t)];
        b = X \ y(:);
        A(k) = hypot(b(1), b(2));
    end
end


function R2 = compute_power_R2(Pmeas, Ppred)
    R2 = NaN;
    Pmeas = Pmeas(:);
    Ppred = Ppred(:);
    n = min(numel(Pmeas), numel(Ppred));
    if n < 5
        return;
    end
    Pmeas = Pmeas(1:n);
    Ppred = Ppred(1:n);
    valid = isfinite(Pmeas) & isfinite(Ppred);
    if nnz(valid) < 5
        return;
    end
    Pm = Pmeas(valid);
    Pp = Ppred(valid);
    SS_res = sum((Pm - Pp).^2, 'omitnan');
    SS_tot = sum((Pm - mean(Pm, 'omitnan')).^2, 'omitnan');
    if SS_tot > eps
        R2 = 1 - SS_res / SS_tot;
    end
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
    res.A_base_achieved_m            = nan_col;

    res.Rcoil_Ohm                    = nan_col;
    res.emScaleFactor                = nan_col;
    res.ropeForceScale               = nan_col;
    res.c_visc_Ns_per_m              = nan_col;
    res.Fc_N                         = nan_col;

    res.duration_s                   = nan_col;
    res.qHalfPeakToPeak_meas_m       = nan_col;
    res.qHalfPeakToPeak_pred_m       = nan_col;
    res.qAmp_ratio_pred_over_meas    = nan_col;
    res.qdotRMS_meas_mps             = nan_col;
    res.qdotRMS_pred_mps             = nan_col;
    res.qdotRMS_ratio_pred_over_meas = nan_col;
    res.q_R2                         = nan_col;
    res.q_amplitude_error_m          = nan_col;
    res.q_phase_delay_deg            = nan_col;
    res.q_RMSE_m                     = nan_col;
    res.q1_meas_m                    = nan_col;
    res.q1_pred_m                    = nan_col;
    res.qThd_meas                    = nan_col;
    res.qThd_pred                    = nan_col;
    res.qMin_pred_m                  = nan_col;
    res.qMax_pred_m                  = nan_col;

    res.Vload_rms_V                  = nan_col;
    res.Iload_rms_A                  = nan_col;
    res.Pmeas_mean_W                 = nan_col;
    res.Ppred_mean_W                 = nan_col;
    res.Pmean_error_W                = nan_col;
    res.Pmean_ratio_pred_over_meas   = nan_col;
    res.P_R2                         = nan_col;
end


function res = fill_run_metadata(res, i, r, p, isTrain, isHoldout)
    if isTrain
        res.split(i) = "train";
    elseif isHoldout
        res.split(i) = "holdout";
    else
        res.split(i) = "";
    end
    res.group(i)                = string(r.group);
    res.caseName(i)             = string(r.caseName);
    res.relPath(i)              = string(r.relPath);
    res.runId(i)                = string(r.runId);
    res.load_Ohm(i)             = r.load_Ohm;
    res.period_s(i)             = r.period_s;
    res.commandedAmplitude_m(i) = r.amplitude_m;
    res.Rcoil_Ohm(i)            = p.Rcoil_Ohm;
    res.emScaleFactor(i)        = p.run_emScaleFactor;
    res.ropeForceScale(i)       = p.ropeForceScale;
    res.c_visc_Ns_per_m(i)      = p.run_c_visc_Ns_per_m;
    res.Fc_N(i)                 = p.run_Fc_N;
end


function calib = build_summary_struct(p, opt, emCalib, ...
        k_static_unscaled, k_target, fn_static_Hz, ...
        results, trainMask, holdoutMask)

    calib = struct();
    calib.created                         = string(datetime('now'));

    % Configuration
    calib.coilConnection                  = string(opt.coilConnection);
    calib.pdeModelMode                    = string(opt.pdeModelMode);
    calib.pdeFieldCsvPath                 = string(opt.pdeFieldCsvPath);
    calib.pdeFieldJsonPath                = string(opt.pdeFieldJsonPath);

    calib.nRuns                           = numel(trainMask);
    calib.holdoutFraction                 = opt.holdoutFraction;
    calib.holdoutRandomSeed               = opt.holdoutRandomSeed;

    % Inherited EM parameters
    calib.Rparallel_measured_Ohm          = p.Rparallel_measured_Ohm;
    calib.Rcoil_per_branch_Ohm            = p.Rcoil_Ohm;
    calib.Rshunt_Ohm                      = p.Rshunt_Ohm;
    calib.RleadContact_Ohm                = p.RleadContact_Ohm;
    calib.emScaleFactor                   = opt.emScaleFactor;
    calib.emReplay_globalPhaseOffset_m    = emCalib.globalPhaseOffset_m;
    calib.coupledMagneticPhaseOffset_m    = opt.coupledMagneticPhaseOffset_m;

    % Mechanical parameters (frozen)
    calib.m_kg                            = p.m_kg;
    calib.c_visc_Ns_per_m                 = opt.c_visc_Ns_per_m;
    calib.Fc_N                            = opt.Fc_N;
    calib.vSmooth_mps                     = opt.vSmooth_mps;
    calib.target_fn_Hz                    = opt.target_fn_Hz;
    calib.k_static_unscaled_N_per_m       = k_static_unscaled;
    calib.k_target_N_per_m                = k_target;
    calib.fn_static_unscaled_Hz           = fn_static_Hz;
    calib.ropeForceScale                  = p.ropeForceScale;

    % Rope geometry
    calib.nRopes                          = p.nRopes;
    calib.ropeAxialGapEq_m                = p.ropeAxialGapEq_m;
    calib.ropeTransverseOffset_m          = p.ropeTransverseOffset_m;
    calib.ropeFreeLength_m                = p.rope.L0_m;
    calib.ropeEquilibriumStrain           = p.rope.eps_eq;

    % Metrics by split
    m_ok = results.status == "ok";
    calib = add_metric_block(calib, "train_",   results, m_ok & trainMask);
    calib = add_metric_block(calib, "holdout_", results, m_ok & holdoutMask);
    calib = add_metric_block(calib, "all_",     results, m_ok);
end


function calib = add_metric_block(calib, prefix, results, mask)
    n = nnz(mask);
    calib.(prefix + "n") = n;

    if n == 0
        nameList = ["meanMeasuredPower_W" "meanPredictedPower_W" ...
                    "meanRatio" "medianRatio" "stdRatio" ...
                    "zeroInterceptSlope_Ppred_over_Pmeas" ...
                    "mean_qAmpRatio" "median_qAmpRatio" ...
                    "mean_qdotRMSRatio" "median_qdotRMSRatio" ...
                    "mean_q_R2" "median_q_R2" ...
                    "mean_q_RMSE_m" ...
                    "mean_amplitudeError_m" ...
                    "median_phaseDelay_deg" ...
                    "mean_qThd_meas" "mean_qThd_pred" ...
                    "mean_P_R2" "median_P_R2"];
        for s = nameList
            calib.(prefix + s) = NaN;
        end
        return;
    end

    Pm = results.Pmeas_mean_W(mask);
    Pp = results.Ppred_mean_W(mask);
    rat = Pp ./ Pm;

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

    calib.(prefix + "mean_qAmpRatio") = ...
        mean(results.qAmp_ratio_pred_over_meas(mask), 'omitnan');
    calib.(prefix + "median_qAmpRatio") = ...
        median(results.qAmp_ratio_pred_over_meas(mask), 'omitnan');

    calib.(prefix + "mean_qdotRMSRatio") = ...
        mean(results.qdotRMS_ratio_pred_over_meas(mask), 'omitnan');
    calib.(prefix + "median_qdotRMSRatio") = ...
        median(results.qdotRMS_ratio_pred_over_meas(mask), 'omitnan');

    calib.(prefix + "mean_q_R2")              = mean(results.q_R2(mask), 'omitnan');
    calib.(prefix + "median_q_R2")            = median(results.q_R2(mask), 'omitnan');
    calib.(prefix + "mean_q_RMSE_m")          = mean(results.q_RMSE_m(mask), 'omitnan');
    calib.(prefix + "mean_amplitudeError_m")  = mean(results.q_amplitude_error_m(mask), 'omitnan');
    calib.(prefix + "median_phaseDelay_deg")  = median(results.q_phase_delay_deg(mask), 'omitnan');
    calib.(prefix + "mean_qThd_meas")         = mean(results.qThd_meas(mask), 'omitnan');
    calib.(prefix + "mean_qThd_pred")         = mean(results.qThd_pred(mask), 'omitnan');
    calib.(prefix + "mean_P_R2")              = mean(results.P_R2(mask), 'omitnan');
    calib.(prefix + "median_P_R2")            = median(results.P_R2(mask), 'omitnan');
end


function plot_predicted_vs_measured_power(results, outDir, opt)
    m = results.status == "ok" & ...
        isfinite(results.Pmeas_mean_W) & ...
        isfinite(results.Ppred_mean_W) & ...
        results.Pmeas_mean_W > 0;
    if nnz(m) < 1; return; end

    isTrain   = m & (results.split == "train");
    isHoldout = m & (results.split == "holdout");

    x_all = results.Pmeas_mean_W(m);
    y_all = results.Ppred_mean_W(m);
    beta = sum(x_all.*y_all) / max(sum(x_all.^2), eps);

    fig = figure('Color','w', 'Name', 'Predicted vs measured power');

    if any(isTrain)
        scatter(results.Pmeas_mean_W(isTrain), results.Ppred_mean_W(isTrain), ...
                42, 'o', 'filled', 'MarkerFaceAlpha', 0.85, ...
                'DisplayName', sprintf('train (n = %d)', nnz(isTrain)));
        hold on;
    end
    if any(isHoldout)
        scatter(results.Pmeas_mean_W(isHoldout), results.Ppred_mean_W(isHoldout), ...
                90, 'd', 'filled', 'MarkerEdgeColor', 'k', 'LineWidth', 0.6, ...
                'DisplayName', sprintf('holdout (n = %d)', nnz(isHoldout)));
        hold on;
    end

    mx = max([x_all; y_all]) * 1.08;
    plot([0 mx], [0 mx], 'k--', 'LineWidth', 1.2, 'DisplayName', '1:1');
    plot([0 mx], beta.*[0 mx], '-', 'LineWidth', 1.1, ...
         'DisplayName', sprintf('zero-intercept fit: P_{pred} = %.3f P_{meas}', beta));

    grid on; axis equal;
    xlim([0 mx]); ylim([0 mx]);
    xlabel('measured mean bypass-path power (W)');
    ylabel('predicted mean bypass-path power (W)');
    title(sprintf('Coupled validation (fixed parameters); N = %d runs', nnz(m)));
    legend('Location','northwest');

    exportgraphics(fig, fullfile(outDir, 'fig_predicted_vs_measured_power.png'), ...
                   'Resolution', opt.figureDPI);
    close(fig);
end


function plot_predicted_vs_measured_amplitude(results, outDir, opt)
    m = results.status == "ok" & ...
        isfinite(results.qHalfPeakToPeak_meas_m) & ...
        isfinite(results.qHalfPeakToPeak_pred_m);
    if nnz(m) < 1; return; end

    isTrain   = m & (results.split == "train");
    isHoldout = m & (results.split == "holdout");

    x = results.qHalfPeakToPeak_meas_m(m);
    y = results.qHalfPeakToPeak_pred_m(m);

    fig = figure('Color','w', 'Name', 'Predicted vs measured carriage amplitude');

    if any(isTrain)
        scatter(results.qHalfPeakToPeak_meas_m(isTrain), ...
                results.qHalfPeakToPeak_pred_m(isTrain), ...
                42, 'o', 'filled', 'MarkerFaceAlpha', 0.85, ...
                'DisplayName', sprintf('train (n = %d)', nnz(isTrain)));
        hold on;
    end
    if any(isHoldout)
        scatter(results.qHalfPeakToPeak_meas_m(isHoldout), ...
                results.qHalfPeakToPeak_pred_m(isHoldout), ...
                90, 'd', 'filled', 'MarkerEdgeColor', 'k', 'LineWidth', 0.6, ...
                'DisplayName', sprintf('holdout (n = %d)', nnz(isHoldout)));
        hold on;
    end

    mx = max([x; y]) * 1.08;
    plot([0 mx], [0 mx], 'k--', 'LineWidth', 1.2, 'DisplayName', '1:1');

    grid on; axis equal;
    xlim([0 mx]); ylim([0 mx]);
    xlabel('measured carriage half peak-to-peak (m)');
    ylabel('predicted carriage half peak-to-peak (m)');
    title(sprintf('Coupled kinematic prediction; N = %d runs', nnz(m)));
    legend('Location','northwest');

    exportgraphics(fig, fullfile(outDir, 'fig_predicted_vs_measured_amplitude.png'), ...
                   'Resolution', opt.figureDPI);
    close(fig);
end


function plot_q_r2_by_group(results, outDir, opt)
    m = results.status == "ok" & isfinite(results.q_R2);
    if nnz(m) < 1; return; end

    grp = results.group(m);
    R2  = results.q_R2(m);

    [u, ~, ic] = unique(grp);
    means = NaN(numel(u),1);
    medians = NaN(numel(u),1);
    counts  = zeros(numel(u),1);
    for k = 1:numel(u)
        means(k)   = mean(R2(ic == k), 'omitnan');
        medians(k) = median(R2(ic == k), 'omitnan');
        counts(k)  = nnz(ic == k);
    end

    fig = figure('Color','w', 'Name', 'q-R2 by group');
    hold on;
    for k = 1:numel(u)
        scatter(k*ones(counts(k),1) + 0.1*(rand(counts(k),1)-0.5), ...
                R2(ic == k), 36, 'filled', 'MarkerFaceAlpha', 0.6);
    end
    plot(1:numel(u), means, 'k_', 'MarkerSize', 24, 'LineWidth', 2.0);
    plot(1:numel(u), medians, 'kx', 'MarkerSize', 10, 'LineWidth', 1.5);

    grid on;
    xlim([0.5, numel(u)+0.5]);
    ylim([min(0, min(R2)-0.05), 1.02]);
    xticks(1:numel(u));
    xticklabels(u);
    xtickangle(15);
    ylabel('coefficient of determination R^2 of q(t)');
    title('Carriage-motion prediction quality by experiment group');

    yLimits = ylim;
    for k = 1:numel(u)
        text(k, yLimits(1) + 0.03*diff(yLimits), sprintf('n=%d', counts(k)), ...
             'HorizontalAlignment','center', 'FontSize', 9);
    end

    exportgraphics(fig, fullfile(outDir, 'fig_q_r2_by_group.png'), ...
                   'Resolution', opt.figureDPI);
    close(fig);
end


function print_summary(calib)
    fprintf('\n=================== COUPLED VALIDATION SUMMARY =============\n');
    fprintf('Total runs                        : %d\n', calib.nRuns);
    fprintf('Train / holdout                   : %d / %d (seed = %d)\n', ...
        calib.train_n, calib.holdout_n, calib.holdoutRandomSeed);
    fprintf('\nFrozen parameters:\n');
    fprintf('  Rcoil per branch                : %.4g Ohm\n', calib.Rcoil_per_branch_Ohm);
    fprintf('  emScaleFactor                   : %.5f\n', calib.emScaleFactor);
    fprintf('  c_visc                          : %.4g N s/m\n', calib.c_visc_Ns_per_m);
    fprintf('  Fc                              : %.4g N\n', calib.Fc_N);
    fprintf('  vSmooth                         : %.4g m/s\n', calib.vSmooth_mps);
    fprintf('  ropeForceScale                  : %.4f  (target fn = %.3f Hz)\n', ...
        calib.ropeForceScale, calib.target_fn_Hz);
    fprintf('  coupled magnetic phase offset   : %.6g m\n', ...
        calib.coupledMagneticPhaseOffset_m);

    print_metric_block('Train set',   calib, "train_");
    if calib.holdout_n > 0
        print_metric_block('Holdout set', calib, "holdout_");
    end
    print_metric_block('All runs',    calib, "all_");
    fprintf('=============================================================\n');
end


function print_metric_block(label, calib, prefix)
    fprintf('\n%s (n = %d)\n', label, calib.(prefix + "n"));
    fprintf('  mean Pmeas / Ppred              : %.4g / %.4g W\n', ...
        calib.(prefix + "meanMeasuredPower_W"), ...
        calib.(prefix + "meanPredictedPower_W"));
    fprintf('  power mean / median ratio       : %.4f / %.4f\n', ...
        calib.(prefix + "meanRatio"), calib.(prefix + "medianRatio"));
    fprintf('  power std ratio                 : %.4f\n', ...
        calib.(prefix + "stdRatio"));
    fprintf('  power zero-intercept slope      : %.4f\n', ...
        calib.(prefix + "zeroInterceptSlope_Ppred_over_Pmeas"));
    fprintf('  qAmp ratio mean / median        : %.4f / %.4f\n', ...
        calib.(prefix + "mean_qAmpRatio"), ...
        calib.(prefix + "median_qAmpRatio"));
    fprintf('  qdot RMS ratio mean / median    : %.4f / %.4f\n', ...
        calib.(prefix + "mean_qdotRMSRatio"), ...
        calib.(prefix + "median_qdotRMSRatio"));
    fprintf('  q-R^2 mean / median             : %.4f / %.4f\n', ...
        calib.(prefix + "mean_q_R2"), calib.(prefix + "median_q_R2"));
    fprintf('  q amplitude error (mean)        : %+.4f m\n', ...
        calib.(prefix + "mean_amplitudeError_m"));
    fprintf('  q phase delay (median)          : %+.2f deg\n', ...
        calib.(prefix + "median_phaseDelay_deg"));
    fprintf('  q THD meas / pred (mean)        : %.4f / %.4f\n', ...
        calib.(prefix + "mean_qThd_meas"), calib.(prefix + "mean_qThd_pred"));
    fprintf('  power waveform R^2 mean/median  : %.4f / %.4f\n', ...
        calib.(prefix + "mean_P_R2"), calib.(prefix + "median_P_R2"));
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
