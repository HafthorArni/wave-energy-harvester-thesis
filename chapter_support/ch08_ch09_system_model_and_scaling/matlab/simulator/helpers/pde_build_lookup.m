function lookup = pde_build_lookup(csvPath, jsonPath, p, opt)
% PDE_BUILD_LOOKUP  Build (or load cached) K(q) lookup from a PDE field map.
%
%   lookup = pde_build_lookup(csvPath, jsonPath, p, opt)
%
% Loads the magnetostatic field B_r(r,z) from a Chapter 4 PDE export,
% computes the azimuthal vector potential A_phi(r,z), discretizes the
% prototype coil into a turn cloud, integrates lambda(q) per coil, and
% differentiates to get K(q) = -dlambda/dq.
%
% Caches the result by signature (file dates/sizes plus the relevant
% parameters) so subsequent runs load instantly.
%
% Inputs:
%   csvPath, jsonPath   Chapter 4 PDE field export and metadata
%   p                   struct: nCoils, turnsPerCoil, coilID_mm, coilOD_mm,
%                               coilActiveLength_mm, coilCenterOffsets_m,
%                               coilPolarity, coilRadialLayers,
%                               coilAxialTurnsPerLayer, magneticPeriod_m
%   opt                 struct: pdeModelMode ("periodic_window"|"full_rod"),
%                               pdeLookupPointsPerPeriod,
%                               pdeCacheFolder, forceRebuildPdeLookup,
%                               (full_rod) fullRodEquilibriumZ_m,
%                                          fullRodQPositiveDirection,
%                                          fullRodQMin_m, fullRodQMax_m,
%                                          fullRodLookupStep_m,
%                                          fullRodLookupMargin_m
%
% Output lookup struct fields:
%   mode                       "periodic_window" | "full_rod"
%   qGrid_m                    [Nq x 1]
%   period_m                   magnetic period (NaN for full_rod)
%   K_branch_Vs_per_m          [Nq x nCoils]
%   K_equiv_Vs_per_m           [Nq x 1]
%   K_branch_F                  [1 x nCoils cell] fast griddedInterpolant objects
%   lambda_WbTurn              [Nq x nCoils]
%   fullRodEquilibriumZ_m      (full_rod only)
%   fullRodQPositiveDirection  (full_rod only)
%   csvPath, jsonPath, signature, meta, buildTime

    if ~exist(opt.pdeCacheFolder, 'dir')
        mkdir(opt.pdeCacheFolder);
    end

    modeForFile = strrep(char(opt.pdeModelMode), ' ', '_');
    cachePath = fullfile(opt.pdeCacheFolder, ...
        sprintf('pde_lookup_%s_N%02d_%dpts_%dturns.mat', ...
                modeForFile, p.nCoils, opt.pdeLookupPointsPerPeriod, ...
                p.turnsPerCoil));
    signature = make_cache_signature(csvPath, jsonPath, p, opt);

    % Per-worker in-memory cache. In parfor each worker has its own
    % persistent state, avoiding repeated disk loads for repeated calls
    % with the same coil-count/signature.
    persistent memSignature memLookup memCachePath
    if ~opt.forceRebuildPdeLookup && ~isempty(memSignature) && ...
            strcmp(memSignature, signature) && strcmp(memCachePath, cachePath)
        lookup = memLookup;
        return;
    end

    if ~opt.forceRebuildPdeLookup && isfile(cachePath)
        S = load(cachePath, 'lookup');
        if isfield(S, 'lookup') && isfield(S.lookup, 'signature') && ...
                strcmp(S.lookup.signature, signature)
            lookup = ensure_fast_k_interpolants(S.lookup);
            memSignature = signature;
            memLookup    = lookup;
            memCachePath = cachePath;
            fprintf('Loaded PDE lookup cache:\n  %s\n\n', cachePath);
            return;
        end
    end

    fprintf('Building PDE electromagnetic lookup. This may take a moment.\n');
    lookup = build_lookup(csvPath, jsonPath, p, opt, signature);

    % Save only plain numeric/string metadata. The griddedInterpolant objects
    % are cheap to recreate and this avoids MATLAB-version-specific object
    % serialization issues in cache files.
    lookupForDisk = strip_fast_k_interpolants(lookup);
    lookup = lookupForDisk;
    save(cachePath, 'lookup', '-v7.3');
    lookup = ensure_fast_k_interpolants(lookupForDisk);

    memSignature = signature;
    memLookup    = lookup;
    memCachePath = cachePath;
    fprintf('Saved PDE lookup cache:\n  %s\n\n', cachePath);
end

%% ===================== local helpers ================================

function lookup = build_lookup(csvPath, jsonPath, p, opt, signature)
    if isfile(jsonPath)
        meta = jsondecode(fileread(jsonPath));
    else
        meta = struct();
    end

    T = readtable(csvPath);
    T = sortrows(T, {'z','x'});

    r_mm = unique(T.x);
    z_mm = unique(T.z);
    Nr = numel(r_mm);
    Nz = numel(z_mm);

    Br  = reshape(T.v1, [Nr, Nz])';   % [Nz x Nr]
    r_m = r_mm * 1e-3;
    z_m = z_mm * 1e-3;

    fprintf('  Loaded PDE grid: Nr=%d, Nz=%d, dr=%.4g m, dz=%.4g m\n', ...
        Nr, Nz, abs(r_m(2)-r_m(1)), abs(z_m(2)-z_m(1)));

    % A_phi from B_r: integrate -B_r along z. The constant of integration
    % does not affect dlambda/dq, but subtracting Aphi(end,r) gives a
    % stable reference.
    Aphi = zeros(Nz, Nr);
    for ir = 1:Nr
        Aphi(:, ir) = -cumtrapz(z_m, Br(:, ir));
        Aphi(:, ir) = Aphi(:, ir) - Aphi(end, ir);
    end

    F_Aphi = griddedInterpolant({z_m, r_m}, Aphi, 'linear', 'none');
    turns = build_turn_cloud(p);

    if opt.pdeModelMode == "periodic_window"
        period_m = p.magneticPeriod_m;
        Nq = opt.pdeLookupPointsPerPeriod;
        if Nq < 120
            warning('opt.pdeLookupPointsPerPeriod = %d is low. Recommend >= 600.', Nq);
        end

        dq = period_m / Nq;
        qGrid = (-period_m/2 : dq : period_m/2 - dq).';
        lambda = zeros(numel(qGrid), p.nCoils);

        for ic = 1:p.nCoils
            zBase = turns.z_m + p.coilCenterOffsets_m(ic);
            rBase = turns.r_m;
            for iq = 1:numel(qGrid)
                zq = zBase + qGrid(iq);
                assert_inside_field(ic, qGrid(iq), zq, rBase, z_m, r_m);
                Aq  = F_Aphi(zq, rBase);
                Phi = 2*pi .* rBase .* Aq;
                lambda(iq, ic) = p.coilPolarity(ic) * sum(Phi);
            end
        end

        % Periodic central-difference K(q) = -dlambda/dq
        K = zeros(size(lambda));
        for ic = 1:p.nCoils
            lam = lambda(:, ic);
            K(:, ic) = -(circshift(lam, -1) - circshift(lam, +1)) ./ (2*dq);
        end

        lookup = struct();
        lookup.mode                      = "periodic_window";
        lookup.qGrid_m                   = qGrid;
        lookup.period_m                  = period_m;
        lookup.fullRodEquilibriumZ_m     = NaN;
        lookup.fullRodQPositiveDirection = NaN;
        fprintf('  Built periodic-window lookup with %d q-points over %.1f mm period.\n', ...
                numel(qGrid), period_m*1e3);

    elseif opt.pdeModelMode == "full_rod"
        qMin = opt.fullRodQMin_m - opt.fullRodLookupMargin_m;
        qMax = opt.fullRodQMax_m + opt.fullRodLookupMargin_m;
        dq   = opt.fullRodLookupStep_m;
        if dq <= 0 || qMax <= qMin
            error('Invalid full-rod q range or step.');
        end

        qGrid = (qMin:dq:qMax).';
        if qGrid(end) < qMax
            qGrid(end+1, 1) = qMax;
        end
        lambda = zeros(numel(qGrid), p.nCoils);

        for ic = 1:p.nCoils
            rBase      = turns.r_m;
            zLocalBase = turns.z_m + p.coilCenterOffsets_m(ic);
            for iq = 1:numel(qGrid)
                qAbs = qGrid(iq);
                zq = opt.fullRodEquilibriumZ_m + ...
                     opt.fullRodQPositiveDirection*qAbs + zLocalBase;
                assert_inside_field(ic, qAbs, zq, rBase, z_m, r_m);
                Aq  = F_Aphi(zq, rBase);
                Phi = 2*pi .* rBase .* Aq;
                lambda(iq, ic) = p.coilPolarity(ic) * sum(Phi);
            end
        end

        % Non-periodic differentiation
        K = zeros(size(lambda));
        for ic = 1:p.nCoils
            K(:, ic) = -gradient(lambda(:, ic), qGrid);
        end

        lookup = struct();
        lookup.mode                      = "full_rod";
        lookup.qGrid_m                   = qGrid;
        lookup.period_m                  = NaN;
        lookup.fullRodEquilibriumZ_m     = opt.fullRodEquilibriumZ_m;
        lookup.fullRodQPositiveDirection = opt.fullRodQPositiveDirection;
        fprintf('  Built full-rod lookup with %d q-points from %.1f to %.1f mm.\n', ...
                numel(qGrid), 1e3*min(qGrid), 1e3*max(qGrid));
    else
        error('Unknown opt.pdeModelMode: %s', opt.pdeModelMode);
    end

    K_equiv = mean(K, 2);

    lookup.lambda_WbTurn      = lambda;
    lookup.K_branch_Vs_per_m  = K;
    lookup.K_equiv_Vs_per_m   = K_equiv;
    lookup = ensure_fast_k_interpolants(lookup);
    lookup.csvPath            = string(csvPath);
    lookup.jsonPath           = string(jsonPath);
    lookup.signature          = signature;
    lookup.meta               = meta;
    lookup.buildTime          = string(datetime('now'));

    fprintf('  K branch RMS:');
    for ic = 1:p.nCoils
        fprintf(' %.3f', rms(K(:,ic)));
    end
    fprintf(' Vs/m   (mean: %.3f Vs/m)\n', rms(K_equiv));
end

function turns = build_turn_cloud(p)
    rIn_m  = (p.coilID_mm/2) * 1e-3;
    rOut_m = (p.coilOD_mm/2) * 1e-3;
    h_m    = p.coilActiveLength_mm * 1e-3;
    nR     = p.coilRadialLayers;
    nZ     = p.coilAxialTurnsPerLayer;
    if nR*nZ ~= p.turnsPerCoil
        error(['coilRadialLayers * coilAxialTurnsPerLayer (%d * %d) ' ...
               'must equal turnsPerCoil (%d).'], nR, nZ, p.turnsPerCoil);
    end

    dr = (rOut_m - rIn_m) / nR;
    dz = h_m / nZ;
    rCenters = linspace(rIn_m + dr/2, rOut_m - dr/2, nR);
    zCenters = linspace(-h_m/2 + dz/2, +h_m/2 - dz/2, nZ);
    [R, Z] = meshgrid(rCenters, zCenters);

    turns         = struct();
    turns.r_m     = R(:);
    turns.z_m     = Z(:);
    turns.nTurns  = numel(turns.r_m);
end

function assert_inside_field(ic, qValue, zq, rq, z_m, r_m)
    if min(zq) < min(z_m) || max(zq) > max(z_m) || ...
       min(rq) < min(r_m) || max(rq) > max(r_m)
        error(['PDE field map too small.\n' ...
               'Coil %d at q = %.4f m needs z [%.4f, %.4f] m, r [%.4f, %.4f] m,\n' ...
               'but the field covers z [%.4f, %.4f] m, r [%.4f, %.4f] m.'], ...
               ic, qValue, min(zq), max(zq), min(rq), max(rq), ...
               min(z_m), max(z_m), min(r_m), max(r_m));
    end
end


function lookup = ensure_fast_k_interpolants(lookup)
% Attach fast K(q) interpolants to a lookup loaded from disk or freshly built.
% The raw qGrid/K arrays remain the authoritative data; these objects are
% only an evaluation acceleration layer.

    if has_fast_k_interpolants(lookup)
        return;
    end

    mode = string(lookup.mode);
    qGrid = lookup.qGrid_m(:);
    K = lookup.K_branch_Vs_per_m;
    nCoils = size(K, 2);

    if mode == "periodic_window"
        qLookup = [qGrid; qGrid(1) + lookup.period_m];
        KLookup = [K; K(1,:)];
    elseif mode == "full_rod"
        qLookup = qGrid;
        KLookup = K;
    else
        error('Unknown lookup.mode: %s', char(lookup.mode));
    end

    F = cell(1, nCoils);
    for ic = 1:nCoils
        F{ic} = griddedInterpolant(qLookup, KLookup(:, ic), 'pchip', 'nearest');
    end

    lookup.K_lookup_q_m      = qLookup;
    lookup.K_lookup_values   = KLookup;
    lookup.K_branch_F        = F;
    lookup.fastKVersion      = 1;
end

function tf = has_fast_k_interpolants(lookup)
    tf = isfield(lookup, 'K_branch_F') && ~isempty(lookup.K_branch_F) && ...
         iscell(lookup.K_branch_F) && ...
         numel(lookup.K_branch_F) == size(lookup.K_branch_Vs_per_m, 2);
end


function lookup = strip_fast_k_interpolants(lookup)
% Remove runtime-only interpolation objects before saving cache to disk.
    fieldsToRemove = {'K_branch_F'};
    for ii = 1:numel(fieldsToRemove)
        if isfield(lookup, fieldsToRemove{ii})
            lookup = rmfield(lookup, fieldsToRemove{ii});
        end
    end
end

function sig = make_cache_signature(csvPath, jsonPath, p, opt)
    fc = dir(csvPath);
    if isfile(jsonPath); fj = dir(jsonPath); else; fj = struct('datenum',0,'bytes',0); end

    % Full-rod-specific fields default to NaN/0 if not set, so the
    % signature is well defined for both modes.
    zEq    = field_or_default(opt, 'fullRodEquilibriumZ_m',     NaN);
    qDir   = field_or_default(opt, 'fullRodQPositiveDirection', NaN);
    qMin   = field_or_default(opt, 'fullRodQMin_m',             NaN);
    qMax   = field_or_default(opt, 'fullRodQMax_m',             NaN);
    qStep  = field_or_default(opt, 'fullRodLookupStep_m',       NaN);
    qMargn = field_or_default(opt, 'fullRodLookupMargin_m',     NaN);

    sig = sprintf(['mode=%s|csv=%.12g/%d|json=%.12g/%d|N=%d|turns=%d|' ...
                   'ID=%.6g|OD=%.6g|L=%.6g|nR=%d|nZ=%d|' ...
                   'centers=%s|polarity=%s|period=%.9g|Nq=%d|' ...
                   'zEq=%.12g|qDir=%.12g|qMin=%.12g|qMax=%.12g|' ...
                   'qStep=%.12g|qMargin=%.12g'], ...
        char(opt.pdeModelMode), ...
        fc.datenum, fc.bytes, fj.datenum, fj.bytes, ...
        p.nCoils, p.turnsPerCoil, ...
        p.coilID_mm, p.coilOD_mm, p.coilActiveLength_mm, ...
        p.coilRadialLayers, p.coilAxialTurnsPerLayer, ...
        mat2str(p.coilCenterOffsets_m, 8), mat2str(p.coilPolarity, 8), ...
        p.magneticPeriod_m, opt.pdeLookupPointsPerPeriod, ...
        zEq, qDir, qMin, qMax, qStep, qMargn);
end

function v = field_or_default(s, name, default)
    if isfield(s, name) && ~isempty(s.(name))
        v = s.(name);
    else
        v = default;
    end
end
