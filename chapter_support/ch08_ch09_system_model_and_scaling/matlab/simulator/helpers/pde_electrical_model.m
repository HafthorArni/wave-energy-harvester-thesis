function elec = pde_electrical_model(q, qdot, p, opt)
% PDE_ELECTRICAL_MODEL  Predict electrical output from carriage motion.
%
%   elec = pde_electrical_model(q, qdot, p, opt)
%
% Pure-function electrical solver. Looks up K(q) per coil from p.lookup,
% computes per-coil EMFs e = K * qdot, solves the electrical network for
% the chosen coil connection, and returns voltages, currents, and power
% decompositions.
%
% Inputs:
%   q     [N x 1] carriage position used for K (after any phase offset)
%   qdot  [N x 1] carriage velocity
%   p     struct with fields:
%             nCoils, Rcoil_Ohm, Rshunt_Ohm, RleadContact_Ohm,
%             load_Ohm, RloadPath_Ohm,
%             lookup (from pde_build_lookup, with .mode, .qGrid_m,
%                     .K_branch_Vs_per_m, and .period_m if periodic)
%   opt   struct with fields:
%             coilConnection ("parallel_exact" |
%                             "parallel_simplified" | "series")
%             emScaleFactor  scalar applied to K
%
% Output elec struct:
%   K_branch_Vs_per_m   [N x nCoils]  K per coil at each sample
%   emf_branch_V        [N x nCoils]  e = K * qdot per coil
%   load_voltage_V      [N x 1]
%   load_current_A      [N x 1]
%   current_branch_A    [N x nCoils]
%   F_em_N              [N x 1]
%   p_bypass_W          [N x 1]   external load + shunt + lead/contact
%   p_external_W        [N x 1]   external load only
%   p_shunt_W           [N x 1]   shunt + lead/contact
%   p_copper_total_W    [N x 1]   sum of i^2 R across coil branches
%   p_mech_to_elec_W    [N x 1]   sum(e .* i) total mechanical power into circuit
%   K_equiv_Vs_per_m    [N x 1]   per-sample summary of branch K

    q    = q(:);
    qdot = qdot(:);

    K = opt.emScaleFactor .* pde_eval_K_lookup(q, p.lookup);
    e = K .* qdot;

    Rcoil = p.Rcoil_Ohm * ones(1, p.nCoils);
    Rload = p.RloadPath_Ohm;

    elec = struct();
    elec.K_branch_Vs_per_m = K;
    elec.emf_branch_V      = e;

    switch char(opt.coilConnection)
        case 'parallel_exact'
            % Each coil branch (e_i in series with Rcoil_i) connects to a
            % shared load node, with Rload to ground.
            Gcoil = 1 ./ Rcoil;
            if isinf(Rload); Gload = 0; else; Gload = 1 ./ Rload; end
            denom = sum(Gcoil) + Gload;
            Vload = sum(e .* Gcoil, 2) ./ denom;
            Ibranch = (e - Vload) ./ Rcoil;

            if isinf(Rload)
                Iload   = zeros(size(Vload));
                Pbypass = zeros(size(Vload));
                Pext    = zeros(size(Vload));
                Pshunt  = zeros(size(Vload));
            else
                Iload   = Vload ./ Rload;
                Pbypass = Iload.^2 .* Rload;
                Pext    = Iload.^2 .* p.load_Ohm;
                Pshunt  = Iload.^2 .* (p.Rshunt_Ohm + p.RleadContact_Ohm);
            end
            Pcopper = sum(Ibranch.^2 .* Rcoil, 2);
            Pmech   = sum(e .* Ibranch, 2);
            Fem     = sum(K .* Ibranch, 2);

            elec.load_voltage_V    = Vload;
            elec.load_current_A    = Iload;
            elec.current_branch_A  = Ibranch;
            elec.F_em_N            = Fem;
            elec.p_bypass_W        = Pbypass;
            elec.p_external_W      = Pext;
            elec.p_shunt_W         = Pshunt;
            elec.p_copper_total_W  = Pcopper;
            elec.p_mech_to_elec_W  = Pmech;
            elec.K_equiv_Vs_per_m  = mean(K, 2);

        case 'parallel_simplified'
            % Equivalent single source with K_eq = mean(K) and Rcoil/N.
            % For three nominally identical coils this is essentially
            % indistinguishable from parallel_exact.
            K_eq = mean(K, 2);
            e_eq = K_eq .* qdot;
            Rcoil_eq = p.Rcoil_Ohm / p.nCoils;
            if isinf(Rload)
                Iload   = zeros(size(e_eq));
                Vload   = e_eq;
                Pbypass = zeros(size(e_eq));
                Pext    = zeros(size(e_eq));
                Pshunt  = zeros(size(e_eq));
            else
                Iload   = e_eq ./ (Rcoil_eq + Rload);
                Vload   = Iload .* Rload;
                Pbypass = Iload.^2 .* Rload;
                Pext    = Iload.^2 .* p.load_Ohm;
                Pshunt  = Iload.^2 .* (p.Rshunt_Ohm + p.RleadContact_Ohm);
            end
            Pcopper = Iload.^2 .* Rcoil_eq;
            Pmech   = e_eq .* Iload;
            Fem     = K_eq .* Iload;

            elec.load_voltage_V    = Vload;
            elec.load_current_A    = Iload;
            elec.current_branch_A  = repmat(Iload ./ p.nCoils, 1, p.nCoils);
            elec.F_em_N            = Fem;
            elec.p_bypass_W        = Pbypass;
            elec.p_external_W      = Pext;
            elec.p_shunt_W         = Pshunt;
            elec.p_copper_total_W  = Pcopper;
            elec.p_mech_to_elec_W  = Pmech;
            elec.K_equiv_Vs_per_m  = K_eq;

        case 'series'
            K_tot = sum(K, 2);
            e_tot = K_tot .* qdot;
            Rcoil_tot = p.nCoils * p.Rcoil_Ohm;
            if isinf(Rload)
                I       = zeros(size(e_tot));
                Vload   = e_tot;
                Pbypass = zeros(size(e_tot));
                Pext    = zeros(size(e_tot));
                Pshunt  = zeros(size(e_tot));
            else
                I       = e_tot ./ (Rcoil_tot + Rload);
                Vload   = I .* Rload;
                Pbypass = I.^2 .* Rload;
                Pext    = I.^2 .* p.load_Ohm;
                Pshunt  = I.^2 .* (p.Rshunt_Ohm + p.RleadContact_Ohm);
            end
            Pcopper = I.^2 .* Rcoil_tot;
            Pmech   = e_tot .* I;
            Fem     = K_tot .* I;

            elec.load_voltage_V    = Vload;
            elec.load_current_A    = I;
            elec.current_branch_A  = repmat(I, 1, p.nCoils);
            elec.F_em_N            = Fem;
            elec.p_bypass_W        = Pbypass;
            elec.p_external_W      = Pext;
            elec.p_shunt_W         = Pshunt;
            elec.p_copper_total_W  = Pcopper;
            elec.p_mech_to_elec_W  = Pmech;
            elec.K_equiv_Vs_per_m  = K_tot;

        otherwise
            error('Unknown opt.coilConnection: %s', opt.coilConnection);
    end
end
