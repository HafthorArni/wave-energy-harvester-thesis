% Magnetic Rod Analysis - Combined Model & Data Validation
% --------------------------------------------------------
% PURPOSE:
% 1. Compares Raw Measurement 1 vs Measurement 2 to show consistency.
% 2. Generates TWO Physics-Based Models for Case B:
%    - Case B1: OEM-Inferred, R = 1.20 cm
%    - Case B2: OEM-Inferred, R = 1.30 cm
% 3. Compares both against the fixed Case A model and averaged data.
%
% OUTPUT:
%   Figure 1: Raw Measurement Comparison
%   Figure 2: Validation plot with Case B = 1.20
%   Figure 3: Validation plot with Case B = 1.30

clear; clc; close all;

% ==========================================
% 1. SYSTEM PARAMETERS (GEOMETRY)
% ==========================================
R_Outer   = 1.35;  % Outer radius of steel tube (cm) [Diameter = 2.7 cm]
L         = 1.15;  % Half-length of one magnet (cm) [Length = 2.3 cm]
Unit_Cell = 3.0;   % Periodicity [Magnet 2.3 cm + Spacer 0.7 cm]

% ==========================================
% 2. PROBE POSITIONS
% ==========================================
probe_offset_radial = 0.10;
r_meas_radial       = R_Outer + probe_offset_radial;

probe_offset_axial  = 0.215;
r_meas_axial        = R_Outer + probe_offset_axial;

% ==========================================
% 3. MATERIAL PROPERTIES
% ==========================================

% --- CASE A: Surface-Derived Model ---
R_Mag_A = 1.35;
Br_A    = 11000;   % Gauss

% --- CASE B1: OEM-Inferred Model ---
R_Mag_B1 = 1.20;
Br_B1    = 16000;  % Gauss

% --- CASE B2: OEM-Inferred Model ---
R_Mag_B2 = 1.30;
Br_B2    = 12500;  % Gauss

% ==========================================
% 4. EXPERIMENTAL DATA
% ==========================================
z_exp = [0.0, 0.35, 0.5, 1.0, 1.5, 2.0, 2.5, 2.65, 3.0, 3.35, 3.5, 4.0, 4.5, 5.0, 5.5, 5.65, 6.0];

% --- Raw Measurements ---
rad_1 = [6200, 7100, 5000, 1500, 100, 1000, 4600, 7100, 6200, 7100, 4500, 1300, 100, 1600, 6700, 7100, 6300];
ax_1  = [500, 1500, 3500, 3200, 3000, 3300, 4000, 3000, 200, 2500, 3700, 3200, 3000, 3500, 2500, 1700, 500];

rad_2 = [6200, 7000, 5300, 1400, 500, 1200, 4500, 7000, 6100, 7000, 4300, 1200, 200, 1500, 6500, 7000, 6200];
ax_2  = [600, 1500, 3000, 2900, 3000, 3500, 4200, 3000, 500, 2500, 3200, 3000, 3000, 3800, 2800, 2000, 500];

% --- Averages ---
rad_exp = mean([rad_1; rad_2], 1);
ax_exp  = mean([ax_1; ax_2], 1);

% ==========================================
% 5. RAW DATA INTEGRITY CHECK
% ==========================================
figure('Name', 'Raw Measurement Comparison', 'Color', 'w', 'Position', [950 100 900 650]);

subplot(2,1,1);
plot(z_exp, rad_1, '-bo', 'LineWidth', 1.5, 'MarkerSize', 5, 'DisplayName', 'Measurement 1'); hold on;
plot(z_exp, rad_2, '--rx', 'LineWidth', 1.5, 'MarkerSize', 6, 'DisplayName', 'Measurement 2');
hold off;
title('Radial Magnetic Field Strength (Raw Data)', 'FontWeight', 'bold');
xlabel('Distance (cm)');
ylabel('Gauss');
grid on;
legend('Location', 'best');
xlim([0 6]);

subplot(2,1,2);
plot(z_exp, ax_1, '-bo', 'LineWidth', 1.5, 'MarkerSize', 5, 'DisplayName', 'Measurement 1'); hold on;
plot(z_exp, ax_2, '--rx', 'LineWidth', 1.5, 'MarkerSize', 6, 'DisplayName', 'Measurement 2');
hold off;
title('Axial Magnetic Field Strength (Raw Data)', 'FontWeight', 'bold');
xlabel('Distance (cm)');
ylabel('Gauss');
grid on;
legend('Location', 'best');
xlim([0 6]);

% ==========================================
% 6. SIMULATION GRID
% ==========================================
magnet_indices = -3:4;
z_fine = linspace(0, 6, 601);

% ==========================================
% 7. PRECOMPUTE CASE A
% ==========================================
[Model_Rad_A, Model_Ax_A] = compute_total_model( ...
    z_fine, magnet_indices, Unit_Cell, ...
    r_meas_radial, r_meas_axial, ...
    R_Mag_A, Br_A, L);

% ==========================================
% 8. COMPUTE CASE B = 1.20
% ==========================================
[Model_Rad_B1, Model_Ax_B1] = compute_total_model( ...
    z_fine, magnet_indices, Unit_Cell, ...
    r_meas_radial, r_meas_axial, ...
    R_Mag_B1, Br_B1, L);

% ==========================================
% 9. COMPUTE CASE B = 1.30
% ==========================================
[Model_Rad_B2, Model_Ax_B2] = compute_total_model( ...
    z_fine, magnet_indices, Unit_Cell, ...
    r_meas_radial, r_meas_axial, ...
    R_Mag_B2, Br_B2, L);

% ==========================================
% 10. PLOT: CASE B = 1.20
% ==========================================
plot_validation_figure( ...
    z_exp, rad_exp, ax_exp, z_fine, ...
    Model_Rad_A, Model_Ax_A, ...
    Model_Rad_B1, Model_Ax_B1, ...
    '1.20');

% ==========================================
% 11. PLOT: CASE B = 1.30
% ==========================================
plot_validation_figure( ...
    z_exp, rad_exp, ax_exp, z_fine, ...
    Model_Rad_A, Model_Ax_A, ...
    Model_Rad_B2, Model_Ax_B2, ...
    '1.30');

% ==========================================
% LOCAL FUNCTIONS
% ==========================================

function [Model_Rad, Model_Ax] = compute_total_model( ...
    z_fine, magnet_indices, Unit_Cell, ...
    r_meas_radial, r_meas_axial, ...
    R_Mag, Br, L)

    % Scaling factor
    B_center = Br * (L / sqrt(R_Mag^2 + L^2));
    [Bz_dummy, ~] = cyl_field_loops(0, 0, R_Mag, L, 1.0);
    Scale = B_center / Bz_dummy;

    B_rad_total = zeros(size(z_fine));
    B_ax_total  = zeros(size(z_fine));

    for k = magnet_indices
        center_pos = 1.5 + k * Unit_Cell;
        polarity   = (-1)^k;

        dz = z_fine - center_pos;

        [~, Br_pos_rad] = cyl_field_loops(dz, r_meas_radial, R_Mag, L, 1.0);
        [Bz_pos_ax, ~]  = cyl_field_loops(dz, r_meas_axial,  R_Mag, L, 1.0);

        B_rad_total = B_rad_total + polarity * Br_pos_rad * Scale;
        B_ax_total  = B_ax_total  + polarity * Bz_pos_ax  * Scale;
    end

    Model_Rad = abs(B_rad_total);
    Model_Ax  = abs(B_ax_total);
end

function plot_validation_figure( ...
    z_exp, rad_exp, ax_exp, z_fine, ...
    Model_Rad_A, Model_Ax_A, ...
    Model_Rad_B, Model_Ax_B, ...
    caseB_radius_str)

    figure('Name', ['Physics Validation - Case B R=' caseB_radius_str], ...
           'Color', 'w', 'Position', [100 100 1100 700]);

    % -------- Radial subplot --------
    subplot(2,1,1);
    plot(z_exp, rad_exp, 'bo', ...
        'DisplayName', 'Exp Data (Avg)', ...
        'MarkerFaceColor', 'b', 'MarkerSize', 7); hold on;

    plot(z_fine, Model_Rad_A, 'k-', ...
        'LineWidth', 2.2, ...
        'DisplayName', 'Case A: Surface Fit (R=1.35)');

    plot(z_fine, Model_Rad_B, '--', ...
        'Color', [0 0.9 0], ...
        'LineWidth', 2.5, ...
        'DisplayName', ['Case B: OEM Spec (R=' caseB_radius_str ')']);

    xline(0.35, ':', 'Color', [0.65 0.65 0.65], 'LineWidth', 2, 'HandleVisibility', 'off');
    xline(2.65, ':', 'Color', [0.65 0.65 0.65], 'LineWidth', 2, 'HandleVisibility', 'off');

    title(['Radial Field: N33 (Surface) vs N35UH (Internal)'], ...
        'FontWeight', 'bold', 'FontSize', 16);
    ylabel('Gauss', 'FontWeight', 'bold');
    grid on;
    xlim([0 6]);
    ylim([0 8000]);
    legend('Location', 'south');
    set(gca, 'FontSize', 12, 'LineWidth', 1.2);

    % -------- Axial subplot --------
    subplot(2,1,2);
    plot(z_exp, ax_exp, 'ro', ...
        'DisplayName', 'Exp Data (Avg)', ...
        'MarkerFaceColor', 'r', 'MarkerSize', 7); hold on;

    plot(z_fine, Model_Ax_A, 'k-', ...
        'LineWidth', 2.2, ...
        'DisplayName', 'Case A: Surface Fit (R=1.35)');

    plot(z_fine, Model_Ax_B, '--', ...
        'Color', [0 0.9 0], ...
        'LineWidth', 2.5, ...
        'DisplayName', ['Case B: OEM Spec (R=' caseB_radius_str ')']);

    xline(0.35, ':', 'Color', [0.65 0.65 0.65], 'LineWidth', 2, 'HandleVisibility', 'off');
    xline(2.65, ':', 'Color', [0.65 0.65 0.65], 'LineWidth', 2, 'HandleVisibility', 'off');

    title('Axial Field Validation', 'FontWeight', 'bold', 'FontSize', 16);
    xlabel('Distance (cm)', 'FontWeight', 'bold');
    ylabel('Gauss', 'FontWeight', 'bold');
    grid on;
    xlim([0 6]);
    ylim([0 5000]);
    legend('Location', 'southeast');
    set(gca, 'FontSize', 12, 'LineWidth', 1.2);
end

function [Bz, Br] = cyl_field_loops(z_vec, r, R, L, Intensity)
% Calculates the field of a finite solenoid by discretizing it into loops.
% Includes simple spatial averaging to mimic Hall probe width.

    probe_width_cm = 0.05;
    z_offsets = [-probe_width_cm/2, 0, probe_width_cm/2];

    Bz_avg = zeros(size(z_vec));
    Br_avg = zeros(size(z_vec));

    for offset = z_offsets
        z_shifted = z_vec + offset;

        N_loops = 80;
        dz = (2 * L) / N_loops;
        z_loops = linspace(-L + dz/2, L - dz/2, N_loops);

        Bz_temp = zeros(size(z_vec));
        Br_temp = zeros(size(z_vec));

        for i = 1:N_loops
            z_loop = z_shifted - z_loops(i);

            alpha = r / R;
            beta  = z_loop ./ R;
            Q     = (1 + alpha).^2 + beta.^2;
            k2    = (4 * alpha) ./ Q;

            % Numerical safety
            k2 = min(max(k2, 0), 1 - 1e-12);

            if r < 1e-6
                dBz = 0.5 * R^2 ./ (R^2 + z_loop.^2).^(1.5);
                dBr = zeros(size(z_vec));
            else
                [K, E] = ellipke(k2);
                term_common = 1 ./ (2*pi*sqrt(Q));
                denom = Q - 4*alpha;

                % Avoid divide-by-zero
                denom(abs(denom) < 1e-12) = 1e-12;

                term_z = E .* (1 - alpha.^2 - beta.^2) ./ denom + K;
                dBz = term_common .* term_z;

                term_r = E .* (1 + alpha.^2 + beta.^2) ./ denom - K;
                dBr = (z_loop ./ (2*pi*r*sqrt(Q))) .* term_r;
            end

            Bz_temp = Bz_temp + dBz;
            Br_temp = Br_temp + dBr;
        end

        Bz_avg = Bz_avg + (Bz_temp * Intensity * (2*L/N_loops));
        Br_avg = Br_avg + (Br_temp * Intensity * (2*L/N_loops));
    end

    Bz = Bz_avg / 3;
    Br = Br_avg / 3;
end