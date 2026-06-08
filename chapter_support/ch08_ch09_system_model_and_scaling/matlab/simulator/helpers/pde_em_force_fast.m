function F_em = pde_em_force_fast(q, qdot, p, opt)
%PDE_EM_FORCE_FAST  Force-only electrical damping model for RK4 hot path.
%
%   F_em = pde_em_force_fast(q, qdot, p)
%   F_em = pde_em_force_fast(q, qdot, p, opt)
%
% This computes only the electromagnetic reaction force needed by the ODE
% RHS. Full voltages, currents and power terms are still computed after
% integration by pde_electrical_model.

    q    = q(:);
    qdot = qdot(:);

    if nargin < 4 || isempty(opt)
        if isfield(p, 'elec_coilConnection')
            coilConnection = char(p.elec_coilConnection);
        else
            coilConnection = 'parallel_exact';
        end
        if isfield(p, 'elec_emScaleFactor')
            emScaleFactor = p.elec_emScaleFactor;
        else
            emScaleFactor = 1.0;
        end
    else
        coilConnection = char(opt.coilConnection);
        emScaleFactor  = opt.emScaleFactor;
    end

    K = emScaleFactor .* pde_eval_K_lookup(q, p.lookup);
    e = K .* qdot;

    Rload = p.RloadPath_Ohm;

    switch coilConnection
        case 'parallel_exact'
            Rcoil = p.Rcoil_Ohm * ones(1, p.nCoils);
            Gcoil = 1 ./ Rcoil;
            if isinf(Rload)
                Gload = 0;
            else
                Gload = 1 ./ Rload;
            end
            denom   = sum(Gcoil) + Gload;
            Vload   = sum(e .* Gcoil, 2) ./ denom;
            Ibranch = (e - Vload) ./ Rcoil;
            F_em    = sum(K .* Ibranch, 2);

        case 'parallel_simplified'
            K_eq = mean(K, 2);
            e_eq = K_eq .* qdot;
            if isinf(Rload)
                Iload = zeros(size(e_eq));
            else
                Rcoil_eq = p.Rcoil_Ohm / p.nCoils;
                Iload = e_eq ./ (Rcoil_eq + Rload);
            end
            F_em = K_eq .* Iload;

        case 'series'
            K_tot = sum(K, 2);
            e_tot = K_tot .* qdot;
            if isinf(Rload)
                I = zeros(size(e_tot));
            else
                Rcoil_tot = p.nCoils * p.Rcoil_Ohm;
                I = e_tot ./ (Rcoil_tot + Rload);
            end
            F_em = K_tot .* I;

        otherwise
            error('Unknown coilConnection: %s', coilConnection);
    end
end
