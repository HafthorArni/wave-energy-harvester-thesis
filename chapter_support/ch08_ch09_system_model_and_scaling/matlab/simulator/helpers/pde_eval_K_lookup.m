function K = pde_eval_K_lookup(q, lookup)
%PDE_EVAL_K_LOOKUP  Fast K(q) lookup for PDE-derived harvester model.
%
%   K = pde_eval_K_lookup(q, lookup)
%
% Uses cached griddedInterpolant objects when present. Falls back to interp1
% only for old/manual lookup structs that have not been upgraded by
% pde_build_lookup.

    qCol = q(:);
    mode = string(lookup.mode);

    if mode == "full_rod"
        qQuery = min(max(qCol, lookup.qGrid_m(1)), lookup.qGrid_m(end));
    else
        q0 = lookup.qGrid_m(1);
        qQuery = mod(qCol - q0, lookup.period_m) + q0;
    end

    if isfield(lookup, 'K_branch_F') && ~isempty(lookup.K_branch_F)
        nCoils = numel(lookup.K_branch_F);
        K = zeros(numel(qCol), nCoils);
        for ic = 1:nCoils
            K(:, ic) = lookup.K_branch_F{ic}(qQuery);
        end
        return;
    end

    % Backward-compatible fallback for old lookup structs. This path should
    % not be used in the ocean sweep hot loop if pde_build_lookup is used.
    if mode == "full_rod"
        K = interp1(lookup.qGrid_m, lookup.K_branch_Vs_per_m, qQuery, 'pchip');
    else
        qExt = [lookup.qGrid_m(:); lookup.qGrid_m(1) + lookup.period_m];
        vExt = [lookup.K_branch_Vs_per_m; lookup.K_branch_Vs_per_m(1,:)];
        K = interp1(qExt, vExt, qQuery, 'pchip');
    end
end
