function run_04_sweep_coupled_validation_scenarios()
%SWEEP_COUPLED_VALIDATION_SCENARIOS
% Diagnostic scenario sweep for run_03_validate_coupled_model.m.
%
% This function creates temporary scenario-specific validator copies, runs
% them, and summarizes the resulting coupled_results.csv files. The source
% validator file is not edited.
%
% Purpose:
%   Compare several fixed coupled-validation parameter sets using the same
%   validation workflow. The scenarios include regression cases and the
%   cycle-resolved loss model used for the final coupled validation.
%
% Usage from the matlab/ folder:
%   addpath('model_calibration')
%   run_04_sweep_coupled_validation_scenarios
%
close all; clc;

scriptDir = fileparts(mfilename('fullpath'));
validatorPath = fullfile(scriptDir, 'run_03_validate_coupled_model.m');

if ~isfile(validatorPath)
    error('Could not find run_03_validate_coupled_model.m next to this script:\n  %s', validatorPath);
end

outRootRel = fullfile('..', '..', 'results', '00_model_calibration', '03_coupled_validation_scenario_sweep');
outRoot = fullfile(scriptDir, outRootRel);
if ~exist(outRoot, 'dir')
    mkdir(outRoot);
end

% -------------------------------------------------------------------------
% Scenario definitions
% -------------------------------------------------------------------------
% pdeModelMode = 'inherit' keeps whatever mode was saved by the EM replay
% calibration. If you want to force old full-rod behaviour and have the PDE
% exports/cache available, change DEFAULT_REGRESSION_PDE_MODE to 'full_rod'.
DEFAULT_REGRESSION_PDE_MODE = 'inherit';

scenarios = struct([]);

scenarios(end+1).name        = 'S3_regression_old_effective';
scenarios(end).description   = 'Old S3-like regression: low friction, matched fn, effective Rcoil=11.7, emScale=1.0';
scenarios(end).c_visc        = 5.5;
scenarios(end).Fc            = 0.5;
scenarios(end).vSmooth       = 0.004;
scenarios(end).targetFn      = 0.823;
scenarios(end).Rcoil         = 11.7;
scenarios(end).emScale       = 1.0;
scenarios(end).phaseOffset   = 0.0;
scenarios(end).pdeModelMode  = DEFAULT_REGRESSION_PDE_MODE;
scenarios(end).dt            = 0.002;
scenarios(end).warmupPeriods = 1.0;
scenarios(end).baseTrimFirst = 2.0;
scenarios(end).baseTrimEnd   = 0.10;

scenarios(end+1).name        = 'S4_regression_old_emcalibrated';
scenarios(end).description   = 'Old S4-like regression: S3 plus emScale=0.89';
scenarios(end).c_visc        = 5.5;
scenarios(end).Fc            = 0.5;
scenarios(end).vSmooth       = 0.004;
scenarios(end).targetFn      = 0.823;
scenarios(end).Rcoil         = 11.7;
scenarios(end).emScale       = 0.89;
scenarios(end).phaseOffset   = 0.0;
scenarios(end).pdeModelMode  = DEFAULT_REGRESSION_PDE_MODE;
scenarios(end).dt            = 0.002;
scenarios(end).warmupPeriods = 1.0;
scenarios(end).baseTrimFirst = 2.0;
scenarios(end).baseTrimEnd   = 0.10;

scenarios(end+1).name        = 'S5_decay_raw_current';
scenarios(end).description   = 'Group-level multi-amplitude decay values';
scenarios(end).c_visc        = 2.89;
scenarios(end).Fc            = 2.67;
scenarios(end).vSmooth       = 0.001;
scenarios(end).targetFn      = 0.823;
scenarios(end).Rcoil         = NaN;      % inherit from EM replay, usually 10.2
scenarios(end).emScale       = NaN;      % inherit from EM replay, usually ~0.95
scenarios(end).phaseOffset   = 0.0;
scenarios(end).pdeModelMode  = 'inherit';
scenarios(end).dt            = 0.001;
scenarios(end).warmupPeriods = 2.0;
scenarios(end).baseTrimFirst = 1.0;
scenarios(end).baseTrimEnd   = 0.10;

scenarios(end+1).name        = 'S6_decay_cycle_resolved';
scenarios(end).description   = 'Cycle-resolved loss model with measured Rcoil';
scenarios(end).c_visc        = 3.40;
scenarios(end).Fc            = 0.95;
scenarios(end).vSmooth       = 0.004;
scenarios(end).targetFn      = 0.823;
scenarios(end).Rcoil         = NaN;      % inherit from EM replay, usually 10.2
scenarios(end).emScale       = NaN;      % inherit from EM replay
scenarios(end).phaseOffset   = 0.0;
scenarios(end).pdeModelMode  = 'inherit';
scenarios(end).dt            = 0.001;
scenarios(end).warmupPeriods = 2.0;
scenarios(end).baseTrimFirst = 1.0;
scenarios(end).baseTrimEnd   = 0.10;

scenarios(end+1).name        = 'S7_decay_cycle_resolved_Rfix';
scenarios(end).description   = 'Cycle-resolved loss model with effective Rcoil=11.7';
scenarios(end).c_visc        = 3.40;
scenarios(end).Fc            = 0.95;
scenarios(end).vSmooth       = 0.004;
scenarios(end).targetFn      = 0.823;
scenarios(end).Rcoil         = 11.7;
scenarios(end).emScale       = NaN;      % inherit from EM replay
scenarios(end).phaseOffset   = 0.0;
scenarios(end).pdeModelMode  = 'inherit';
scenarios(end).dt            = 0.001;
scenarios(end).warmupPeriods = 2.0;
scenarios(end).baseTrimFirst = 1.0;
scenarios(end).baseTrimEnd   = 0.10;

fprintf('\nCOUPLED VALIDATION SCENARIO SWEEP V2\n');
fprintf('====================================\n');
fprintf('Script folder : %s\n', scriptDir);
fprintf('Validator     : %s\n', validatorPath);
fprintf('Output root   : %s\n', outRoot);
fprintf('Scenarios     : %d\n\n', numel(scenarios));

sourceText = fileread(validatorPath);
scenarioRows = table();
groupRows = table();

for i = 1:numel(scenarios)
    sc = scenarios(i);
    scenarioName = char(sc.name);
    safeName = matlab.lang.makeValidName(scenarioName);
    tmpFunc = ['validate_coupled_model_tmp_' safeName];
    tmpFile = fullfile(scriptDir, [tmpFunc '.m']);
    scenarioOutRel = fullfile(outRootRel, scenarioName);
    scenarioOutAbs = fullfile(scriptDir, scenarioOutRel);

    fprintf('\n======================================================================\n');
    fprintf('SCENARIO %d/%d: %s\n', i, numel(scenarios), scenarioName);
    fprintf('%s\n', char(sc.description));
    fprintf('======================================================================\n');

    try
        patched = make_patched_validator(sourceText, tmpFunc, scenarioOutRel, sc);
        write_text_file(tmpFile, patched);

        % Clear the generated function from memory before running it.
        clear(tmpFunc); %#ok<CLFUNC>
        feval(tmpFunc);
        clear(tmpFunc); %#ok<CLFUNC>

        resultsPath = fullfile(scenarioOutAbs, 'coupled_results.csv');
        if ~isfile(resultsPath)
            error('Scenario finished but coupled_results.csv was not found: %s', resultsPath);
        end

        T = readtable(resultsPath, 'TextType', 'string');
        [overall, byGroup] = summarize_results_table(T, sc, scenarioName);
        scenarioRows = [scenarioRows; overall]; %#ok<AGROW>
        groupRows = [groupRows; byGroup]; %#ok<AGROW>

        fprintf('\nScenario summary: median P ratio = %.3f, median qAmp ratio = %.3f, median q_R2 = %.3f\n', ...
            overall.median_P_ratio, overall.median_qAmp_ratio, overall.median_q_R2);

    catch ME
        warning('Scenario %s failed: %s', scenarioName, ME.message);
        errPath = fullfile(outRoot, [scenarioName '_ERROR.txt']);
        fid = fopen(errPath, 'w');
        if fid > 0
            fprintf(fid, 'Scenario failed: %s\n\n', scenarioName);
            fprintf(fid, '%s\n\n', getReport(ME, 'extended', 'hyperlinks', 'off'));
            fclose(fid);
        end
        scenarioRows = [scenarioRows; failed_summary_row(sc, scenarioName, ME.message)]; %#ok<AGROW>
    end
end

overallPath = fullfile(outRoot, 'scenario_overall_summary.csv');
groupPath   = fullfile(outRoot, 'scenario_group_summary.csv');
writetable(scenarioRows, overallPath);
if ~isempty(groupRows)
    writetable(groupRows, groupPath);
end

fprintf('\n======================================================================\n');
fprintf('SCENARIO SWEEP COMPLETE\n');
fprintf('Overall summary: %s\n', overallPath);
if ~isempty(groupRows)
    fprintf('Group summary  : %s\n', groupPath);
end
fprintf('======================================================================\n\n');

showVars = {'scenario','status','n_ok','median_P_ratio','median_qAmp_ratio','median_qdot_ratio','median_q_R2'};
showVars = showVars(ismember(showVars, scenarioRows.Properties.VariableNames));
disp(scenarioRows(:, showVars));

end

% =========================================================================
% Patching helpers
% =========================================================================

function txt = make_patched_validator(sourceText, tmpFunc, scenarioOutRel, sc)
    txt = sourceText;

    % Rename the function so the generated file is callable by its filename.
    txt = regex_replace_once_literal(txt, 'function\s+run_03_validate_coupled_model\s*\(\s*\)', ...
        sprintf('function %s()', tmpFunc));

    % Patch top-level options. Use literal splice replacement instead of
    % regexprep replacement strings; regexprep can corrupt backslashes and
    % percent escapes when injecting code.
    txt = regex_replace_once_literal(txt, 'opt\.outputFolder\s*=\s*[^;]+;', ...
        sprintf('opt.outputFolder              = "%s";', slash_path(scenarioOutRel)));

    txt = regex_replace_once_literal(txt, 'opt\.c_visc_Ns_per_m\s*=\s*[-+0-9.eE]+\s*;', ...
        sprintf('opt.c_visc_Ns_per_m           = %.12g;', sc.c_visc));
    txt = regex_replace_once_literal(txt, 'opt\.Fc_N\s*=\s*[-+0-9.eE]+\s*;', ...
        sprintf('opt.Fc_N                      = %.12g;', sc.Fc));
    txt = regex_replace_once_literal(txt, 'opt\.vSmooth_mps\s*=\s*[-+0-9.eE]+\s*;', ...
        sprintf('opt.vSmooth_mps               = %.12g;', sc.vSmooth));
    txt = regex_replace_once_literal(txt, 'opt\.target_fn_Hz\s*=\s*[-+0-9.eE]+\s*;', ...
        sprintf('opt.target_fn_Hz              = %.12g;', sc.targetFn));
    txt = regex_replace_once_literal(txt, 'opt\.baseFitTrimFirstCycles\s*=\s*[-+0-9.eE]+\s*;', ...
        sprintf('opt.baseFitTrimFirstCycles    = %.12g;', sc.baseTrimFirst));
    txt = regex_replace_once_literal(txt, 'opt\.baseFitTrimEndCycles\s*=\s*[-+0-9.eE]+\s*;', ...
        sprintf('opt.baseFitTrimEndCycles      = %.12g;', sc.baseTrimEnd));
    txt = regex_replace_once_literal(txt, 'opt\.dt_s\s*=\s*[-+0-9.eE]+\s*;', ...
        sprintf('opt.dt_s                      = %.12g;', sc.dt));
    txt = regex_replace_once_literal(txt, 'opt\.warmupPeriods\s*=\s*[-+0-9.eE]+\s*;', ...
        sprintf('opt.warmupPeriods             = %.12g;', sc.warmupPeriods));
    txt = regex_replace_once_literal(txt, 'opt\.coupledMagneticPhaseOffset_m\s*=\s*[-+0-9.eE]+\s*;', ...
        sprintf('opt.coupledMagneticPhaseOffset_m = %.12g;', sc.phaseOffset));

    % Insert scenario overrides after replay calibration inheritance. This is
    % where p.Rcoil_Ohm and opt.emScaleFactor must be changed, because the
    % validator overwrites them from em_replay_calibration.mat.
    marker = 'opt.emScaleFactor         = emCalib.emScaleFactor;';
    block = build_scenario_override_block(sc);
    txt = insert_after_literal_once(txt, marker, [newline block]);
end

function block = build_scenario_override_block(sc)
    pdeMode = char(sc.pdeModelMode);
    if isempty(pdeMode)
        pdeMode = 'inherit';
    end

    lines = {};
    lines{end+1} = '';
    lines{end+1} = '% --- Scenario override inserted by run_04_sweep_coupled_validation_scenarios.m ---';
    lines{end+1} = sprintf('fprintf(''Scenario override: %s\\n'');', char(sc.name));

    if isfinite(sc.Rcoil)
        lines{end+1} = sprintf('p.Rcoil_Ohm = %.12g;', sc.Rcoil);
        lines{end+1} = 'fprintf(''  override Rcoil per branch: %.4g Ohm\n'', p.Rcoil_Ohm);';
    else
        lines{end+1} = 'fprintf(''  override Rcoil per branch: inherit from replay\n'');';
    end

    if isfinite(sc.emScale)
        lines{end+1} = sprintf('opt.emScaleFactor = %.12g;', sc.emScale);
        lines{end+1} = 'fprintf(''  override emScaleFactor   : %.5f\n'', opt.emScaleFactor);';
    else
        lines{end+1} = 'fprintf(''  override emScaleFactor   : inherit from replay\n'');';
    end

    if ~strcmp(pdeMode, 'inherit')
        lines{end+1} = sprintf('opt.pdeModelMode = ''%s'';', pdeMode);
        lines{end+1} = 'fprintf(''  override PDE model mode  : %s\n'', opt.pdeModelMode);';
    else
        lines{end+1} = 'fprintf(''  override PDE model mode  : inherit from replay\n'');';
    end

    lines{end+1} = 'fprintf(''\n'');';
    lines{end+1} = '% --- End scenario override ---';
    lines{end+1} = '';

    block = strjoin(lines, newline);
end

function txt = regex_replace_once_literal(txt, pattern, replacement)
    [s, e] = regexp(txt, pattern, 'start', 'end', 'once');
    if isempty(s)
        error('Required patch pattern not found: %s', pattern);
    end
    txt = [txt(1:s-1) replacement txt(e+1:end)];
end

function txt = insert_after_literal_once(txt, marker, insertion)
    k = strfind(txt, marker);
    if isempty(k)
        error('Required literal marker not found: %s', marker);
    end
    if numel(k) > 1
        error('Literal marker was found more than once: %s', marker);
    end
    idx = k + length(marker) - 1;
    txt = [txt(1:idx) insertion txt(idx+1:end)];
end

function s = slash_path(p)
    s = strrep(char(p), '\\', '/');
end

function write_text_file(path, txt)
    fid = fopen(path, 'w');
    if fid < 0
        error('Could not write temporary validator: %s', path);
    end
    cleaner = onCleanup(@() fclose(fid)); %#ok<NASGU>
    fprintf(fid, '%s', txt);
end

% =========================================================================
% Result summarizing helpers
% =========================================================================

function [overall, byGroup] = summarize_results_table(T, sc, scenarioName)
    T = add_derived_metrics(T);
    ok = get_ok_mask(T);

    overall = make_summary_row(T(ok,:), sc, scenarioName, 'all', 'ok');

    byGroup = table();
    if any(ok) && any(strcmp(T.Properties.VariableNames, 'group'))
        groups = unique(T.group(ok), 'stable');
        for i = 1:numel(groups)
            g = groups(i);
            mask = ok & T.group == g;
            byGroup = [byGroup; make_summary_row(T(mask,:), sc, scenarioName, char(g), 'ok')]; %#ok<AGROW>
        end
    end
end

function ok = get_ok_mask(T)
    if any(strcmp(T.Properties.VariableNames, 'status'))
        ok = string(T.status) == "ok";
    else
        ok = true(height(T),1);
    end
end

function T = add_derived_metrics(T)
    T.qAmp_ratio = safe_div(get_col(T, 'qHalfPeakToPeak_pred_m'), get_col(T, 'qHalfPeakToPeak_meas_m'));
    T.qdot_ratio = safe_div(get_col(T, 'qdotRMS_pred_mps'), get_col(T, 'qdotRMS_meas_mps'));
    T.q1_ratio = safe_div(get_col(T, 'q1_pred_m'), get_col(T, 'q1_meas_m'));
end

function x = get_col(T, name)
    if any(strcmp(T.Properties.VariableNames, name))
        x = T.(name);
    else
        x = nan(height(T), 1);
    end
end

function y = safe_div(a, b)
    y = a ./ b;
    y(~isfinite(y) | abs(b) < eps) = NaN;
end

function row = make_summary_row(T, sc, scenarioName, groupName, statusText)
    row = table();
    row.scenario           = string(scenarioName);
    row.group              = string(groupName);
    row.status             = string(statusText);
    row.description        = string(sc.description);
    row.n_runs             = height(T);
    row.n_ok               = height(T);
    row.c_visc_Ns_per_m    = sc.c_visc;
    row.Fc_N               = sc.Fc;
    row.vSmooth_mps        = sc.vSmooth;
    row.target_fn_Hz       = sc.targetFn;
    row.Rcoil_override_Ohm = sc.Rcoil;
    row.emScale_override   = sc.emScale;
    row.phaseOffset_m      = sc.phaseOffset;
    row.pdeModelMode       = string(sc.pdeModelMode);

    if isempty(T)
        row.median_P_ratio       = NaN;
        row.mean_P_ratio         = NaN;
        row.median_qAmp_ratio    = NaN;
        row.median_qdot_ratio    = NaN;
        row.median_q1_ratio      = NaN;
        row.median_q_R2          = NaN;
        row.median_P_R2          = NaN;
        row.median_Pmeas_mean_W  = NaN;
        row.median_Ppred_mean_W  = NaN;
        return;
    end

    row.median_P_ratio       = median(get_col(T, 'Pmean_ratio_pred_over_meas'), 'omitnan');
    row.mean_P_ratio         = mean(get_col(T, 'Pmean_ratio_pred_over_meas'), 'omitnan');
    row.median_qAmp_ratio    = median(T.qAmp_ratio, 'omitnan');
    row.median_qdot_ratio    = median(T.qdot_ratio, 'omitnan');
    row.median_q1_ratio      = median(T.q1_ratio, 'omitnan');
    row.median_q_R2          = median(get_col(T, 'q_R2'), 'omitnan');
    row.median_P_R2          = median(get_col(T, 'P_R2'), 'omitnan');
    row.median_Pmeas_mean_W  = median(get_col(T, 'Pmeas_mean_W'), 'omitnan');
    row.median_Ppred_mean_W  = median(get_col(T, 'Ppred_mean_W'), 'omitnan');
end

function row = failed_summary_row(sc, scenarioName, errMsg)
    row = table();
    row.scenario           = string(scenarioName);
    row.group              = "all";
    row.status             = "failed";
    row.description        = string(sc.description) + " | ERROR: " + string(errMsg);
    row.n_runs             = 0;
    row.n_ok               = 0;
    row.c_visc_Ns_per_m    = sc.c_visc;
    row.Fc_N               = sc.Fc;
    row.vSmooth_mps        = sc.vSmooth;
    row.target_fn_Hz       = sc.targetFn;
    row.Rcoil_override_Ohm = sc.Rcoil;
    row.emScale_override   = sc.emScale;
    row.phaseOffset_m      = sc.phaseOffset;
    row.pdeModelMode       = string(sc.pdeModelMode);
    row.median_P_ratio       = NaN;
    row.mean_P_ratio         = NaN;
    row.median_qAmp_ratio    = NaN;
    row.median_qdot_ratio    = NaN;
    row.median_q1_ratio      = NaN;
    row.median_q_R2          = NaN;
    row.median_P_R2          = NaN;
    row.median_Pmeas_mean_W  = NaN;
    row.median_Ppred_mean_W  = NaN;
end
