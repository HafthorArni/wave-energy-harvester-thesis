function runs = discover_runs(cleanDir, opt)
% DISCOVER_RUNS  Find paired wave_genmon and wave_sim CSV files.
%
%   runs = discover_runs(cleanDir, opt)
%
% Walks cleanDir for files named "wave_genmon*.csv", finds the matching
% "wave_sim*.csv" by run timestamp, parses metadata from folder names
% and CSV columns, applies optional filters, and returns a sorted struct
% array.
%
% Inputs:
%   cleanDir   path to the root experiment-log folder, usually experimental_data/
%   opt        struct with optional filter fields (each one is optional):
%                 groupsToInclude        e.g. ["steady_state_resonance"]
%                 includePathContains    string array, ANY-of match
%                 excludePathContains    string array, ANY-of match
%                 loadsToInclude_Ohm     numeric, with loadTol_Ohm
%                 periodsToInclude_s     numeric, with periodTol_s
%                 amplitudesToInclude_m  numeric, with amplitudeTol_m
%                 defaultLoad_Ohm        used if no load can be parsed
%                 maxRunsPerCase         Inf to keep all
%
% Output runs struct array with fields:
%   group, caseName, genPath, simPath, relPath, runId,
%   period_s, amplitude_m, load_Ohm

    files = dir(fullfile(cleanDir, '**', 'wave_genmon*.csv'));
    runs = struct([]);

    for i = 1:numel(files)
        fullPath = string(fullfile(files(i).folder, files(i).name));
        relPath  = make_relative_path(fullPath, cleanDir);
        parts    = split(relPath, filesep);
        if numel(parts) < 1; continue; end

        run = struct();
        run.group       = parts(1);
        run.caseName    = "";
        if numel(parts) >= 2
            run.caseName = parts(2);
        end
        run.genPath     = fullPath;
        run.relPath     = relPath;
        run.simPath     = find_matching_sim(fullPath);
        run.runId       = extract_run_id(string(files(i).name));
        run.period_s    = NaN;
        run.amplitude_m = NaN;
        run.load_Ohm    = NaN;

        % Folder-name metadata
        [Af, Tf]        = parse_amp_period_from_folder(files(i).folder);
        Lf              = parse_load_from_folder(files(i).folder);
        run.amplitude_m = Af;
        run.period_s    = Tf;
        run.load_Ohm    = Lf;

        % CSV column metadata (overrides folder-name parse if present)
        try
            Tg = readtable(fullPath);
            Lcsv = median_existing(Tg, ["rload_ohm","load_ohm","external_load_ohm"]);
            Tcsv = median_existing(Tg, ["period_cmd_s","wave_period_s","sweep_period_s"]);
            Acsv = median_existing(Tg, ["amplitude_cmd_m","wave_amplitude_m","sweep_amplitude_m"]);
            if isfinite(Lcsv); run.load_Ohm    = Lcsv; end
            if isfinite(Tcsv); run.period_s    = Tcsv; end
            if isfinite(Acsv); run.amplitude_m = Acsv; end
        catch
        end
        if strlength(run.simPath) > 0
            try
                Ts = readtable(run.simPath);
                Tsim = median_existing(Ts, ["wave_period_s","sweep_period_s","period_cmd_s"]);
                Asim = median_existing(Ts, ["wave_amplitude_m","amplitude_cmd_m","sweep_amplitude_m"]);
                if isfinite(Tsim); run.period_s    = Tsim; end
                if isfinite(Asim); run.amplitude_m = Asim; end
            catch
            end
        end

        % Default-load fallback
        if ~isfinite(run.load_Ohm)
            if contains(lower(run.relPath), "open_circuit") || ...
               contains(lower(run.relPath), "oc_")
                run.load_Ohm = inf;
            elseif isfield(opt, 'defaultLoad_Ohm') && isfinite(opt.defaultLoad_Ohm)
                run.load_Ohm = opt.defaultLoad_Ohm;
            end
        end

        if include_run(run, opt)
            runs = [runs; run]; %#ok<AGROW>
        end
    end

    if isempty(runs); return; end

    % Stable sort by group / case / path
    keys = strings(numel(runs),1);
    for i = 1:numel(runs)
        keys(i) = runs(i).group + "/" + runs(i).caseName + "/" + runs(i).relPath;
    end
    [~, idx] = sort(keys);
    runs = runs(idx);

    % Limit per case if requested
    if isfield(opt,'maxRunsPerCase') && isfinite(opt.maxRunsPerCase)
        caseKey = strings(numel(runs),1);
        for i = 1:numel(runs)
            caseKey(i) = runs(i).group + "/" + runs(i).caseName;
        end
        keep = false(numel(runs),1);
        uk = unique(caseKey, 'stable');
        for k = 1:numel(uk)
            ix = find(caseKey == uk(k));
            keep(ix(1:min(numel(ix), opt.maxRunsPerCase))) = true;
        end
        runs = runs(keep);
    end
end

%% ===================== local helpers ================================

function tf = include_run(run, opt)
    tf = true;
    if isfield(opt,'groupsToInclude') && ~isempty(opt.groupsToInclude)
        tf = tf && any(lower(run.group) == lower(opt.groupsToInclude));
    end
    if isfield(opt,'includePathContains') && ~isempty(opt.includePathContains)
        tf = tf && contains_any_ci(run.relPath, opt.includePathContains);
    end
    if isfield(opt,'excludePathContains') && ~isempty(opt.excludePathContains)
        tf = tf && ~contains_any_ci(run.relPath, opt.excludePathContains);
    end
    tf = tf && matches_numeric(run, opt, 'load_Ohm',    'loadsToInclude_Ohm',    'loadTol_Ohm');
    tf = tf && matches_numeric(run, opt, 'period_s',    'periodsToInclude_s',    'periodTol_s');
    tf = tf && matches_numeric(run, opt, 'amplitude_m', 'amplitudesToInclude_m', 'amplitudeTol_m');
end

function tf = matches_numeric(run, opt, runField, allowedField, tolField)
    if ~isfield(opt, allowedField) || isempty(opt.(allowedField))
        tf = true; return;
    end
    val = run.(runField);
    if ~isfinite(val); tf = false; return; end
    tol = 0;
    if isfield(opt, tolField); tol = opt.(tolField); end
    tf = any(abs(val - opt.(allowedField)(:)) <= tol);
end

function tf = contains_any_ci(s, patterns)
    tf = false;
    s = lower(string(s));
    for i = 1:numel(patterns)
        if contains(s, lower(string(patterns(i))))
            tf = true; return;
        end
    end
end

function rel = make_relative_path(path, root)
    path = string(path);
    root = string(root);
    rel = erase(path, root);
    if startsWith(rel, filesep)
        rel = extractAfter(rel, strlength(filesep));
    end
    rel = strrep(rel, '/', filesep);
    rel = strrep(rel, '\', filesep);
end

function simPath = find_matching_sim(genPath)
    simPath = "";
    [folder, name, ~] = fileparts(char(genPath));
    ts = regexp(name, '20\d{2}-\d{2}-\d{2}T\d{2}-\d{2}-\d{2}', 'match', 'once');
    if isempty(ts); return; end
    f = dir(fullfile(folder, ['wave_sim*' ts '*.csv']));
    if ~isempty(f)
        simPath = string(fullfile(f(1).folder, f(1).name));
    end
end

function runId = extract_run_id(name)
    ts = regexp(char(name), '20\d{2}-\d{2}-\d{2}T\d{2}-\d{2}-\d{2}', ...
                'match', 'once');
    if isempty(ts)
        [~, base, ~] = fileparts(char(name));
        runId = string(base);
    else
        runId = string(ts);
    end
end

function [A, T] = parse_amp_period_from_folder(folder)
    A = NaN; T = NaN;
    folder = char(folder);
    tok = regexp(folder, '(?<A>[0-9]+\.?[0-9]*)A_(?<T>[0-9]+\.?[0-9]*)T', ...
                 'names', 'once');
    if isempty(tok)
        tok = regexp(folder, 'A(?<A>[0-9]+\.?[0-9]*)_T(?<T>[0-9]+\.?[0-9]*)', ...
                     'names', 'once');
    end
    if ~isempty(tok)
        A = str2double(tok.A);
        T = str2double(tok.T);
    end
end

function L = parse_load_from_folder(folder)
    L = NaN;
    folder = char(folder);
    toks = regexp(folder, '(?<L>[0-9]+\.?[0-9]*)ohm', 'names');
    if ~isempty(toks)
        L = str2double(toks(end).L);
    end
    if contains(lower(folder), 'open_circuit')
        L = inf;
    end
end

function val = median_existing(T, names)
    vars = string(T.Properties.VariableNames);
    val = NaN;
    for i = 1:numel(names)
        if any(vars == names(i))
            x = T.(char(names(i)));
            if iscell(x) || isstring(x) || ischar(x)
                x = str2double(string(x));
            end
            x = double(x(:));
            x = x(isfinite(x));
            if ~isempty(x)
                val = median(x, 'omitnan');
                return;
            end
        end
    end
end
