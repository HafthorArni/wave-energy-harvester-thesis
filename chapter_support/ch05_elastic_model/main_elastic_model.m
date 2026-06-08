%% main_elastic_model.m
% Static rope analysis using strain normalization.
%
% Key features of this model:
% 1) Uses cubic fits constrained through the origin: T(0) = 0
% 2) Prints RMSE / R^2 metrics for individual and unified fits
% 3) Adds pooled experimental data to the unified-model figure
% 4) Reports the valid measured strain range explicitly
% 5) Includes optional figure export for report use (PNG only)
%
% Final model form:
%   T(eps) = a*eps^3 + b*eps^2 + c*eps
%
% Note:
% eps = (L - L0_ref)/L0_ref
% The zero-load point is enforced as eps = 0 for each dataset.

clear; clc; close all;

%% -----------------------------
% 0) USER OPTIONS
% ------------------------------
SAVE_FIGURES = true;                 % true = export figures
OUTPUT_DIR   = 'rope_model_outputs';  % used only if SAVE_FIGURES = true

%% -----------------------------
% 1) CONSTANTS & DATA INPUT
% ------------------------------
g = 9.81;                             % m/s^2
masses = [0, 2.5, 4.8, 5.0, 7.8, 9.8];
F_actual = masses * g;                % N

tests(1).name       = '82 cm';
tests(1).tag        = 'M1';
tests(1).L0_ref     = mean([0.820, 0.825]);
tests(1).L_load     = [0.820, 1.015, 1.560, 1.630, 1.875, 1.975];
tests(1).L_unload   = [0.825, 1.085, 1.620, 1.665, 1.915, 1.975];
tests(1).color_main = [0.10, 0.30, 0.80];
tests(1).color_light= [0.55, 0.70, 0.95];
tests(1).marker     = 'o';

tests(2).name       = '48 cm';
tests(2).tag        = 'M2';
tests(2).L0_ref     = mean([0.480, 0.490]);
tests(2).L_load     = [0.480, 0.595, 0.930, 0.960, 1.110, 1.165];
tests(2).L_unload   = [0.490, 0.650, 1.010, 1.040, 1.130, 1.165];
tests(2).color_main = [0.80, 0.10, 0.10];
tests(2).color_light= [0.95, 0.60, 0.60];
tests(2).marker     = 's';

tests(3).name       = '36 cm';
tests(3).tag        = 'M3';
tests(3).L0_ref     = mean([0.355, 0.360]);
tests(3).L_load     = [0.355, 0.450, 0.695, 0.715, 0.820, 0.860];
tests(3).L_unload   = [0.360, 0.480, 0.740, 0.770, 0.840, 0.860];
tests(3).color_main = [0.10, 0.60, 0.10];
tests(3).color_light= [0.60, 0.85, 0.60];
tests(3).marker     = '^';

%% -----------------------------
% 2) CONVERT DATASETS TO STRAIN
% ------------------------------
for k = 1:numel(tests)
    tests(k).eps_load   = (tests(k).L_load   - tests(k).L0_ref) ./ tests(k).L0_ref;
    tests(k).eps_unload = (tests(k).L_unload - tests(k).L0_ref) ./ tests(k).L0_ref;

    % Avoid negative strain caused by small measurement mismatch at zero load
    tests(k).eps_load(tests(k).eps_load < 0)       = 0;
    tests(k).eps_unload(tests(k).eps_unload < 0)   = 0;

    % Force the unloaded reference point to be exactly zero strain
    tests(k).eps_load(1)   = 0;
    tests(k).eps_unload(1) = 0;

    tests(k).eps_avg = 0.5 * (tests(k).eps_load + tests(k).eps_unload);
    tests(k).eps_avg(1) = 0;
end

%% -----------------------------
% 3) BUILD INDIVIDUAL MODELS
%    Model form: T = a*eps^3 + b*eps^2 + c*eps
% ------------------------------
for k = 1:numel(tests)
    tests(k).p_load   = fit_cubic_through_origin(tests(k).eps_load,   F_actual);
    tests(k).p_unload = fit_cubic_through_origin(tests(k).eps_unload, F_actual);
    tests(k).p_avg    = fit_cubic_through_origin(tests(k).eps_avg,    F_actual);

    tests(k).stats_load   = fit_stats(tests(k).eps_load,   F_actual, tests(k).p_load);
    tests(k).stats_unload = fit_stats(tests(k).eps_unload, F_actual, tests(k).p_unload);
    tests(k).stats_avg    = fit_stats(tests(k).eps_avg,    F_actual, tests(k).p_avg);
end

%% -----------------------------
% 4) POOL DATA & BUILD UNIFIED MODEL
% ------------------------------
eps_load_all   = [tests(1).eps_load,   tests(2).eps_load,   tests(3).eps_load];
eps_unload_all = [tests(1).eps_unload, tests(2).eps_unload, tests(3).eps_unload];
eps_avg_all    = [tests(1).eps_avg,    tests(2).eps_avg,    tests(3).eps_avg];
F_all          = [F_actual, F_actual, F_actual];

p_unified_load   = fit_cubic_through_origin(eps_load_all,   F_all);
p_unified_unload = fit_cubic_through_origin(eps_unload_all, F_all);
p_unified_avg    = fit_cubic_through_origin(eps_avg_all,    F_all);

stats_unified_load   = fit_stats(eps_load_all,   F_all, p_unified_load);
stats_unified_unload = fit_stats(eps_unload_all, F_all, p_unified_unload);
stats_unified_avg    = fit_stats(eps_avg_all,    F_all, p_unified_avg);

eps_valid_max = max([eps_load_all, eps_unload_all, eps_avg_all]);

%% -----------------------------
% 5) NUMERICAL ALIGNMENT & CONSOLE OUTPUT
% ------------------------------
test_strains = [0.25, 0.50, 0.75, 1.00, 1.25, 1.40];

T_pred_1 = eval_cubic_through_origin(tests(1).p_avg, test_strains);
T_pred_2 = eval_cubic_through_origin(tests(2).p_avg, test_strains);
T_pred_3 = eval_cubic_through_origin(tests(3).p_avg, test_strains);

fprintf('=================================================================\n');
fprintf('  INDIVIDUAL MODEL ALIGNMENT COMPARISON (Average Curves)\n');
fprintf('=================================================================\n');
fprintf('Valid measured strain range: 0 <= eps <= %.4f\n\n', eps_valid_max);

fprintf('Strain | M1 (82cm) | M2 (48cm) | M3 (36cm) | Max Delta b/w Models\n');
fprintf('-----------------------------------------------------------------\n');
max_delta_vec = zeros(size(test_strains));
for i = 1:length(test_strains)
    max_val = max([T_pred_1(i), T_pred_2(i), T_pred_3(i)]);
    min_val = min([T_pred_1(i), T_pred_2(i), T_pred_3(i)]);
    max_delta_vec(i) = max_val - min_val;
    fprintf(' %4.2f  |  %6.2f N |  %6.2f N |  %6.2f N |    %6.2f N\n', ...
        test_strains(i), T_pred_1(i), T_pred_2(i), T_pred_3(i), max_delta_vec(i));
end
fprintf('-----------------------------------------------------------------\n');
fprintf('Mean spread across test strains: %.2f N\n', mean(max_delta_vec));
fprintf('Max spread across test strains : %.2f N\n\n', max(max_delta_vec));

fprintf('=================================================================\n');
fprintf('  ORIGIN-CONSTRAINED CUBIC COEFFICIENTS\n');
fprintf('  T(eps) = a*eps^3 + b*eps^2 + c*eps\n');
fprintf('=================================================================\n');
for k = 1:numel(tests)
    fprintf('%s avg fit    : [a b c] = [%8.3f, %8.3f, %8.3f]\n', ...
        tests(k).name, tests(k).p_avg(1), tests(k).p_avg(2), tests(k).p_avg(3));
end
fprintf('\n');
fprintf('Unified load   : [a b c] = [%8.3f, %8.3f, %8.3f]\n', p_unified_load(1),   p_unified_load(2),   p_unified_load(3));
fprintf('Unified unload : [a b c] = [%8.3f, %8.3f, %8.3f]\n', p_unified_unload(1), p_unified_unload(2), p_unified_unload(3));
fprintf('Unified avg    : [a b c] = [%8.3f, %8.3f, %8.3f]\n', p_unified_avg(1),    p_unified_avg(2),    p_unified_avg(3));
fprintf('\n');

fprintf('=================================================================\n');
fprintf('  FIT QUALITY\n');
fprintf('=================================================================\n');
for k = 1:numel(tests)
    fprintf('%s avg fit    : RMSE = %6.3f N,  R^2 = %.5f\n', ...
        tests(k).name, tests(k).stats_avg.rmse, tests(k).stats_avg.r2);
end
fprintf('\n');
fprintf('Unified load   : RMSE = %6.3f N,  R^2 = %.5f\n', stats_unified_load.rmse,   stats_unified_load.r2);
fprintf('Unified unload : RMSE = %6.3f N,  R^2 = %.5f\n', stats_unified_unload.rmse, stats_unified_unload.r2);
fprintf('Unified avg    : RMSE = %6.3f N,  R^2 = %.5f\n', stats_unified_avg.rmse,    stats_unified_avg.r2);
fprintf('=================================================================\n\n');

fprintf('Recommended final report model (average fit over pooled strain data):\n');
fprintf('T(eps) = %.4f*eps^3 + %.4f*eps^2 + %.4f*eps\n\n', ...
    p_unified_avg(1), p_unified_avg(2), p_unified_avg(3));

%% -----------------------------
% 6) PLOT PREPARATION
% ------------------------------
eps_plot = linspace(0, 1.5, 600);
for k = 1:numel(tests)
    tests(k).T_load_plot   = eval_cubic_through_origin(tests(k).p_load,   eps_plot);
    tests(k).T_unload_plot = eval_cubic_through_origin(tests(k).p_unload, eps_plot);
    tests(k).T_avg_plot    = eval_cubic_through_origin(tests(k).p_avg,    eps_plot);
end

T_unified_load_plot   = eval_cubic_through_origin(p_unified_load,   eps_plot);
T_unified_unload_plot = eval_cubic_through_origin(p_unified_unload, eps_plot);
T_unified_avg_plot    = eval_cubic_through_origin(p_unified_avg,    eps_plot);

%% -----------------------------
% 7) PLOT 1: INDIVIDUAL MODEL ALIGNMENT
% ------------------------------
fig1 = figure('Name', 'Individual Strain Model Alignment', ...
              'Color', 'w', 'Position', [100, 100, 1050, 680]);
hold on; grid on; box on;
set(gca, 'FontSize', 12, 'LineWidth', 1.2);

for k = 1:numel(tests)
    % Loading / unloading fits (light dotted, no legend entry)
    plot(eps_plot, tests(k).T_load_plot,   ':', ...
        'Color', tests(k).color_light, 'LineWidth', 1.4, 'HandleVisibility', 'off');
    plot(eps_plot, tests(k).T_unload_plot, ':', ...
        'Color', tests(k).color_light, 'LineWidth', 1.4, 'HandleVisibility', 'off');

    % Average fit
    plot(eps_plot, tests(k).T_avg_plot, '-', ...
        'Color', tests(k).color_main, 'LineWidth', 2.5, ...
        'DisplayName', sprintf('%s avg fit', tests(k).name));

    % Average data points
    plot(tests(k).eps_avg, F_actual, tests(k).marker, ...
        'MarkerEdgeColor', tests(k).color_main, ...
        'MarkerFaceColor', 'w', ...
        'MarkerSize', 8, 'LineWidth', 1.8, ...
        'DisplayName', sprintf('%s avg data', tests(k).name));
end

xlabel('Strain $\epsilon = \Delta L / L_0$', 'Interpreter', 'latex', 'FontSize', 18);
ylabel('Tension $T$ [N]', 'Interpreter', 'latex', 'FontSize', 18);
legend('Location', 'northwest', 'FontSize', 12, 'Box', 'on');
xlim([0 1.5]);
ylim([0 110]);

% Mark valid data range
xline(eps_valid_max, '--k', 'LineWidth', 1.2, 'HandleVisibility', 'off');
text(eps_valid_max - 0.02, 5, sprintf('measured max \\epsilon = %.2f', eps_valid_max), ...
    'Rotation', 90, 'HorizontalAlignment', 'left', 'VerticalAlignment', 'bottom', ...
    'FontSize', 10, 'Color', [0.15 0.15 0.15]);

%% -----------------------------
% 8) PLOT 2: UNIFIED MODEL + POOLED DATA
% ------------------------------
fig2 = figure('Name', 'Unified Strain Model', ...
              'Color', 'w', 'Position', [150, 120, 980, 650]);
hold on; grid on; box on;
set(gca, 'FontSize', 12, 'LineWidth', 1.2);

% Pooled experimental points
plot(eps_load_all, F_all, 'o', ...
    'MarkerSize', 6.5, 'LineWidth', 1.4, ...
    'MarkerFaceColor', 'w', ...
    'MarkerEdgeColor', [0.80 0.20 0.20], ...
    'DisplayName', 'Pooled loading data');

plot(eps_unload_all, F_all, 's', ...
    'MarkerSize', 6.5, 'LineWidth', 1.4, ...
    'MarkerFaceColor', 'w', ...
    'MarkerEdgeColor', [0.20 0.40 0.80], ...
    'DisplayName', 'Pooled unloading data');

% Unified fits
plot(eps_plot, T_unified_load_plot, '--', ...
    'Color', [0.80 0.20 0.20], 'LineWidth', 2.2, ...
    'DisplayName', 'Unified loading fit');

plot(eps_plot, T_unified_unload_plot, '--', ...
    'Color', [0.20 0.40 0.80], 'LineWidth', 2.2, ...
    'DisplayName', 'Unified unloading fit');

plot(eps_plot, T_unified_avg_plot, '-', ...
    'Color', [0.10 0.10 0.10], 'LineWidth', 3.0, ...
    'DisplayName', 'Unified average fit');

xlabel('Strain $\epsilon = \Delta L / L_0$', 'Interpreter', 'latex', 'FontSize', 18);
ylabel('Tension $T$ [N]', 'Interpreter', 'latex', 'FontSize', 18);
legend('Location', 'northwest', 'FontSize', 12, 'Box', 'on');
xlim([0 1.5]);
ylim([0 110]);

xline(eps_valid_max, '--k', 'LineWidth', 1.2, 'HandleVisibility', 'off');
text(eps_valid_max - 0.02, 5, sprintf('measured max \\epsilon = %.2f', eps_valid_max), ...
    'Rotation', 90, 'HorizontalAlignment', 'left', 'VerticalAlignment', 'bottom', ...
    'FontSize', 10, 'Color', [0.15 0.15 0.15]);

%% -----------------------------
% 9) OPTIONAL EXPORT
% ------------------------------
if SAVE_FIGURES
    if ~exist(OUTPUT_DIR, 'dir')
        mkdir(OUTPUT_DIR);
    end
    
    exportgraphics(fig1, fullfile(OUTPUT_DIR, 'separate_strain_models.png'), 'Resolution', 300);
    exportgraphics(fig2, fullfile(OUTPUT_DIR, 'unified_strain_model.png'), 'Resolution', 300);
    
    fprintf('Figures exported to folder: %s\n', OUTPUT_DIR);
end

%% ========================================================================
%  LOCAL FUNCTIONS
% ========================================================================

function p = fit_cubic_through_origin(eps, T)
% Fits T = a*eps^3 + b*eps^2 + c*eps
    eps = eps(:);
    T   = T(:);

    X = [eps.^3, eps.^2, eps];
    p = X \ T;              % least-squares solution
    p = p.';                % row vector [a b c]
end

function T_hat = eval_cubic_through_origin(p, eps)
% Evaluates T = a*eps^3 + b*eps^2 + c*eps
    T_hat = p(1).*eps.^3 + p(2).*eps.^2 + p(3).*eps;
end

function stats = fit_stats(eps, T, p)
% Returns RMSE and R^2
    T_pred = eval_cubic_through_origin(p, eps(:));
    T_true = T(:);

    residuals = T_true - T_pred;
    ss_res = sum(residuals.^2);
    ss_tot = sum((T_true - mean(T_true)).^2);

    stats.rmse = sqrt(mean(residuals.^2));
    stats.r2   = 1 - ss_res / ss_tot;
end