%% validate_and_analyze.m
% =================================================================
%  PURPOSE:
%    Field-level validation and full-rod analysis for Chapter 4:
%
%      1. Field validation against measurements
%         Overlay both FEM field maps (ANSYS subsection, MATLAB PDE
%         coil window) with the measured radial and axial probe data
%         over one 60 mm magnetic period. Compute RMSE/MAE summaries.
%
%      2. Full-rod Br heatmap
%         Plot the radial field component over the entire 1010 mm
%         rod from the MATLAB PDE full-rod export.
%
%      3. Full-rod Br/Bz line scan
%         Plot both field components along a line just outside the
%         rod surface, across the full rod length.
%
%  PRECONDITIONS:
%    Both export scripts must have already been run, producing:
%      exports_ansys/field_R13.5-37.0_Z-75.0-75.0_dr0.050_dz0.050.csv
%      exports_pde/field_PDE_case_A_coil_window.csv
%      exports_pde/field_PDE_case_A_full_rod.csv
%    (and the matching .json files)
%
%  OUTPUT (all into output/output_validate_and_analyze/):
%    validation_radial_field_dual_FEM.png
%    validation_axial_field_dual_FEM.png
%    field_validation_summary.csv
%    pde_full_rod_Br_heatmap.png
%    pde_full_rod_linescan.png
% =================================================================
clear; close all; clc;

%% ===================== USER SETTINGS =====================
ANSYS_csv  = 'exports_ansys/field_R13.5-37.0_Z-75.0-75.0_dr0.050_dz0.050.csv';
ANSYS_json = 'exports_ansys/field_R13.5-37.0_Z-75.0-75.0_dr0.050_dz0.050.json';

PDE_coil_csv   = 'exports_pde/field_PDE_case_A_coil_window.csv';
PDE_coil_json  = 'exports_pde/field_PDE_case_A_coil_window.json';

PDE_full_csv   = 'exports_pde/field_PDE_case_A_full_rod.csv';
PDE_full_json  = 'exports_pde/field_PDE_case_A_full_rod.json';

saveDir = fullfile(pwd, 'output', 'output_validate_and_analyze');
if ~exist(saveDir, 'dir'); mkdir(saveDir); end

% Field validation settings
period_mm       = 60.0;
r_probe_rad_mm  = 14.50;
r_probe_ax_mm   = 15.65;

% Fallback reference-spacer position for legacy ANSYS exports that may
% not have explicit reference_spacer.z_center_mm in the JSON. For the
% standard -75..75 mm export, the central 60 mm period starts at -30 mm.
fallback_reference_spacer_z_mm = -30.0;

%% ===================== EXPERIMENTAL DATA =====================
exp_pos_mm = [0, 0.35, 0.5, 1.0, 1.5, 2.0, 2.5, 2.65, ...
              3.0, 3.35, 3.5, 4.0, 4.5, 5.0, 5.5, 5.65, 6.0] * 10;

exp_Brad_T = [6200, 7100, 5000, 1500, 100, 1000, 4600, 7100, ...
              6200, 7100, 4500, 1300, 100, 1600, 6700, 7100, 6300] / 10000;

exp_Bax_T  = [500, 1500, 3500, 3200, 3000, 3300, 4000, 3000, ...
              200, 2500, 3700, 3200, 3000, 3500, 2500, 1700, 500] / 10000;

%% ===================== CHECK INPUT FILES =====================
if ~isfile(ANSYS_csv) || ~isfile(ANSYS_json)
    error(['ANSYS field map not found at:\n  %s\n  %s\n' ...
           'Run ansys_export.py first.'], ANSYS_csv, ANSYS_json);
end
if ~isfile(PDE_coil_csv) || ~isfile(PDE_coil_json)
    error(['PDE coil-window field map not found at:\n  %s\n  %s\n' ...
           'Run matlab_export.m first.'], PDE_coil_csv, PDE_coil_json);
end
if ~isfile(PDE_full_csv) || ~isfile(PDE_full_json)
    error(['PDE full-rod field map not found at:\n  %s\n  %s\n' ...
           'Run matlab_export.m first.'], PDE_full_csv, PDE_full_json);
end

%% ============================================================
%  PART 1: FIELD VALIDATION AGAINST MEASUREMENTS
%  ============================================================
fprintf('\n=== PART 1: Field validation against measurements ===\n');

ansys_map = load_field_map( ...
    'ANSYS Maxwell  (8-magnet subsection)', ...
    ANSYS_csv, ANSYS_json, fallback_reference_spacer_z_mm);

pde_map = load_field_map( ...
    'MATLAB PDE Toolbox  (full 31-magnet rod)', ...
    PDE_coil_csv, PDE_coil_json, fallback_reference_spacer_z_mm);

maps = [ansys_map, pde_map];

% Sample each model over one magnetic period at the probe radii
for k = 1:numel(maps)
    step_mm = maps(k).dz_mm;
    maps(k).x_model_mm = 0:step_mm:(period_mm - step_mm);

    z_query_m = (maps(k).reference_spacer_z_mm + maps(k).x_model_mm) * 1e-3;

    maps(k).Brad_model_T = abs(maps(k).F_Br( ...
        z_query_m, r_probe_rad_mm*1e-3 * ones(size(z_query_m))));

    maps(k).Bax_model_T = abs(maps(k).F_Bz( ...
        z_query_m, r_probe_ax_mm*1e-3 * ones(size(z_query_m))));

    % Sample at experimental positions for RMSE/MAE
    z_exp_m = (maps(k).reference_spacer_z_mm + exp_pos_mm) * 1e-3;
    maps(k).Brad_at_exp_T = abs(maps(k).F_Br( ...
        z_exp_m, r_probe_rad_mm*1e-3 * ones(size(z_exp_m))));
    maps(k).Bax_at_exp_T = abs(maps(k).F_Bz( ...
        z_exp_m, r_probe_ax_mm*1e-3 * ones(size(z_exp_m))));
end

% Numerical summary
nMaps = numel(maps);
Source = strings(nMaps, 1);
Nr_col = zeros(nMaps, 1);
Nz_col = zeros(nMaps, 1);
dr_col = zeros(nMaps, 1);
dz_col = zeros(nMaps, 1);
ref_col = zeros(nMaps, 1);
radial_RMSE_T = zeros(nMaps, 1);
radial_MAE_T  = zeros(nMaps, 1);
axial_RMSE_T  = zeros(nMaps, 1);
axial_MAE_T   = zeros(nMaps, 1);

for k = 1:nMaps
    radial_err = maps(k).Brad_at_exp_T(:) - exp_Brad_T(:);
    axial_err  = maps(k).Bax_at_exp_T(:)  - exp_Bax_T(:);

    Source(k) = string(maps(k).label);
    Nr_col(k) = maps(k).Nr;
    Nz_col(k) = maps(k).Nz;
    dr_col(k) = maps(k).dr_mm;
    dz_col(k) = maps(k).dz_mm;
    ref_col(k) = maps(k).reference_spacer_z_mm;
    radial_RMSE_T(k) = sqrt(mean(radial_err.^2));
    radial_MAE_T(k)  = mean(abs(radial_err));
    axial_RMSE_T(k)  = sqrt(mean(axial_err.^2));
    axial_MAE_T(k)   = mean(abs(axial_err));
end

summary_validation = table( ...
    Source, Nr_col, Nz_col, dr_col, dz_col, ref_col, ...
    radial_RMSE_T, radial_MAE_T, axial_RMSE_T, axial_MAE_T, ...
    'VariableNames', {'Source', 'Nr', 'Nz', 'dr_mm', 'dz_mm', ...
    'reference_spacer_z_mm', 'radial_RMSE_T', 'radial_MAE_T', ...
    'axial_RMSE_T', 'axial_MAE_T'});

fprintf('\n  ---------------------------------------------------------\n');
fprintf('  FIELD VALIDATION SUMMARY\n');
fprintf('  ---------------------------------------------------------\n');
disp(summary_validation);
writetable(summary_validation, fullfile(saveDir, 'field_validation_summary.csv'));

% Radial field validation plot
fig1 = figure('Name', 'Validation: Radial Field', 'Color', 'w', ...
              'Position', [120 120 820 520]);
plot(maps(1).x_model_mm, maps(1).Brad_model_T, 'LineWidth', 1.8, ...
    'DisplayName', maps(1).label); hold on;
plot(maps(2).x_model_mm, maps(2).Brad_model_T, '--', 'LineWidth', 1.8, ...
    'DisplayName', maps(2).label);
plot(exp_pos_mm, exp_Brad_T, 'o', 'MarkerFaceColor', 'r', ...
    'MarkerEdgeColor', 'k', 'DisplayName', 'Measured probe data');
grid on;
xlabel('Axial position within period (mm)', 'FontWeight', 'bold');
ylabel('Radial field |B_r| (T)', 'FontWeight', 'bold');
title(sprintf('Radial Field Validation  (probe r = %.2f mm)', r_probe_rad_mm));
legend('Location', 'best');
xlim([0, period_mm]);
set(gca, 'XTick', 0:10:period_mm, 'FontSize', 11, 'LineWidth', 1.1);
exportgraphics(fig1, fullfile(saveDir, 'validation_radial_field_dual_FEM.png'), ...
    'Resolution', 300);

% Axial field validation plot
fig2 = figure('Name', 'Validation: Axial Field', 'Color', 'w', ...
              'Position', [120 120 820 520]);
plot(maps(1).x_model_mm, maps(1).Bax_model_T, 'LineWidth', 1.8, ...
    'DisplayName', maps(1).label); hold on;
plot(maps(2).x_model_mm, maps(2).Bax_model_T, '--', 'LineWidth', 1.8, ...
    'DisplayName', maps(2).label);
plot(exp_pos_mm, exp_Bax_T, 'o', 'MarkerFaceColor', 'r', ...
    'MarkerEdgeColor', 'k', 'DisplayName', 'Measured probe data');
grid on;
xlabel('Axial position within period (mm)', 'FontWeight', 'bold');
ylabel('Axial field |B_z| (T)', 'FontWeight', 'bold');
title(sprintf('Axial Field Validation  (probe r = %.2f mm)', r_probe_ax_mm));
legend('Location', 'best');
xlim([0, period_mm]);
set(gca, 'XTick', 0:10:period_mm, 'FontSize', 11, 'LineWidth', 1.1);
exportgraphics(fig2, fullfile(saveDir, 'validation_axial_field_dual_FEM.png'), ...
    'Resolution', 300);

%% ============================================================
%  PART 2: FULL-ROD Br HEATMAP
%  ============================================================
fprintf('\n=== PART 2: Full-rod Br heatmap ===\n');

full_map = load_field_map( ...
    'MATLAB PDE Toolbox  (full rod)', ...
    PDE_full_csv, PDE_full_json, NaN);

% Prepare heatmap data: pull Br from the loaded grid, mask inside rod, mirror.
% The full-rod export uses absolute z coordinates (z=0 at rod start).
Rrod_mm = full_map.meta.geometry.Rrod_mm;
[ZH, RH] = meshgrid(full_map.z_mm, full_map.r_mm);

Br_air = full_map.Br';   % grid is [Nz x Nr] in stored form; we want [Nr x Nz]
Br_air(RH < Rrod_mm) = NaN;

% Mirror radially for symmetric display about rod axis
r_sym_mm = [-fliplr(full_map.r_mm(2:end)), full_map.r_mm];
Br_sym   = [flipud(Br_air(2:end,:)); Br_air];

fig3 = figure('Color', 'w', 'Position', [100 100 1400 350]);
imagesc(full_map.z_mm, r_sym_mm, Br_sym);
set(gca, 'YDir', 'normal');
axis equal tight;
xlabel('Axial position z (mm)', 'FontWeight', 'bold');
ylabel('Radial position r (mm)', 'FontWeight', 'bold');
title('Radial field B_r(r,z) — full 1010 mm rod (MATLAB PDE Toolbox)', ...
    'FontWeight', 'bold');
cb = colorbar;
cb.Label.String = 'B_r (T)';

cmax = max(abs(Br_sym(:)), [], 'omitnan');
if isfinite(cmax) && cmax > 0
    clim([-cmax, cmax]);
end
colormap(parula);
set(gca, 'FontSize', 10, 'LineWidth', 1.0);

exportgraphics(fig3, fullfile(saveDir, 'pde_full_rod_Br_heatmap.png'), ...
    'Resolution', 300);
fprintf('  Saved Br heatmap.\n');

%% ============================================================
%  PART 3: FULL-ROD Br/Bz LINE SCAN
%  ============================================================
fprintf('\n=== PART 3: Full-rod line scan ===\n');

% Probe at r = Rrod + 1 mm, just outside the rod surface, sampled on the
% same axial grid as the export (linear interp at this radius).
r_probe_full_mm = Rrod_mm + 1.0;

% Build interpolants from the loaded full-rod grid
F_Br_full = griddedInterpolant({full_map.z_mm * 1e-3, full_map.r_mm * 1e-3}, ...
    full_map.Br, 'linear', 'nearest');
F_Bz_full = griddedInterpolant({full_map.z_mm * 1e-3, full_map.r_mm * 1e-3}, ...
    full_map.Bz, 'linear', 'nearest');

Lrod_mm = full_map.meta.geometry.Lrod_mm;
Nz_line = 4000;
z_line_mm = linspace(0, Lrod_mm, Nz_line);

Br_line = F_Br_full(z_line_mm * 1e-3, ...
    r_probe_full_mm * 1e-3 * ones(size(z_line_mm)));
Bz_line = F_Bz_full(z_line_mm * 1e-3, ...
    r_probe_full_mm * 1e-3 * ones(size(z_line_mm)));

fig4 = figure('Color', 'w', 'Position', [100 100 1100 600]);

subplot(2, 1, 1);
plot(z_line_mm, Br_line, 'LineWidth', 1.0, ...
    'Color', [0 0.4470 0.7410]);
grid on;
ylabel('B_r (T)', 'FontWeight', 'bold');
title(sprintf('Radial field B_r along the rod at r = %.1f mm  (MATLAB PDE)', ...
    r_probe_full_mm), 'FontWeight', 'bold');
xlim([0, Lrod_mm]);
set(gca, 'FontSize', 10, 'LineWidth', 1.0);

subplot(2, 1, 2);
plot(z_line_mm, Bz_line, 'LineWidth', 1.0, ...
    'Color', [0.8500 0.3250 0.0980]);
grid on;
xlabel('Axial position z (mm)', 'FontWeight', 'bold');
ylabel('B_z (T)', 'FontWeight', 'bold');
title('Axial field B_z along the rod at the same probe radius', ...
    'FontWeight', 'bold');
xlim([0, Lrod_mm]);
set(gca, 'FontSize', 10, 'LineWidth', 1.0);

exportgraphics(fig4, fullfile(saveDir, 'pde_full_rod_linescan.png'), ...
    'Resolution', 300);
fprintf('  Saved line scan.\n');

fprintf('\nAll plots and summaries saved to:\n  %s\n', saveDir);

%% =========================================================================
%  LOCAL FUNCTIONS
%  =========================================================================
function fmap = load_field_map(label, csvFile, jsonFile, fallback_reference_spacer_z_mm)
    if ~isfile(csvFile)
        error('CSV export not found:\n  %s', csvFile);
    end
    if ~isfile(jsonFile)
        error('JSON metadata file not found:\n  %s', jsonFile);
    end

    meta = jsondecode(fileread(jsonFile));
    g = meta.grid;

    Nr = g.Nr;
    Nz = g.Nz;

    T = readtable(csvFile);
    T = sortrows(T, {'z','x'});

    if height(T) ~= Nr*Nz
        error(['Grid size mismatch for %s:\n' ...
               '  JSON says Nr*Nz = %d, but CSV contains %d rows.'], ...
               label, Nr*Nz, height(T));
    end

    r_offset_mm = 0;
    z_offset_mm = 0;
    if isfield(g, 'r_offset_mm'); r_offset_mm = g.r_offset_mm; end
    if isfield(g, 'z_offset_mm'); z_offset_mm = g.z_offset_mm; end

    r_mm = linspace(g.r_min_mm, g.r_max_mm, Nr) + r_offset_mm;
    z_mm = linspace(g.z_min_mm, g.z_max_mm, Nz) + z_offset_mm;

    Br = reshape(T.v1, [Nr, Nz])';   % [Nz x Nr]
    Bz = reshape(T.v3, [Nr, Nz])';   % [Nz x Nr]

    r_m = r_mm * 1e-3;
    z_m = z_mm * 1e-3;

    F_Br = griddedInterpolant({z_m, r_m}, Br, 'linear', 'nearest');
    F_Bz = griddedInterpolant({z_m, r_m}, Bz, 'linear', 'nearest');

    reference_spacer_z_mm = get_reference_spacer_z_mm(meta, fallback_reference_spacer_z_mm);

    fmap.label = label;
    fmap.csvFile = csvFile;
    fmap.jsonFile = jsonFile;
    fmap.meta = meta;
    fmap.Nr = Nr;
    fmap.Nz = Nz;
    fmap.r_mm = r_mm;
    fmap.z_mm = z_mm;
    fmap.dr_mm = mean(diff(r_mm));
    fmap.dz_mm = mean(diff(z_mm));
    fmap.reference_spacer_z_mm = reference_spacer_z_mm;
    fmap.Br = Br;
    fmap.Bz = Bz;
    fmap.F_Br = F_Br;
    fmap.F_Bz = F_Bz;

    fprintf('  Loaded: %s\n', label);
    fprintf('    CSV : %s\n', csvFile);
    fprintf('    Grid: Nr=%d, Nz=%d, dr=%.4f mm, dz=%.4f mm\n', ...
        Nr, Nz, fmap.dr_mm, fmap.dz_mm);
    if ~isnan(reference_spacer_z_mm)
        fprintf('    Reference spacer z = %.3f mm\n', reference_spacer_z_mm);
    end
end

function reference_spacer_z_mm = get_reference_spacer_z_mm(meta, fallback_value_mm)
    reference_spacer_z_mm = fallback_value_mm;

    if isfield(meta, 'geometry')
        geom = meta.geometry;

        if isfield(geom, 'reference_spacer') && ...
           isfield(geom.reference_spacer, 'z_center_mm')
            reference_spacer_z_mm = geom.reference_spacer.z_center_mm;
            return;
        end
        if isfield(geom, 'reference_spacer_z_center_mm')
            reference_spacer_z_mm = geom.reference_spacer_z_center_mm;
            return;
        end
        if isfield(geom, 'reference_spacer_z_mm')
            reference_spacer_z_mm = geom.reference_spacer_z_mm;
            return;
        end
        if isfield(geom, 'period_origin_z_mm')
            reference_spacer_z_mm = geom.period_origin_z_mm;
            return;
        end
    end

    if ~isnan(fallback_value_mm)
        warning(['No reference spacer position was found in JSON metadata. ' ...
                 'Using fallback reference_spacer_z_mm = %.3f mm.'], ...
                 reference_spacer_z_mm);
    end
end
