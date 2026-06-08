function sig = read_run_signals(run, opt)
% READ_RUN_SIGNALS  Read measured signals from a generator-monitor CSV.
%
%   sig = read_run_signals(run, opt)
%
% Reads carriage translation, optional measured bypass-path power, and a
% time vector from run.genPath. Resamples to a uniform dt, smooths q,
% computes qdot, trims by cycles or seconds, and returns a sig struct.
%
% Inputs:
%   run         struct from discover_runs (must have genPath, period_s,
%               load_Ohm, group)
%   opt         struct with fields:
%                 resampleDt_s              [] for auto
%                 qSmoothingWindow_s        smoothing window for q -> qdot
%                 trimFirstCycles           cycles to drop at start (periodic)
%                 trimEndCycles             cycles to drop at end (periodic)
%                 minimumSamplesAfterTrim   error if fewer remain
%
% Output sig fields:
%   t                  [N x 1] uniform relative time, starts at 0
%   tAbs               [N x 1] uniform absolute/shared time when available
%   tAbsStart_s        scalar absolute/shared time at start of trimmed window
%   hasSharedTimeBase  bool, true when pc_recv_unix_ms/recv_unix_ms was used
%   timeColumn         name of source time column
%   q                  [N x 1] measured carriage position (m)
%   qSmooth            [N x 1] smoothed q
%   qForK              [N x 1] = qSmooth (for K(q + offset))
%   qdot               [N x 1] derivative of qSmooth (m/s)
%   P_meas             [N x 1] measured bypass-path power (W) or NaN
%   dt                 scalar
%   hasMeasuredPower   bool
%   load_Ohm           scalar
%   period_s           scalar (NaN if unknown)

    Tg = readtable(run.genPath);

    % --- Time -----------------------------------------------------------
    [tRaw, timeCol, hasSharedTimeBase] = read_time_seconds(Tg);

    % --- Translation in meters -----------------------------------------
    [qRaw, qCol] = read_translation_m(Tg);
    if all(~isfinite(qRaw))
        error('No usable measured translation column in: %s', run.genPath);
    end

    % --- Power (optional) ----------------------------------------------
    [Praw, ~] = read_power_W(Tg);
    hasMeasuredPower = any(isfinite(Praw));

    % --- Drop bad samples and sort -------------------------------------
    [tRaw, qRaw, Praw] = finite_t_q_p(tRaw, qRaw, Praw);
    if numel(tRaw) < opt.minimumSamplesAfterTrim
        error('Too few valid samples before trimming: %d', numel(tRaw));
    end

    % --- Resample to uniform dt ----------------------------------------
    dt = choose_resample_dt(tRaw, opt.resampleDt_s);
    nSteps = max(1, floor((tRaw(end) - tRaw(1)) / dt));
    tU = tRaw(1) + (0:nSteps).' * dt;
    if tU(end) < tRaw(end)
        tU(end+1,1) = tRaw(end);
    end
    qU = interp1(tRaw, qRaw, tU, 'linear', 'extrap');
    if hasMeasuredPower
        PU = interp1(tRaw, Praw, tU, 'linear', 'extrap');
    else
        PU = NaN(size(tU));
    end

    % --- Trim startup / shutdown ---------------------------------------
    [tU, qU, PU] = trim_replay_window(tU, qU, PU, run.period_s, opt);
    if numel(tU) < opt.minimumSamplesAfterTrim
        error('Too few valid samples after trimming: %d', numel(tU));
    end

    % --- Smooth and differentiate --------------------------------------
    qSmooth = smooth_for_derivative(qU, dt, opt.qSmoothingWindow_s);
    qdot    = gradient(qSmooth, dt);

    % --- Pack ------------------------------------------------------------
    sig                  = struct();
    sig.tAbs             = tU;
    sig.tAbsStart_s      = tU(1);
    sig.t                = tU - tU(1);
    sig.hasSharedTimeBase= hasSharedTimeBase;
    sig.timeColumn       = timeCol;
    sig.q                = qU;
    sig.qSmooth          = qSmooth;
    sig.qForK            = qSmooth;
    sig.qdot             = qdot;
    sig.P_meas           = PU;
    sig.dt               = dt;
    sig.hasMeasuredPower = hasMeasuredPower;
    sig.load_Ohm         = run.load_Ohm;
    sig.period_s         = run.period_s;
    sig.qColumn          = qCol;
end

%% ===================== local helpers ================================

function [t, col, hasSharedTimeBase] = read_time_seconds(T)
% Prefer host receive time because it is the only time base shared between
% the generator monitor and the wave-simulator log. Keep host time absolute
% so paired files retain their physical phase relationship. Fall back to a
% local zeroed time only when no shared host timestamp is available.
    hostCandidates  = ["pc_recv_unix_ms", "recv_unix_ms"];
    localCandidates = ["device_t_ms", "t_s", "time_s", "timestamp_s"];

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
        t = raw / 1000.0;
    else
        t = raw;
    end

    if ~hasSharedTimeBase
        t = t - min(t, [], 'omitnan');
    end
end

function [q, col] = read_translation_m(T)
    [q, col] = numeric_col(T, [ ...
        "translation_cm", "carriage_translation_cm", "q_cm", ...
        "translation_m",  "carriage_translation_m",  "q_m" ]);
    if strlength(col) == 0
        q = NaN(height(T),1);
        return;
    end
    if contains(lower(col), "cm")
        q = q / 100.0;
    end
end

function [P, col] = read_power_W(T)
    [P, col] = numeric_col(T, [ ...
        "p_bypass", "p_bypass_W", "p_load_W", "power_W", "p_external_W" ]);
    if strlength(col) > 0 && any(isfinite(P))
        return;
    end
    [V, vCol] = numeric_col(T, ["v_bypass", "v_bypass_V", ...
                                "load_voltage_V", "v_load", "v_load_V"]);
    [I, iCol] = numeric_col(T, ["i_bypass", "i_bypass_A", ...
                                "load_current_A", "i_load", "i_load_A", ...
                                "current_A"]);
    if strlength(vCol) > 0 && strlength(iCol) > 0
        P = V .* I;
        col = vCol + "*" + iCol;
    else
        P = NaN(height(T),1);
        col = "";
    end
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

function [t, q, P] = finite_t_q_p(t, q, P)
    t = t(:); q = q(:); P = P(:);
    m = isfinite(t) & isfinite(q);
    t = t(m); q = q(m); P = P(m);
    [t, idx] = sort(t);
    q = q(idx); P = P(idx);
    keep = [true; diff(t) > 0];
    t = t(keep); q = q(keep); P = P(keep);
end

function dt = choose_resample_dt(t, requested)
    if ~isempty(requested) && isfinite(requested) && requested > 0
        dt = requested;
        return;
    end
    d = diff(t(:));
    d = d(isfinite(d) & d > 0);
    if isempty(d)
        dt = 0.01;
    else
        dt = max(0.002, min(0.020, median(d, 'omitnan')));
    end
end

function [t, q, P] = trim_replay_window(t, q, P, period_s, opt)
    t0 = t(1); t1 = t(end);
    if isfinite(period_s) && period_s > 0
        a = t0 + opt.trimFirstCycles * period_s;
        b = t1 - opt.trimEndCycles   * period_s;
    else
        a = t0 + 0.25;
        b = t1 - 0.00;
    end
    if b <= a; return; end
    m = t >= a & t <= b;
    t = t(m); q = q(m); P = P(m);
end

function y = smooth_for_derivative(x, dt, window_s)
    x = x(:);
    if window_s <= 0 || numel(x) < 7
        y = x; return;
    end
    n = max(5, round(window_s / dt));
    if mod(n,2) == 0; n = n + 1; end
    n = min(n, numel(x) - mod(numel(x)+1,2));
    if n < 5
        y = x; return;
    end
    if exist('sgolayfilt', 'file') == 2 && n >= 7
        order = min(3, n-2);
        y = sgolayfilt(x, order, n);
    else
        y = movmean(x, n, 'omitnan');
    end
end
