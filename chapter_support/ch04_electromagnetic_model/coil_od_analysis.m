%% coil_od_analysis.m
% =================================================================
%  PURPOSE:
%    Run all coil outer-diameter analyses for Chapter 4:
%
%      1. Dual-FEM cross-validation
%         OD sweep on the ANSYS field map and on the MATLAB PDE
%         coil-window field map; produces the cross-validation plot
%         (with optima marked) and a summary CSV.
%
%      2. Fill-factor sensitivity
%         OD sweep on the MATLAB PDE field map for three fill
%         factors (0.55, 0.65, 0.75); produces the sensitivity
%         plot and a summary CSV.
%
%  PHYSICAL FILL-FACTOR MODEL:
%    Fill factor f is defined here in the standard sense: the
%    fraction of the available winding-window cross-section that is
%    occupied by the wire packs.  At f = 1 the wires are at their
%    nominal close-packed pitch (cfg.wirePackOD_mm).  At f < 1 the
%    wires are loosely packed, so the EFFECTIVE centre-to-centre
%    spacing increases as
%         d_eff = wirePackOD / sqrt(f).
%    Lower f therefore means
%       - fewer radial layers fit before reaching a given OD,
%       - fewer turns fit axially within the coil height,
%       - shorter total wire length and lower coil resistance.
%    These three effects all change with OD, so the OD-vs-Pmax
%    curve genuinely warps with f rather than just rescaling.
%
%  PRECONDITIONS:
%    Both export scripts must have already been run, producing:
%      exports_ansys/field_R13.5-37.0_Z-75.0-75.0_dr0.050_dz0.050.csv
%      exports_pde/field_PDE_case_A_coil_window.csv
%    (and the matching .json files)
%
%  OUTPUT (all into output/output_coil_OD/):
%    Pmax_vs_OD_dual_FEM.png             -- base cross-validation plot
%    Pmax_vs_OD_dual_FEM_with_optima.png -- with optima marked
%    coil_od_results_summary.csv         -- dual-FEM numerical summary
%    pde_power_vs_OD_sensitivity.png     -- fill-factor sensitivity plot
%    pde_fill_factor_summary.csv         -- sensitivity numerical summary
% =================================================================
clear; close all; clc;

%% ===================== USER SETTINGS =====================
ANSYS_csv  = 'exports_ansys/field_R13.5-37.0_Z-75.0-75.0_dr0.050_dz0.050.csv';
ANSYS_json = 'exports_ansys/field_R13.5-37.0_Z-75.0-75.0_dr0.050_dz0.050.json';

PDE_csv    = 'exports_pde/field_PDE_case_A_coil_window.csv';
PDE_json   = 'exports_pde/field_PDE_case_A_coil_window.json';

saveDir = fullfile(pwd, 'output', 'output_coil_OD');
if ~exist(saveDir, 'dir'); mkdir(saveDir); end

% --- Coil geometry constraints (must match across both runs) ---
cfg.coilID_mm     = 29.2;
cfg.coilHeight_mm = 27.0;

% --- Wire ---
cfg.wirePackOD_mm = 0.53;       % close-packed pitch (corresponds to f = 1)
cfg.wireCuOD_mm   = 0.475;      % bare copper diameter (sets resistance)

% --- Material ---
cfg.rhoCu = 1.724e-8;       % Ohm.m at 20 C

% --- Motion / objective ---
cfg.v_mps     = 0.50;
cfg.period_mm = 60.0;

% Fill factor used for the dual-FEM cross-validation
cfg.fillFactor = 0.85;

% Fill factors swept for the sensitivity study
fillFactors_sensitivity = [0.55, 0.65, 0.75, 0.85];

%% ===================== CHECK INPUT FILES =====================
if ~isfile(ANSYS_csv) || ~isfile(ANSYS_json)
    error(['ANSYS field map not found at:\n  %s\n  %s\n' ...
           'Run ansys_export.py first.'], ANSYS_csv, ANSYS_json);
end
if ~isfile(PDE_csv) || ~isfile(PDE_json)
    error(['PDE field map not found at:\n  %s\n  %s\n' ...
           'Run matlab_export.m first.'], PDE_csv, PDE_json);
end

%% ============================================================
%  PART 1: DUAL-FEM CROSS-VALIDATION
%  ============================================================
fprintf('\n=== PART 1: Dual-FEM cross-validation (fill = %.2f) ===\n', cfg.fillFactor);

fprintf('\n  Running OD sweep on ANSYS field map\n');
res_ansys = run_od_sweep(ANSYS_csv, ANSYS_json, cfg);

fprintf('\n  Running OD sweep on MATLAB PDE field map\n');
res_pde   = run_od_sweep(PDE_csv,   PDE_json,   cfg);

[bestP_a, idx_a] = max(res_ansys.Pmax_W);
[bestP_p, idx_p] = max(res_pde.Pmax_W);

fprintf('\n  ---------------------------------------------------------\n');
fprintf('  CROSS-VALIDATION SUMMARY\n');
fprintf('  ---------------------------------------------------------\n');
fprintf('    ANSYS  : OD* = %.2f mm,  Pmax = %.4f W,  Erms = %.3f V,  R = %.3f Ohm\n', ...
    res_ansys.OD_mm(idx_a), bestP_a, res_ansys.Erms_V(idx_a), res_ansys.Rcoil_Ohm(idx_a));
fprintf('    PDE    : OD* = %.2f mm,  Pmax = %.4f W,  Erms = %.3f V,  R = %.3f Ohm\n', ...
    res_pde.OD_mm(idx_p),   bestP_p, res_pde.Erms_V(idx_p),   res_pde.Rcoil_Ohm(idx_p));
fprintf('    dOD* : %+0.2f mm    dPmax: %+0.2f%% (PDE relative to ANSYS)\n', ...
    res_pde.OD_mm(idx_p) - res_ansys.OD_mm(idx_a), ...
    100*(bestP_p - bestP_a)/bestP_a);
fprintf('  ---------------------------------------------------------\n\n');

% Numeric summary
summary_dual = table( ...
    {'ANSYS Maxwell (8 magnets)'; 'MATLAB PDE Toolbox (31 magnets)'}, ...
    [res_ansys.OD_mm(idx_a);  res_pde.OD_mm(idx_p)], ...
    [bestP_a;                 bestP_p], ...
    [res_ansys.Erms_V(idx_a); res_pde.Erms_V(idx_p)], ...
    [res_ansys.Rcoil_Ohm(idx_a); res_pde.Rcoil_Ohm(idx_p)], ...
    [res_ansys.nTurns(idx_a); res_pde.nTurns(idx_p)], ...
    'VariableNames', {'Source', 'OD_optimum_mm', 'Pmax_W', 'Erms_V', ...
                      'Rcoil_Ohm', 'effective_turns'});
disp(summary_dual);
writetable(summary_dual, fullfile(saveDir, 'coil_od_results_summary.csv'));

% Cross-validation plot (base)
fig1 = figure('Color','w','Position',[120 120 720 480]);
plot(res_ansys.OD_mm, res_ansys.Pmax_W, 'LineWidth', 1.8, ...
    'DisplayName', 'ANSYS Maxwell  (8-magnet subsection)'); hold on;
plot(res_pde.OD_mm,   res_pde.Pmax_W,   'LineWidth', 1.8, 'LineStyle','--', ...
    'DisplayName', 'MATLAB PDE Toolbox  (full 31-magnet rod)');
grid on;
xlabel('Coil outer diameter OD (mm)', 'FontWeight','bold');
ylabel('Max matched-load power P_{max} (W)', 'FontWeight','bold');
title(sprintf('Coil OD optimisation cross-validation  (v = %.2f m/s, fill = %.2f)', ...
    cfg.v_mps, cfg.fillFactor));
legend('Location','south');
set(gca, 'FontSize', 11, 'LineWidth', 1.1);
exportgraphics(fig1, fullfile(saveDir, 'Pmax_vs_OD_dual_FEM.png'), 'Resolution', 300);

% Cross-validation plot (with optima marked)
fig2 = figure('Color','w','Position',[120 120 720 480]);
plot(res_ansys.OD_mm, res_ansys.Pmax_W, 'LineWidth', 1.8, ...
    'DisplayName', 'ANSYS Maxwell  (8-magnet subsection)'); hold on;
plot(res_pde.OD_mm,   res_pde.Pmax_W,   'LineWidth', 1.8, 'LineStyle','--', ...
    'DisplayName', 'MATLAB PDE Toolbox  (full 31-magnet rod)');
plot(res_ansys.OD_mm(idx_a), bestP_a, 'o', 'MarkerSize', 9, ...
    'MarkerFaceColor', [0 0.4470 0.7410], 'MarkerEdgeColor','k', ...
    'HandleVisibility','off');
plot(res_pde.OD_mm(idx_p), bestP_p, 's', 'MarkerSize', 9, ...
    'MarkerFaceColor', [0.8500 0.3250 0.0980], 'MarkerEdgeColor','k', ...
    'HandleVisibility','off');
text(res_ansys.OD_mm(idx_a)+1, bestP_a, ...
    sprintf('  OD* = %.1f mm\n  P_{max} = %.3f W', res_ansys.OD_mm(idx_a), bestP_a), ...
    'FontSize', 9);
text(res_pde.OD_mm(idx_p)+1, bestP_p*0.95, ...
    sprintf('  OD* = %.1f mm\n  P_{max} = %.3f W', res_pde.OD_mm(idx_p), bestP_p), ...
    'FontSize', 9);
grid on;
xlabel('Coil outer diameter OD (mm)', 'FontWeight','bold');
ylabel('Max matched-load power P_{max} (W)', 'FontWeight','bold');
title(sprintf('Coil OD optimisation cross-validation  (v = %.2f m/s, fill = %.2f)', ...
    cfg.v_mps, cfg.fillFactor));
legend('Location','south');
set(gca, 'FontSize', 11, 'LineWidth', 1.1);
exportgraphics(fig2, fullfile(saveDir, 'Pmax_vs_OD_dual_FEM_with_optima.png'), 'Resolution', 300);

%% ============================================================
%  PART 2: FILL-FACTOR SENSITIVITY (PDE field)
%  ============================================================
fprintf('\n=== PART 2: Fill-factor sensitivity (PDE field) ===\n');

results_ff = cell(numel(fillFactors_sensitivity), 1);

for k = 1:numel(fillFactors_sensitivity)
    cfg_k = cfg;
    cfg_k.fillFactor = fillFactors_sensitivity(k);
    fprintf('\n  Sweep %d/%d : fillFactor = %.2f\n', ...
        k, numel(fillFactors_sensitivity), fillFactors_sensitivity(k));
    results_ff{k} = run_od_sweep(PDE_csv, PDE_json, cfg_k);
end

fprintf('\n  ---------------------------------------------------------\n');
fprintf('  FILL FACTOR SENSITIVITY (PDE field)\n');
fprintf('  ---------------------------------------------------------\n');

summaryRows = cell(numel(fillFactors_sensitivity), 1);
for k = 1:numel(fillFactors_sensitivity)
    [bestP, idx] = max(results_ff{k}.Pmax_W);
    fprintf('    fill = %.2f  -->  OD* = %.2f mm,  Pmax = %.4f W,  Erms = %.3f V,  turns = %.0f\n', ...
        fillFactors_sensitivity(k), results_ff{k}.OD_mm(idx), bestP, ...
        results_ff{k}.Erms_V(idx), results_ff{k}.nTurns(idx));
    summaryRows{k} = table( ...
        fillFactors_sensitivity(k), ...
        results_ff{k}.OD_mm(idx), ...
        bestP, ...
        results_ff{k}.Erms_V(idx), ...
        results_ff{k}.Rcoil_Ohm(idx), ...
        results_ff{k}.nTurns(idx), ...
        'VariableNames', {'fillFactor', 'OD_optimum_mm', 'Pmax_W', ...
                          'Erms_V', 'Rcoil_Ohm', 'effective_turns'});
end
fprintf('  ---------------------------------------------------------\n\n');

summary_ff = vertcat(summaryRows{:});
disp(summary_ff);
writetable(summary_ff, fullfile(saveDir, 'pde_fill_factor_summary.csv'));

% Fill-factor sensitivity plot
fig3 = figure('Color', 'w', 'Position', [120 120 760 480]);
colors = lines(numel(fillFactors_sensitivity));

hold on;
for k = 1:numel(fillFactors_sensitivity)
    % Find the optimal OD to include in the legend
    [~, idx] = max(results_ff{k}.Pmax_W);
    optimum_OD_mm = results_ff{k}.OD_mm(idx);
    
    plot(results_ff{k}.OD_mm, results_ff{k}.Pmax_W, ...
        'LineWidth', 1.8, ...
        'Color', colors(k,:), ...
        'DisplayName', sprintf('Fill = %.2f (OD* = %.2f mm)', fillFactors_sensitivity(k), optimum_OD_mm));
end
for k = 1:numel(fillFactors_sensitivity)
    [bestP, idx] = max(results_ff{k}.Pmax_W);
    plot(results_ff{k}.OD_mm(idx), bestP, 'o', ...
        'MarkerSize', 8, ...
        'MarkerFaceColor', colors(k,:), ...
        'MarkerEdgeColor', 'k', ...
        'HandleVisibility', 'off');
end
grid on;
xlabel('Coil outer diameter OD (mm)', 'FontWeight', 'bold');
ylabel('Max matched-load power P_{max} (W)', 'FontWeight', 'bold');
title(sprintf( ...
    'Sensitivity of P_{max} to winding fill factor  (MATLAB PDE field, v = %.2f m/s)', ...
    cfg.v_mps));
legend('Location', 'south');
set(gca, 'FontSize', 11, 'LineWidth', 1.1);
exportgraphics(fig3, fullfile(saveDir, 'pde_power_vs_OD_sensitivity.png'), 'Resolution', 300);

fprintf('All plots and summaries saved to:\n  %s\n', saveDir);

%% =========================================================================
%  LOCAL FUNCTION: OD sweep on a (csv, json) field map
%  =========================================================================
%  Physical model:
%    Effective wire centre-to-centre spacing
%        d_eff = wirePackOD / sqrt(fillFactor)
%    The bare copper cross-section A_cu is unchanged (the wire itself is
%    the same -- only how tightly it is packed changes).
%    For each candidate layer count Nlayers (which now corresponds to a
%    different OD because d_eff depends on fill), the script computes
%    actual turn positions, actual flux linkage, actual wire length and
%    actual resistance.  No uniform fill-factor rescaling is applied to
%    lambda or R after the fact.
%  =========================================================================
function results = run_od_sweep(csvFile, jsonFile, cfg)
    % Load the field map and reconstruct A_phi from Br
    meta = jsondecode(fileread(jsonFile));
    g = meta.grid;
    Nr = g.Nr; Nz = g.Nz;

    T = readtable(csvFile);
    T = sortrows(T, {'z','x'});

    r_mm = linspace(g.r_min_mm, g.r_max_mm, Nr);
    z_mm = linspace(g.z_min_mm, g.z_max_mm, Nz);

    Br = reshape(T.v1, [Nr, Nz])';   % [Nz x Nr]

    r_m = r_mm * 1e-3;  z_m = z_mm * 1e-3;
    dz_m = abs(z_m(2) - z_m(1));

    fprintf('    Loaded grid: Nr=%d, Nz=%d, dz=%.4g m\n', Nr, Nz, dz_m);

    % Reconstruct A_phi from Br using axisymmetric relation Br = -dA_phi/dz
    Aphi = zeros(Nz, Nr);
    for ir = 1:Nr
        Aphi(:, ir) = -cumtrapz(z_m, Br(:, ir));
        Aphi(:, ir) = Aphi(:, ir) - Aphi(end, ir);   % constant cancels in EMF
    end
    F_Aphi = griddedInterpolant({z_m, r_m}, Aphi, 'linear', 'nearest');

    % --- Coil geometry ---
    r_in_m       = (cfg.coilID_mm / 2) * 1e-3;
    h_m          =  cfg.coilHeight_mm * 1e-3;
    wirePackOD_m =  cfg.wirePackOD_mm * 1e-3;     % nominal close-packed pitch
    wireCuOD_m   =  cfg.wireCuOD_mm   * 1e-3;
    A_cu         =  pi * (wireCuOD_m/2)^2;        % bare copper cross-section

    % --- Effective spacing from physical fill factor ---
    %  At fill = 1 the spacing equals wirePackOD (close-packed reference).
    %  At fill < 1 the spacing inflates linearly because each wire pack
    %  occupies an effective area ~ wirePackOD^2 / fill.
    f = cfg.fillFactor;
    if f <= 0 || f > 1
        error('fillFactor must be in (0, 1].');
    end
    d_eff_m = wirePackOD_m / sqrt(f);

    % --- Buildable OD candidates under this fill factor ---
    r_max_export_m = max(r_m);
    maxLayers = floor((r_max_export_m - r_in_m) / d_eff_m);
    if maxLayers < 1
        error('Export r_max too small to fit even one winding layer at this fill.');
    end
    layerCounts = 1:maxLayers;
    OD_candidates_mm = 2 * (r_in_m + layerCounts*d_eff_m) * 1e3;

    % Turns per layer at this fill factor
    Nz_turn = floor(h_m / d_eff_m);
    if Nz_turn < 1
        error('Coil height too small to fit even one turn axially at this fill.');
    end
    z_turn_centers = linspace(-h_m/2 + d_eff_m/2, ...
                               h_m/2 - d_eff_m/2, Nz_turn).';

    % z0 sweep range (one full period, clipped to interpolation safety)
    period_m = cfg.period_mm * 1e-3;
    z0_allow_min = z_m(1)   - max(z_turn_centers);
    z0_allow_max = z_m(end) - min(z_turn_centers);
    z0_min = max(-period_m/2, z0_allow_min);
    z0_max = min(+period_m/2, z0_allow_max);
    if z0_max <= z0_min
        error('Insufficient z margin in export to sweep one full period.');
    end
    z0 = (z0_min:dz_m:z0_max).';

    % --- Sweep ---
    results = table();
    results.OD_mm = OD_candidates_mm(:);

    for i = 1:numel(layerCounts)
        Nlayers = layerCounts(i);
        r_turn_centers = r_in_m + d_eff_m/2 + (0:Nlayers-1)*d_eff_m;

        [Rturn, Zturn] = meshgrid(r_turn_centers, z_turn_centers);
        r_turns = Rturn(:);  z_turns = Zturn(:);

        nTurns = numel(r_turns);                     % actual physical turn count
        L_wire = sum(2*pi * r_turns);                % actual total wire length
        Rcoil  = cfg.rhoCu * L_wire / A_cu;          % actual coil resistance

        Zq = z_turns + z0.';
        Rq = r_turns * ones(1, numel(z0));

        Aq     = F_Aphi(Zq, Rq);
        Phi    = 2*pi .* Rq .* Aq;
        lambda = sum(Phi, 1);                        % actual flux linkage

        dl_dz = gradient(lambda, z0);
        e     = -cfg.v_mps * dl_dz;
        Erms  = sqrt(mean(e.^2));
        Pmax  = (Erms^2) / (4 * Rcoil);

        results.nTurns(i,1)    = nTurns;
        results.Rcoil_Ohm(i,1) = Rcoil;
        results.Erms_V(i,1)    = Erms;
        results.Pmax_W(i,1)    = Pmax;
    end

    [bestP, idx] = max(results.Pmax_W);
    fprintf(['    Best OD = %.2f mm  |  Pmax = %.4f W  |  Erms = %.3f V  |  ' ...
             'R = %.3f Ohm  |  turns = %d\n'], ...
        results.OD_mm(idx), bestP, results.Erms_V(idx), ...
        results.Rcoil_Ohm(idx), results.nTurns(idx));
end