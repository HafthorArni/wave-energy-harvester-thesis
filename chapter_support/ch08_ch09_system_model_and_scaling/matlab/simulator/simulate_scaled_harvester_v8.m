function results = simulate_scaled_harvester_v8(design, excitation, opt)
%SIMULATE_SCALED_HARVESTER_V8  Single-design forward simulation of a scaled
% sealed-internal linear EM wave-energy harvester under one imposed
% base-excitation condition, with optional state-dependent external-load
% support.
%
%   results = simulate_scaled_harvester_v8(design, excitation, opt)
%
% Optional dynamic-load model:
%   excitation.R_load_fn   function handle of the form
%                          R_Ohm = R_load_fn(t, q, qdot)
%                          returning the instantaneous external load
%                          resistance seen by the coil network.
%
% When R_load_fn is supplied, the load is re-evaluated at every RK4 substep
% and the electrical post-processing recomputes voltage, current, and power
% using the realised R(t) trace. When R_load_fn is empty, the simulator uses
% fixed-load behaviour through excitation.R_load_Ohm.
%
% Additional result fields for dynamic-load runs:
%   results.R_load_trace_Ohm      vector of R(t) sampled at kept t_s
%   results.R_load_dynamic        boolean flag
%   results.R_load_mean_Ohm       time-mean of R_load_trace_Ohm
%   results.R_load_min_Ohm        min of R_load_trace_Ohm
%   results.R_load_max_Ohm        max of R_load_trace_Ohm
%
% See also: simulate_scaled_harvester_v7, pde_build_lookup,
%           pde_electrical_model, pde_em_force_fast.

    if nargin < 1, design     = struct(); end
    if nargin < 2, excitation = struct(); end
    if nargin < 3, opt        = struct(); end

    % Make helper folder visible. Helpers live under <thisDir>/helpers.
    scriptDir = fileparts(mfilename('fullpath'));
    helpersDir = fullfile(scriptDir, 'helpers');
    if exist(helpersDir, 'dir')
        addpath(helpersDir, '-begin');
    end

    % ----- Resolve options, defaults, JSON calibration -----
    [design, excitation, opt] = apply_defaults(design, excitation, opt, scriptDir);

    % ----- Build prototype/coil parameter struct used by the helpers -----
    p = build_p_struct(design, opt);

    % ----- Build PDE K(q) lookup once (cached by signature) -----
    p.lookup = pde_build_lookup(opt.pdeFieldCsvPath, opt.pdeFieldJsonPath, ...
                                 p, opt);

    % ----- Build base-excitation function handles -----
    base = build_base_excitation(excitation, opt);

    % ----- Either run one fixed-load simulation or a load search -----
    do_search = isfield(excitation, 'R_load_search') && ...
                ~isempty(excitation.R_load_search) && excitation.R_load_search;

    if do_search
        results = run_load_search(design, excitation, opt, p, base);
    else
        Rload_Ohm = excitation.R_load_Ohm;
        results   = run_single_simulation(design, excitation, opt, ...
                                          p, base, Rload_Ohm);
        results.R_load_opt_Ohm = NaN;
    end
end


%% ====================================================================
%%                          DEFAULTS
%% ====================================================================

function [design, excitation, opt] = apply_defaults(design, excitation, ...
                                                    opt, scriptDir)
% Fill any missing fields with validated bench-prototype defaults.

    % ----- Numerical / integration -----
    opt = setdefault(opt, 'dt_s',                1e-3);
    opt = setdefault(opt, 'nWarmupPeriods',      2);
    opt = setdefault(opt, 'nSimPeriods',         20);
    opt = setdefault(opt, 'vSmooth_mps',         0.004);

    % ----- EM / electrical baseline (locked from chapter 8 brief) -----
    opt = setdefault(opt, 'coilConnection',      'parallel_exact');
    opt = setdefault(opt, 'pdeModelMode',        'periodic_window');
    opt = setdefault(opt, 'Rcoil_per_branch_Ohm', 10.2);
    opt = setdefault(opt, 'Rshunt_Ohm',          0.2);
    opt = setdefault(opt, 'RleadContact_Ohm',    0.0);
    opt = setdefault(opt, 'emScaleFactor',       0.952);

    % PDE field map paths
    opt = setdefault(opt, 'pdeFieldDir', ...
                          fullfile(scriptDir, '..', '..', 'data', 'pde_fields'));
    opt = setdefault(opt, 'pdeFieldCsvPath', ...
                          fullfile(opt.pdeFieldDir, ...
                                    'field_PDE_case_A_coil_window.csv'));
    opt = setdefault(opt, 'pdeFieldJsonPath', ...
                          fullfile(opt.pdeFieldDir, ...
                                    'field_PDE_case_A_coil_window.json'));
    opt = setdefault(opt, 'pdeLookupPointsPerPeriod', 1200);
    opt = setdefault(opt, 'pdeCacheFolder', ...
                          fullfile(scriptDir, 'output_pde_cache'));
    opt = setdefault(opt, 'forceRebuildPdeLookup', false);

    % Full-rod-mode params (unused in periodic_window default; provided
    % only so pde_build_lookup's cache signature is well defined).
    opt = setdefault(opt, 'fullRodEquilibriumZ_m',     0.73);
    opt = setdefault(opt, 'fullRodQPositiveDirection', +1);
    opt = setdefault(opt, 'fullRodQMin_m',             -0.66);
    opt = setdefault(opt, 'fullRodQMax_m',              0.21);
    opt = setdefault(opt, 'fullRodLookupStep_m',        1e-4);
    opt = setdefault(opt, 'fullRodLookupMargin_m',      0.015);

    % JSON calibration override (silently uses JSON if present)
    opt = setdefault(opt, 'emCalibrationJsonPath', ...
                          fullfile(scriptDir, '..', '..', 'results', '00_model_calibration', ...
                                   '01_em_replay', 'em_replay_calibration.json'));
    opt = maybe_apply_json_calibration(opt);

    % ----- Packaging / feasibility -----
    opt = setdefault(opt, 'packagingLimit_m',       1.8);
    opt = setdefault(opt, 'targetPower_W',          10.0);
    opt = setdefault(opt, 'maxCoilCurrent_A',       5.0);

    % ----- Friction-scaling references (prototype anchor) -----
    opt = setdefault(opt, 'm_ref_kg',               6.5);
    opt = setdefault(opt, 'carriageLength_ref_m',   0.14);
    opt = setdefault(opt, 'Fc_ref_N',               0.95);

    % ----- Design defaults (validated bench prototype) -----
    design = setdefault(design, 'nCoils',             3);
    design = setdefault(design, 'm_kg',               6.5);
    design = setdefault(design, 'fn_target_Hz',       0.823);
    design = setdefault(design, 'carriageLength_m',   0.14);
    design = setdefault(design, 'endMargin_m',        0.05);
    design = setdefault(design, 'k3_N_per_m3',        0.0);
    design = setdefault(design, 'c_visc_Ns_per_m',    3.40);
    design = setdefault(design, 'Fc_N',               0.95);
    design = setdefault(design, 'Fc_scaling_rule',    'none');

    % ----- v7 ADDITION: soft-stop (bumper) parameters. OFF by default.
    % When k_stop_N_per_m == 0 AND c_stop_Ns_per_m == 0 the simulator
    % bypasses the stop-force computation in rhs_scaled entirely, making
    % the RHS code path unchanged to the earlier simulator path.
    design = setdefault(design, 'k_stop_N_per_m',     0.0);
    design = setdefault(design, 'q_stop_m',           0.0);
    design = setdefault(design, 'n_stop_exponent',    2.0);
    design = setdefault(design, 'c_stop_Ns_per_m',    0.0);
    % v7 package-derived stop metadata. These are not required for the
    % force law, but they let the sweep distinguish normal bumper contact
    % from hard bottom-out against the physical package.
    design = setdefault(design, 'q_hard_limit_m',     Inf);
    design = setdefault(design, 'x_bump_max_m',       Inf);
    design = setdefault(design, 'F_stop_design_N',    NaN);
    design = setdefault(design, 'package_limit_m',    opt.packagingLimit_m);

    design = setdefault(design, 'turnsPerCoil',           800);
    design = setdefault(design, 'coilID_mm',              29.2);
    design = setdefault(design, 'coilOD_mm',              45.8);
    design = setdefault(design, 'coilActiveLength_mm',    27.0);
    design = setdefault(design, 'coilRadialLayers',       16);
    design = setdefault(design, 'coilAxialTurnsPerLayer', 50);
    design = setdefault(design, 'magneticPeriod_m',       0.060);
    design = setdefault(design, 'coilPitch_m',            0.030);

    % Coil layout: if not provided, generate centred 30 mm pitch offsets
    % and alternating polarity. For nCoils = 3 this reproduces the
    % prototype layout [-0.030, 0, +0.030] m with polarity [1, -1, 1].
    if ~isfield(design, 'coilCenterOffsets_m') || ...
            isempty(design.coilCenterOffsets_m)
        design.coilCenterOffsets_m = make_coil_offsets(design.nCoils, ...
                                                        design.coilPitch_m);
    end
    if ~isfield(design, 'coilPolarity') || isempty(design.coilPolarity)
        design.coilPolarity = make_alternating_polarity(design.nCoils);
    end
    if numel(design.coilCenterOffsets_m) ~= design.nCoils
        error(['design.coilCenterOffsets_m has %d entries but ' ...
               'design.nCoils = %d.'], ...
              numel(design.coilCenterOffsets_m), design.nCoils);
    end
    if numel(design.coilPolarity) ~= design.nCoils
        error('design.coilPolarity has %d entries but design.nCoils = %d.', ...
              numel(design.coilPolarity), design.nCoils);
    end

    % Apply Coulomb friction scaling rule (overrides design.Fc_N).
    design.Fc_N = apply_friction_scaling(design, opt);

    % ----- Excitation defaults -----
    excitation = setdefault(excitation, 'mode',            'sinusoid');
    excitation = setdefault(excitation, 'A_base_m',        0.17);
    excitation = setdefault(excitation, 'T_base_s',        1.2);
    excitation = setdefault(excitation, 'R_load_Ohm',      9.8);
    excitation = setdefault(excitation, 'R_load_search',   false);
    excitation = setdefault(excitation, 'R_load_range_Ohm', ...
                            logspace(-1, 3, 41));

    % v8 ADDITION: optional dynamic-load control law. When non-empty, this
    % function handle is evaluated at every RK4 substep and at every kept
    % timestep during electrical post-processing. The handle MUST accept
    % three scalar arguments (t, q, qdot) and return a finite, positive
    % scalar resistance in Ohms (Inf is also allowed: open circuit).
    excitation = setdefault(excitation, 'R_load_fn',       []);
    if ~isempty(excitation.R_load_fn)
        if ~isa(excitation.R_load_fn, 'function_handle')
            error(['excitation.R_load_fn must be a function handle of ' ...
                   'the form R_Ohm = f(t, q, qdot).']);
        end
        % Light sanity check: probe at (0,0,0). A control law that errors
        % at the trivial state cannot be integrated.
        try
            R_probe = excitation.R_load_fn(0, 0, 0);
        catch ME
            error(['excitation.R_load_fn raised an error when probed at ' ...
                   '(t,q,qdot)=(0,0,0): %s'], ME.message);
        end
        if ~isscalar(R_probe) || ~isreal(R_probe) || isnan(R_probe) || R_probe < 0
            error(['excitation.R_load_fn must return a non-negative real ' ...
                   'scalar (Inf allowed). Got %s.'], mat2str(R_probe));
        end
    end
end


function s = setdefault(s, name, value)
    if ~isfield(s, name) || isempty(s.(name))
        s.(name) = value;
    end
end


function opt = maybe_apply_json_calibration(opt)
% If the EM replay calibration JSON exists, use its EM scale factor and
% measured per-branch coil resistance. Otherwise leave the locked
% baseline defaults in place. This means the simulator runs even if the
% JSON has not been generated yet.
    if ~isfile(opt.emCalibrationJsonPath); return; end
    try
        txt = fileread(opt.emCalibrationJsonPath);
        J = jsondecode(txt);
    catch
        return;  % corrupt JSON; silently fall back to defaults
    end

    if isfield(J, 'emScaleFactor') && isfinite(J.emScaleFactor)
        opt.emScaleFactor = J.emScaleFactor;
    end
    if isfield(J, 'Rcoil_per_branch_Ohm') && isfinite(J.Rcoil_per_branch_Ohm)
        opt.Rcoil_per_branch_Ohm = J.Rcoil_per_branch_Ohm;
    end
    if isfield(J, 'Rshunt_Ohm') && isfinite(J.Rshunt_Ohm)
        opt.Rshunt_Ohm = J.Rshunt_Ohm;
    end
    if isfield(J, 'RleadContact_Ohm') && isfinite(J.RleadContact_Ohm)
        opt.RleadContact_Ohm = J.RleadContact_Ohm;
    end
    if isfield(J, 'coilConnection') && ~isempty(J.coilConnection)
        opt.coilConnection = char(J.coilConnection);
    end
    if isfield(J, 'pdeModelMode') && ~isempty(J.pdeModelMode)
        opt.pdeModelMode = char(J.pdeModelMode);
    end
end


function offsets = make_coil_offsets(nCoils, pitch_m)
    if nCoils <= 0
        offsets = [];
        return;
    end
    centers = ((1:nCoils) - (nCoils + 1)/2) * pitch_m;
    offsets = centers(:).';
end


function polarity = make_alternating_polarity(nCoils)
    if nCoils <= 0
        polarity = [];
        return;
    end
    polarity = ones(1, nCoils);
    polarity(2:2:end) = -1;
end


function Fc = apply_friction_scaling(design, opt)
% Scale the Coulomb friction parameter according to a chosen rule. The
% prototype reference is m_ref_kg, carriageLength_ref_m, Fc_ref_N from
% the bench-side calibration.
    rule = string(design.Fc_scaling_rule);
    switch lower(rule)
        case "none"
            Fc = design.Fc_N;
        case "proportional_to_mass"
            Fc = opt.Fc_ref_N * design.m_kg / opt.m_ref_kg;
        case "proportional_to_carriage_length"
            Fc = opt.Fc_ref_N * design.carriageLength_m ...
                              / opt.carriageLength_ref_m;
        otherwise
            warning(['Unknown design.Fc_scaling_rule "%s"; using ' ...
                     'design.Fc_N = %.4g N as-is.'], ...
                    char(rule), design.Fc_N);
            Fc = design.Fc_N;
    end
end


%% ====================================================================
%%                  P-STRUCT (FOR HELPER COMPATIBILITY)
%% ====================================================================

function p = build_p_struct(design, opt)
% Translate the design + opt structs into the field-name shape that
% pde_build_lookup and pde_electrical_model expect.
    p = struct();
    p.nCoils                  = design.nCoils;
    p.turnsPerCoil            = design.turnsPerCoil;
    p.coilID_mm               = design.coilID_mm;
    p.coilOD_mm               = design.coilOD_mm;
    p.coilActiveLength_mm     = design.coilActiveLength_mm;
    p.coilRadialLayers        = design.coilRadialLayers;
    p.coilAxialTurnsPerLayer  = design.coilAxialTurnsPerLayer;
    p.coilCenterOffsets_m     = design.coilCenterOffsets_m;
    p.coilPolarity            = design.coilPolarity;
    p.magneticPeriod_m        = design.magneticPeriod_m;

    p.Rcoil_Ohm               = opt.Rcoil_per_branch_Ohm;
    p.Rshunt_Ohm              = opt.Rshunt_Ohm;
    p.RleadContact_Ohm        = opt.RleadContact_Ohm;

    p.m_kg                    = design.m_kg;
end


%% ====================================================================
%%                       BASE EXCITATION
%% ====================================================================

function base = build_base_excitation(excitation, opt) %#ok<INUSD>
% Return a base struct with handles base.y(t) and base.ydd(t) and a
% representative period_s. This is deliberately structured around
% function handles so stochastic forcing (JONSWAP, measured buoy heave)
% can be slotted in by replacing the handles without touching the ODE
% integrator.
%
% STOCHASTIC-FORCING STUB
%   To add JONSWAP forcing later:
%     1. Generate y(t) on a uniform t-grid from an inverse-FFT of the
%        chosen wave spectrum (with phase randomisation).
%     2. Differentiate twice numerically (or build ydd analytically
%        from omega^2 * spectrum) to get ydd_grid.
%     3. Pack into base.t_grid_s, base.y_grid_m, base.ydd_grid and
%        wire interp1 handles into base.y / base.ydd, exactly as the
%        timeseries branch below already does.
%   The rest of this function and rhs_scaled need no changes.

    base = struct();
    base.mode = string(excitation.mode);

    switch base.mode
        case "sinusoid"
            A = excitation.A_base_m;
            T = excitation.T_base_s;
            if ~isfinite(T) || T <= 0
                error('excitation.T_base_s must be a positive scalar.');
            end
            omega = 2*pi / T;

            base.period_s  = T;
            base.A_base_m  = A;
            base.omega     = omega;
            base.y         = @(tt) A .* sin(omega .* tt);
            base.ydd       = @(tt) -omega^2 .* A .* sin(omega .* tt);

        case "timeseries"
            if ~isfield(excitation, 't_s') || ~isfield(excitation, 'y_m')
                error(['excitation.mode = "timeseries" requires fields ' ...
                       'excitation.t_s and excitation.y_m.']);
            end
            t = excitation.t_s(:);
            y = excitation.y_m(:);

            mask = isfinite(t) & isfinite(y);
            t = t(mask); y = y(mask);
            [t, ix] = sort(t);
            y = y(ix);
            keep = [true; diff(t) > 0];
            t = t(keep); y = y(keep);

            if numel(t) < 4
                error(['excitation.t_s / excitation.y_m must have at ' ...
                       'least 4 unique finite samples.']);
            end

            % Resample to a uniform grid for robust second-derivative
            % computation.
            dt_uniform = median(diff(t));
            tu = (t(1) : dt_uniform : t(end)).';
            if tu(end) < t(end), tu(end+1,1) = t(end); end
            yu = interp1(t, y, tu, 'pchip');

            % Second derivative by central differences (Neumann ends).
            ydd_u = zeros(size(yu));
            ydd_u(2:end-1) = (yu(3:end) - 2*yu(2:end-1) + yu(1:end-2)) ...
                              ./ (dt_uniform.^2);
            ydd_u(1)   = ydd_u(2);
            ydd_u(end) = ydd_u(end-1);

            % Period: prefer user-provided value, otherwise use the full
            % record duration as a coarse representative period for
            % warmup/sim-window sizing and metric windows.
            if isfield(excitation, 'period_s') && ~isempty(excitation.period_s)
                base.period_s = excitation.period_s;
            else
                base.period_s = tu(end) - tu(1);
            end

            base.t_grid_s = tu;
            base.y_grid_m = yu;
            base.ydd_grid = ydd_u;

            % Fast pchip interpolants. Using griddedInterpolant avoids the
            % repeated setup overhead of scalar interp1 calls inside the RK4
            % RHS. The ''nearest'' extrapolation is equivalent to clamping to
            % the first/last samples before pchip evaluation at the boundary.
            base.y_F   = griddedInterpolant(tu, yu,    'pchip', 'nearest');
            base.ydd_F = griddedInterpolant(tu, ydd_u, 'pchip', 'nearest');
            base.y     = @(tt) base.y_F(tt);
            base.ydd   = @(tt) base.ydd_F(tt);

        otherwise
            error(['Unknown excitation.mode "%s". Supported modes: ' ...
                   '"sinusoid", "timeseries".'], char(base.mode));
    end
end


%% ====================================================================
%%                       SINGLE SIMULATION
%% ====================================================================

function results = run_single_simulation(design, excitation, opt, ...
                                         p, base, R_load_Ohm)
% Integrate one (design, excitation, R_load) point and return a rich
% results struct.

    % ----- Mechanical / restoring law (abstract effective stiffness) ---
    p.k_eff = design.m_kg * (2*pi*design.fn_target_Hz)^2;
    p.k3    = design.k3_N_per_m3;

    % ----- v7 ADDITION: soft-stop bumper parameters ---
    % use_stops is a single boolean flag checked once per RHS call. When
    % FALSE the rhs_scaled code path is unchanged to the
    % original simulate_scaled_harvester.m. We treat stops as ACTIVE only
    % if k_stop > 0 OR c_stop > 0, since either alone produces a non-zero
    % stop force.
    p.k_stop          = design.k_stop_N_per_m;
    p.q_stop          = design.q_stop_m;
    p.n_stop          = design.n_stop_exponent;
    p.c_stop          = design.c_stop_Ns_per_m;
    p.q_hard_limit    = design.q_hard_limit_m;
    p.x_bump_max      = design.x_bump_max_m;
    p.F_stop_design_N = design.F_stop_design_N;
    p.package_limit_m = design.package_limit_m;
    p.use_stops       = (p.k_stop > 0) || (p.c_stop > 0);
    if p.use_stops && (~isfinite(p.q_stop) || p.q_stop < 0)
        error(['design.q_stop_m must be a non-negative finite scalar ' ...
               'when soft-stops are active.']);
    end

    % Mechanical losses
    p.c_visc_Ns_per_m = design.c_visc_Ns_per_m;
    p.Fc_N            = design.Fc_N;
    p.vSmooth_mps     = opt.vSmooth_mps;

    % ----- Per-run electrical loading -----
    p.load_Ohm = R_load_Ohm;
    if isinf(R_load_Ohm)
        p.RloadPath_Ohm = inf;
    else
        p.RloadPath_Ohm = R_load_Ohm + p.Rshunt_Ohm + p.RleadContact_Ohm;
    end

    % v8 ADDITION: stash the dynamic-load handle on p so rhs_scaled can
    % evaluate it per substep. When the handle is empty the RHS uses the
    % constant p.RloadPath_Ohm set above, recovering v7 behaviour exactly.
    if isfield(excitation, 'R_load_fn') && ~isempty(excitation.R_load_fn)
        p.R_load_fn       = excitation.R_load_fn;
        p.use_dynamic_R   = true;
        p.R_load_baseline = R_load_Ohm;   % retained for diagnostics only
    else
        p.R_load_fn       = [];
        p.use_dynamic_R   = false;
        p.R_load_baseline = R_load_Ohm;
    end

    % Store electrical options on p for the force-only RHS path. This avoids
    % constructing an option struct on every RK4 substep.
    p.elec_coilConnection = char(opt.coilConnection);
    p.elec_emScaleFactor  = opt.emScaleFactor;

    % ----- Time grid (warmup + simulation window) -----
    T_per   = base.period_s;
    Twarm   = opt.nWarmupPeriods * T_per;
    Tend    = opt.nSimPeriods    * T_per;
    tFull   = (-Twarm : opt.dt_s : Tend).';
    if tFull(end) < Tend
        tFull(end+1, 1) = Tend;
    end

    % ----- Integrate -----
    x0 = [0; 0];
    X  = integrate_rk4(tFull, x0, base, p, opt);

    % Drop the warmup window for metrics; keep the rest as the
    % steady-state record.
    keep = tFull >= 0;
    t      = tFull(keep);
    q      = X(keep, 1);
    qdot   = X(keep, 2);

    % ----- Electrical post-processing on the kept window -----
    optElec = struct('coilConnection', opt.coilConnection, ...
                     'emScaleFactor',  opt.emScaleFactor);

    % v8 ADDITION: if a dynamic-load control law is active, the load
    % resistance changes over time and the electrical metrics must be
    % computed per kept timestep with the realised R(t). Otherwise fall
    % back to the v7 single-batch call (unchanged).
    if p.use_dynamic_R
        [elec, R_load_trace] = compute_dynamic_electrical(q, qdot, t, ...
                                                          p, excitation, optElec);
    else
        elec = pde_electrical_model(q, qdot, p, optElec);
        R_load_trace = repmat(R_load_Ohm, size(t));
    end

    Vload   = elec.load_voltage_V;
    Iload   = elec.load_current_A;
    Pavail  = elec.p_external_W;     % POWER CONVENTION: load only
    Pbypass = elec.p_bypass_W;       % load + shunt + lead contact

    % ----- Per-coil current -----
    Icoil_rms_per_branch = rms(elec.current_branch_A, 1);
    Icoil_rms_max        = max(Icoil_rms_per_branch);

    % ----- Stroke / packaging -----
    qMin  = min(q, [], 'omitnan');
    qMax  = max(q, [], 'omitnan');
    qPP   = qMax - qMin;
    Lrod_required = design.carriageLength_m + qPP + 2*design.endMargin_m;

    % ----- Power metrics -----
    Pload_mean   = mean(Pavail,  'omitnan');
    Pbypass_mean = mean(Pbypass, 'omitnan');
    Pavail_mean  = Pload_mean;       % Pavail = Pload; helper exposes both
    Pavail_std   = std(Pavail,   'omitnan');

    Vload_rms  = rms(Vload);
    Vload_peak = max(abs(Vload), [], 'omitnan');
    Iload_rms  = rms(Iload);
    Iload_peak = max(abs(Iload), [], 'omitnan');

    % ----- Effective damping (for diagnostic / scaling interpretation) -
    % c_em_eff approximated from electrical-power flow into the load
    % path normalised by mean square velocity. This is the form
    % suggested in the chapter 8 brief and is robust to nearly any
    % motion that has finite kinetic energy.
    qdotSqMean = mean(qdot.^2, 'omitnan');
    if isfinite(qdotSqMean) && qdotSqMean > eps
        c_em_eff = Pavail_mean / qdotSqMean;
    else
        c_em_eff = NaN;
    end

    % Coulomb-equivalent viscous damping at the operating amplitude
    % (Chapter 7 form): c_coulomb_eq = 4 * Fc / (pi * omega * X), with
    % X = half peak-to-peak. Use omega from base period when available,
    % and the design natural frequency as a fallback.
    X_amp = 0.5 * qPP;
    if isfinite(base.period_s) && base.period_s > 0
        omega_op = 2*pi / base.period_s;
    else
        omega_op = 2*pi * design.fn_target_Hz;
    end
    if isfinite(X_amp) && X_amp > eps && isfinite(omega_op) && omega_op > eps
        c_coulomb_equiv = 4 * design.Fc_N / (pi * omega_op * X_amp);
    else
        c_coulomb_equiv = 0;
    end

    c_total_eff = design.c_visc_Ns_per_m;
    if isfinite(c_em_eff),       c_total_eff = c_total_eff + c_em_eff;       end
    if isfinite(c_coulomb_equiv),c_total_eff = c_total_eff + c_coulomb_equiv; end

    omega_n  = 2*pi * design.fn_target_Hz;
    if omega_n > eps && design.m_kg > eps
        zeta_eff = c_total_eff / (2 * design.m_kg * omega_n);
    else
        zeta_eff = NaN;
    end

    % ----- v7 ADDITION: package-derived bumper diagnostics -----
    % Force-law convention: F_stop is the positive restoring term that is
    % SUBTRACTED in the equation of motion. Positive F_stop therefore acts
    % against positive q. Contact damping is approach-only so the stop
    % dissipates energy while the carriage moves into the bumper, but does
    % not artificially pull the carriage into the bumper during rebound.
    stop_diag = compute_stop_diagnostics_v7(q, qdot, t, p);

    % Carriage acceleration estimate after warmup. This is a diagnostic
    % acceleration of the moving carriage relative coordinate, not buoy
    % absolute heave acceleration. It is sufficient for comparing bumper
    % severity across candidates.
    if numel(t) >= 3
        qdd_est = gradient(qdot, t);
        a_carriage_peak_mps2 = max(abs(qdd_est), [], 'omitnan');
    else
        a_carriage_peak_mps2 = NaN;
    end

    % ----- Feasibility flags -----
    motionOK  = all(isfinite(q)) && all(isfinite(qdot)) && ...
                isfinite(qPP)    && isreal(qPP);
    rodLengthFeasible = motionOK && Lrod_required <= opt.packagingLimit_m;
    if p.use_stops && isfinite(p.q_hard_limit)
        rodLengthFeasible = motionOK && ~stop_diag.bottomed_out && ...
            max(abs(q), [], 'omitnan') <= p.q_hard_limit * (1 + 1e-6);
    end
    qStopViolation    = ~rodLengthFeasible;
    currentFeasible   = motionOK && Icoil_rms_max <= opt.maxCoilCurrent_A;
    meetsTargetPower  = motionOK && Pavail_mean   >= opt.targetPower_W;

    % "feasible" = buildable + safe (does NOT require meeting target).
    feasible = rodLengthFeasible && currentFeasible;

    status  = "ok";
    message = "";
    if ~motionOK
        status  = "non_finite_motion";
        message = "Integration produced non-finite or non-real motion.";
    end

    % ----- Pack results -----
    results = struct();
    results.status              = status;
    results.message             = message;

    results.Pavail_mean_W       = Pavail_mean;
    results.Pavail_std_W        = Pavail_std;
    results.Pload_mean_W        = Pload_mean;
    results.Pbypass_mean_W      = Pbypass_mean;

    results.Vload_rms_V         = Vload_rms;
    results.Vload_peak_V        = Vload_peak;
    results.Iload_rms_A         = Iload_rms;
    results.Iload_peak_A        = Iload_peak;
    results.Icoil_rms_A_max     = Icoil_rms_max;
    results.Icoil_rms_A_per_branch = Icoil_rms_per_branch;

    results.qPeakToPeak_m       = qPP;
    results.qMin_m              = qMin;
    results.qMax_m              = qMax;
    results.qStopViolation      = qStopViolation;

    results.c_em_eff_Ns_per_m       = c_em_eff;
    results.c_coulomb_equiv_Ns_per_m = c_coulomb_equiv;
    results.c_total_eff_Ns_per_m    = c_total_eff;
    results.zeta_eff                = zeta_eff;
    results.a_carriage_peak_mps2    = a_carriage_peak_mps2;

    results.Lrod_required_m     = Lrod_required;
    results.rodLengthFeasible   = rodLengthFeasible;
    results.currentFeasible     = currentFeasible;
    results.meetsTargetPower    = meetsTargetPower;
    results.feasible            = feasible;

    results.R_load_Ohm          = R_load_Ohm;
    results.R_load_opt_Ohm      = NaN;       % filled by load search

    % v8 ADDITION: realised dynamic-load trace and summary stats. When the
    % run used fixed R, the trace is constant and the summary stats agree
    % with results.R_load_Ohm.
    results.R_load_dynamic      = p.use_dynamic_R;
    results.R_load_trace_Ohm    = R_load_trace;
    finiteR = R_load_trace(isfinite(R_load_trace));
    if isempty(finiteR)
        results.R_load_mean_Ohm = NaN;
        results.R_load_min_Ohm  = NaN;
        results.R_load_max_Ohm  = NaN;
    else
        results.R_load_mean_Ohm = mean(finiteR);
        results.R_load_min_Ohm  = min(finiteR);
        results.R_load_max_Ohm  = max(finiteR);
    end

    results.t_s                 = t;
    results.q_m                 = q;
    results.qdot_mps            = qdot;
    results.Vload_V             = Vload;
    results.Iload_A             = Iload;
    results.Pavail_W            = Pavail;

    % v7 ADDITION: stop diagnostics (extra field; ignored by code paths
    % that only consult the original fields).
    results.stops               = stop_diag;

    results.design              = design;
    results.excitation          = excitation;
    results.opt                 = opt;
end



function stop_diag = compute_stop_diagnostics_v7(q, qdot, t, p)
% Compute bumper/contact diagnostics from the kept simulation window.
    stop_diag = struct();
    stop_diag.active             = p.use_stops;
    stop_diag.k_stop_coeff       = p.k_stop;
    stop_diag.q_stop_m           = p.q_stop;
    stop_diag.q_hard_limit_m     = p.q_hard_limit;
    stop_diag.x_bump_max_m       = p.x_bump_max;
    stop_diag.F_stop_design_N    = p.F_stop_design_N;
    stop_diag.n_stop_exponent    = p.n_stop;
    stop_diag.c_stop_Ns_per_m    = p.c_stop;

    n = numel(q);
    if ~p.use_stops || n == 0
        stop_diag.time_fraction_in_contact = 0;
        stop_diag.max_penetration_m        = 0;
        stop_diag.contact_events           = 0;
        stop_diag.bottomed_out             = false;
        stop_diag.F_stop_peak_N            = 0;
        stop_diag.F_stop_rms_N             = 0;
        stop_diag.stop_spring_energy_peak_J = 0;
        stop_diag.stop_damping_energy_J    = 0;
        stop_diag.stop_damping_mean_power_W = 0;
        stop_diag.stop_energy_per_contact_J = 0;
        return;
    end

    absq = abs(q);
    sgnq = sign(q);
    over = max(absq - p.q_stop, 0);
    inContact = over > 0;

    Fspring = zeros(size(q));
    Fdamp   = zeros(size(q));
    Espring = zeros(size(q));
    if any(inContact)
        Fspring(inContact) = p.k_stop .* over(inContact).^p.n_stop .* sgnq(inContact);
        Espring(inContact) = p.k_stop .* over(inContact).^(p.n_stop + 1) ./ (p.n_stop + 1);
        if p.c_stop > 0
            vApproach = qdot .* sgnq;
            maskApproach = inContact & (vApproach > 0);
            Fdamp(maskApproach) = p.c_stop .* vApproach(maskApproach) .* sgnq(maskApproach);
        end
    end
    Ftotal = Fspring + Fdamp;

    Pdiss = max(Fdamp .* qdot, 0);  % positive dissipated power convention
    if numel(t) >= 2
        E_damp = trapz(t, Pdiss);
        duration = max(t(end) - t(1), eps);
    else
        E_damp = 0;
        duration = eps;
    end

    stop_diag.time_fraction_in_contact = mean(double(inContact), 'omitnan');
    stop_diag.max_penetration_m        = max(over, [], 'omitnan');
    stop_diag.contact_events           = nnz(diff(double(inContact)) > 0);
    if isfinite(p.x_bump_max)
        stop_diag.bottomed_out = stop_diag.max_penetration_m > p.x_bump_max * (1 + 1e-6);
    elseif isfinite(p.q_hard_limit)
        stop_diag.bottomed_out = max(absq, [], 'omitnan') > p.q_hard_limit * (1 + 1e-6);
    else
        stop_diag.bottomed_out = false;
    end
    stop_diag.F_stop_peak_N             = max(abs(Ftotal), [], 'omitnan');
    stop_diag.F_stop_rms_N              = rms(Ftotal);
    stop_diag.stop_spring_energy_peak_J = max(Espring, [], 'omitnan');
    stop_diag.stop_damping_energy_J     = E_damp;
    stop_diag.stop_damping_mean_power_W = E_damp / duration;
    if stop_diag.contact_events > 0
        stop_diag.stop_energy_per_contact_J = E_damp / stop_diag.contact_events;
    else
        stop_diag.stop_energy_per_contact_J = 0;
    end
end

%% ====================================================================
%%      v8 DYNAMIC-LOAD ELECTRICAL POST-PROCESSING
%% ====================================================================

function [elec, R_load_trace] = compute_dynamic_electrical(q, qdot, t, ...
                                                            p, excitation, optElec)
% Recompute the electrical state on the kept window using a time-varying
% external load R(t,q,qdot). The realised R(t) is evaluated at every
% kept timestep and the existing pde_electrical_model helper is called
% in PIECEWISE-CONSTANT R chunks. Within each chunk the load is held
% constant at the chunk-mean R; using the existing helper guarantees
% the same coil-connection, shunt, and lead-contact handling as the
% fixed-load v7 path. Chunk size is chosen so that R is well-resolved
% (default ~30 kept samples per chunk ~30 ms at dt = 1 ms) while keeping
% the number of helper calls modest.
%
% Inputs
%   q, qdot, t : vectors over the kept window
%   p          : sim parameter struct, MUST contain field R_load_fn
%   excitation : original excitation struct (used only for fallbacks)
%   optElec    : as passed to pde_electrical_model
%
% Outputs
%   elec         : struct with the same fields as pde_electrical_model's
%                  return, stitched together across chunks
%   R_load_trace : vector, same size as t, of the realised external R(t)

    R_load_fn = p.R_load_fn;
    n = numel(t);

    % ---- Evaluate the control law at every kept timestep ----
    R_load_trace = zeros(n, 1);
    for i = 1:n
        Ri = R_load_fn(t(i), q(i), qdot(i));
        if ~isfinite(Ri)
            if isinf(Ri) && Ri > 0
                R_load_trace(i) = inf;
            else
                R_load_trace(i) = p.R_load_baseline;
            end
        else
            R_load_trace(i) = max(Ri, 0);
        end
    end

    % ---- Chunk the window into roughly piecewise-constant R segments ----
    % The simplest robust strategy is fixed-size chunks. We pick a chunk
    % length of ~30 samples (small relative to a wave period at dt~1 ms)
    % so the chunk-mean R is a faithful representation of R within the
    % chunk for the control laws used in the v8 study. Bang-bang control
    % laws may have sharper transitions; for those the chunk boundary
    % aliases at most one or two samples per switch, which is negligible.
    chunk_size = 30;
    n_chunks   = max(1, ceil(n / chunk_size));

    % ---- Pre-allocate by probing a single-sample call on the first
    % chunk. This avoids hard-coding the field list of
    % pde_electrical_model and is robust to future helper extensions. ----
    first_lo = 1;
    first_hi = min(chunk_size, n);
    p_probe  = p;
    R_first  = mean_finite(R_load_trace(first_lo:first_hi), p.R_load_baseline);
    p_probe.load_Ohm     = R_first;
    p_probe.RloadPath_Ohm = pathR(R_first, p);
    e_first = pde_electrical_model(q(first_lo:first_hi), ...
                                    qdot(first_lo:first_hi), ...
                                    p_probe, optElec);

    fn = fieldnames(e_first);
    elec = struct();
    for k = 1:numel(fn)
        v = e_first.(fn{k});
        if isnumeric(v) || islogical(v)
            sz = size(v);
            if sz(1) == numel(first_lo:first_hi)
                full_sz = sz; full_sz(1) = n;
                elec.(fn{k}) = zeros(full_sz, 'like', v);
                elec.(fn{k})(first_lo:first_hi, :) = v;
            else
                % Non-per-sample field (e.g. scalar metadata): just copy
                % the first chunk's value. It will be overwritten by the
                % final chunk anyway; per-sample fields are what matter
                % for the metric computations downstream.
                elec.(fn{k}) = v;
            end
        else
            elec.(fn{k}) = v;
        end
    end

    % ---- Run remaining chunks ----
    for c = 2:n_chunks
        lo = (c-1)*chunk_size + 1;
        hi = min(c*chunk_size, n);
        Rc = mean_finite(R_load_trace(lo:hi), p.R_load_baseline);
        pc = p;
        pc.load_Ohm      = Rc;
        pc.RloadPath_Ohm = pathR(Rc, p);
        ec = pde_electrical_model(q(lo:hi), qdot(lo:hi), pc, optElec);
        for k = 1:numel(fn)
            v_full  = elec.(fn{k});
            v_chunk = ec.(fn{k});
            if isnumeric(v_full) && size(v_full,1) == n && ...
                    size(v_chunk,1) == (hi - lo + 1)
                elec.(fn{k})(lo:hi, :) = v_chunk;
            end
        end
    end
end


function m = mean_finite(x, fallback)
% Mean of finite, non-Inf entries. Falls back to a supplied value if none.
    mask = isfinite(x);
    if ~any(mask)
        m = fallback;
    else
        m = mean(x(mask));
    end
end


function Rpath = pathR(R_ext, p)
% Convert external load to total load-path resistance using the same
% rule as run_single_simulation.
    if isinf(R_ext)
        Rpath = inf;
    else
        Rpath = R_ext + p.Rshunt_Ohm + p.RleadContact_Ohm;
    end
end


%% ====================================================================
%%                          LOAD SEARCH
%% ====================================================================

function results = run_load_search(design, excitation, opt, p, base)
% Coarse log-grid search over external load. Maximises Pavail_mean_W
% subject to the buildability/safety flags. Returns the winning point
% in the same shape as run_single_simulation, with a loadSearch sub-
% struct attached for traceability.

    Rgrid = excitation.R_load_range_Ohm(:);
    nR    = numel(Rgrid);
    Pmean = NaN(nR, 1);
    feas  = false(nR, 1);
    qPP   = NaN(nR, 1);
    Icoil = NaN(nR, 1);
    Lrod  = NaN(nR, 1);
    runs  = cell(nR, 1);

    for i = 1:nR
        r = run_single_simulation(design, excitation, opt, p, base, Rgrid(i));
        runs{i}  = r;
        Pmean(i) = r.Pavail_mean_W;
        feas(i)  = r.feasible;
        qPP(i)   = r.qPeakToPeak_m;
        Icoil(i) = r.Icoil_rms_A_max;
        Lrod(i)  = r.Lrod_required_m;
    end

    candidates = Pmean;
    candidates(~feas) = -Inf;
    [bestVal, idxBest] = max(candidates);

    if ~isfinite(bestVal)
        % No feasible point. Pick the maximum-power point regardless and
        % flag clearly. Stroke/current violations remain visible on the
        % returned struct via the existing feasibility flags.
        [~, idxBest] = max(Pmean);
        results = runs{idxBest};
        results.status  = "no_feasible_load";
        results.message = ['Load search found no R_load satisfying ' ...
                           'rod-length and current limits. ' ...
                           'Returned the maximum-power point as a ' ...
                           'best-effort result.'];
    else
        results = runs{idxBest};
    end

    results.R_load_opt_Ohm = Rgrid(idxBest);

    results.loadSearch = struct( ...
        'R_load_grid_Ohm',      Rgrid, ...
        'Pavail_mean_W',        Pmean, ...
        'feasible',             feas, ...
        'qPeakToPeak_m',        qPP, ...
        'Icoil_rms_A_max',      Icoil, ...
        'Lrod_required_m',      Lrod, ...
        'idxBest',              idxBest);
end


%% ====================================================================
%%                       FIXED-STEP RK4 INTEGRATOR
%% ====================================================================

function X = integrate_rk4(t, x0, base, p, opt)
% Classical fixed-step RK4. Matches the integrator used in
% validate_coupled_model.m so that bench-side validation and forward
% scaling share identical numerical behaviour.
    n = numel(t);
    X = zeros(n, 2);
    X(1, :) = x0(:).';
    for ii = 1:n-1
        dt = t(ii+1) - t(ii);
        ti = t(ii);
        xi = X(ii, :).';
        k1 = rhs_scaled(ti,        xi,           base, p, opt);
        k2 = rhs_scaled(ti + dt/2, xi + dt*k1/2, base, p, opt);
        k3 = rhs_scaled(ti + dt/2, xi + dt*k2/2, base, p, opt);
        k4 = rhs_scaled(ti + dt,   xi + dt*k3,   base, p, opt);
        X(ii+1, :) = (xi + dt * (k1 + 2*k2 + 2*k3 + k4) / 6).';
    end
end


function dx = rhs_scaled(t, x, base, p, opt) %#ok<INUSD>
% Coupled ODE right-hand side for the scaled harvester. Equation of
% motion (matches chapter 6 / chapter 8 brief, plus an OPTIONAL soft-
% stop bumper term that is bypassed entirely when p.use_stops is false):
%
%   m*qdd + c_visc*qdot + Fc*tanh(qdot/vSmooth) ...
%         + F_em(q, qdot) + F_restoring(q, qdot) + m*ydd_base(t) = 0
%
% with
%   F_restoring(q, qdot) = k_eff*q + k3*q^3 + F_stop(q, qdot)   [v7]
%   F_stop(q, qdot)      = k_stop * max(0, |q|-q_stop)^n_stop * sign(q)
%                        + c_stop*max(qdot*sign(q),0)*sign(q)
%
% When use_stops is FALSE the F_stop branch is never entered and
% F_restoring reduces to the original simulate_scaled_harvester.m form
% (k_eff*q + k3*q^3), giving unchanged output. Smoothed
% Coulomb friction is used instead of sign(qdot) for ODE well-posedness,
% exactly as in validate_coupled_model.m.

    q    = x(1);
    qdot = x(2);

    ydd = base.ydd(t);
    if numel(ydd) > 1, ydd = ydd(1); end   % defensive scalarisation

    % Restoring force (linear + global cubic). This line is identical to
    % the original simulator. The soft-stop addition is conditionally
    % appended below.
    F_restoring = p.k_eff * q + p.k3 * q.^3;

    % v7 ADDITION: soft-stop bumper. Bypassed entirely when off so the
    % code path matches simulate_scaled_harvester.m unchanged.
    if p.use_stops
        absq = abs(q);
        over = absq - p.q_stop;
        if over > 0
            % Polynomial spring penalty restoring toward |q| = q_stop.
            % sign(q) gives the correct direction: negative q -> push
            % positive, positive q -> push negative. Exponent n_stop is
            % allowed to be a real number (typical 1.5 ... 3.0).
            F_stop = p.k_stop * (over.^p.n_stop) * sign(q);

            % Optional contact damping. v7 uses approach-only damping:
            % the damper dissipates while moving into the bumper and turns
            % off during rebound. This avoids artificial rebound suction.
            if p.c_stop > 0
                vApproach = qdot * sign(q);
                if vApproach > 0
                    F_stop = F_stop + p.c_stop * vApproach * sign(q);
                end
            end

            F_restoring = F_restoring + F_stop;
        end
    end

    % Mechanical losses
    Ffric = p.Fc_N * tanh(qdot / p.vSmooth_mps);

    % v8 ADDITION: when a dynamic-load control law is supplied, update
    % p.RloadPath_Ohm before each F_em evaluation. The control law sees
    % the current state (t, q, qdot) and returns the instantaneous
    % external load. The RHS path is unchanged to v7 when
    % p.use_dynamic_R is false.
    if p.use_dynamic_R
        R_now = p.R_load_fn(t, q, qdot);
        % Defensive: reject pathological returns rather than propagate
        % NaN/Inf into the RK4 step.
        if ~isfinite(R_now)
            if isinf(R_now) && R_now > 0
                p.RloadPath_Ohm = inf;       % open circuit allowed
            else
                p.RloadPath_Ohm = p.R_load_baseline + p.Rshunt_Ohm + p.RleadContact_Ohm;
            end
        else
            R_now = max(R_now, 0);
            p.RloadPath_Ohm = R_now + p.Rshunt_Ohm + p.RleadContact_Ohm;
        end
    end

    % EM force only. The full electrical struct is intentionally not built
    % inside the RK4 hot path; it is computed once after integration for the
    % kept output window.
    F_em = pde_em_force_fast(q, qdot, p);

    qdd = (-p.m_kg*ydd ...
           - p.c_visc_Ns_per_m*qdot ...
           - F_em ...
           - F_restoring ...
           - Ffric) / p.m_kg;

    dx = [qdot; qdd];
end
