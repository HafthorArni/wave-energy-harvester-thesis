function dataDir = resolve_experimental_data_dir(startDir)
%RESOLVE_EXPERIMENTAL_DATA_DIR  Locate the repository experiment-log folder.
%
%   dataDir = resolve_experimental_data_dir(startDir)
%
% Returns the directory that holds the prototype experiment logs,
% i.e. the folder containing steady_state_resonance/, amplitude_sweep/,
% frequency_sweep/, frequency_sweep_same_amplitude/ (and the other groups).
%
% Nothing is hard-coded to a drive letter or to a particular repository
% name, so the enclosing folder can be renamed or moved anywhere. The
% search order is:
%
%   1) The THESIS_EXPERIMENTAL_DATA environment variable, if it is set and
%      points to an existing folder. Use this to put the data anywhere.
%
%   2) A folder named "experimental_data" found by walking UP the directory
%      tree from startDir. This is the layout where the experimental data
%      has been moved to the top of the thesis-materials repository and is
%      shared between chapters. Only the relative position of
%      "experimental_data" matters, so the repository folder itself may be
%      renamed or relocated.
%
% startDir is optional and defaults to the folder of the calling file.
% The first existing candidate is returned. If none is found, an error
% reports every location that was tried.

    if nargin < 1 || isempty(startDir)
        st = dbstack('-completenames');
        if numel(st) >= 2
            startDir = fileparts(st(2).file);
        else
            startDir = pwd;
        end
    end
    startDir = char(startDir);

    tried = {};

    % 1) Explicit override via environment variable.
    envVal = getenv('THESIS_EXPERIMENTAL_DATA');
    if ~isempty(envVal)
        tried{end+1} = sprintf('THESIS_EXPERIMENTAL_DATA -> %s', envVal); %#ok<AGROW>
        if exist(envVal, 'dir') == 7
            dataDir = envVal;
            return;
        end
    end

    % 2) Shared "experimental_data" folder anywhere above startDir.
    hit = search_upward(startDir, 'experimental_data');
    tried{end+1} = sprintf('upward search for experimental_data from %s', startDir); %#ok<AGROW>
    if ~isempty(hit)
        dataDir = hit;
        return;
    end

    error('resolve_experimental_data_dir:notFound', ...
        ['Could not locate the experimental data folder.\n' ...
         'Set the THESIS_EXPERIMENTAL_DATA environment variable to the folder ' ...
         'that contains steady_state_resonance/, amplitude_sweep/, frequency_sweep/ ...\n' ...
         'Tried:\n  %s'], strjoin(tried, sprintf('\n  ')));
end

function hit = search_upward(startDir, relTarget)
%SEARCH_UPWARD  Walk up from startDir; return the first existing
% <ancestor>/relTarget directory, or '' if none is found before the root.
    hit = '';
    d = startDir;
    while true
        cand = fullfile(d, relTarget);
        if exist(cand, 'dir') == 7
            hit = cand;
            return;
        end
        parent = fileparts(d);
        if isempty(parent) || strcmp(parent, d)
            return;   % reached the filesystem root
        end
        d = parent;
    end
end
