function bst_run_custom_script(BidsDir, OutputDir, SubjectLabel, ScriptPath, varargin)
% BST_RUN_CUSTOM_SCRIPT  Run a user-supplied .m script on one subject.
%
% Single-subject escape hatch: runs the standard base pipeline up to a
% chosen stop position, then executes an arbitrary user MATLAB script with
% the intermediate Brainstorm file handles already in scope. Exports the
% subject as a self-contained .zip, exactly like bst_single_subject.
%
% Usage:
%   bst_run_custom_script(BidsDir, OutputDir, SubjectLabel, ScriptPath)
%   bst_run_custom_script(..., 'BaseModule', 'source', 'BstDbDir', tmp)
%
% Required arguments:
%   BidsDir      - Path to BIDS dataset root (must contain sub-<label>/)
%   OutputDir    - Where to write the exported .zip protocol
%   SubjectLabel - Subject label WITHOUT 'sub-' prefix (e.g., '0002')
%   ScriptPath   - Path to the user's .m script (run after the base pipeline)
%
% Optional key-value pairs:
%   'BaseModule' - Stop position for the base pipeline before the user script
%                  runs: 'import'|'preprocess'|'source'|'timefreq' (default 'import')
%   'BstDir'     - Path to brainstorm3 source tree (default: auto-detect from path)
%   'BstDbDir'   - Path for throwaway protocol database (default: tempdir/brainstorm_db)
%   'NVertices'  - Cortex downsampling target (default: 15000)
%
% Variables available to the user script (the documented contract):
%   SubjectName, SubLabel, BidsDir, OutputDir, ProtocolName
%   sFilesRaw   (after import), sFilesRest, sFilesBand (after preprocess),
%   sFilesSrc   (after source)
%
% Output:
%   <OutputDir>/sub-<SubjectLabel>_brainstorm.zip
%
% Author: Diellor Basha / NSP Pipeline
% Date: 2026

%% ========================================================================
%% Parse inputs
%% ========================================================================
p = inputParser;
addRequired(p, 'BidsDir', @ischar);
addRequired(p, 'OutputDir', @ischar);
addRequired(p, 'SubjectLabel', @ischar);
addRequired(p, 'ScriptPath', @ischar);
addParameter(p, 'BaseModule', 'import', @(x) ismember(x, {'import','preprocess','source','timefreq'}));
addParameter(p, 'BstDir', '', @ischar);
addParameter(p, 'BstDbDir', '', @ischar);
if isdeployed
    addParameter(p, 'NVertices', 15000, @(x) isnumeric(x) || ischar(x));
else
    addParameter(p, 'NVertices', 15000, @isnumeric);
end
parse(p, BidsDir, OutputDir, SubjectLabel, ScriptPath, varargin{:});

opts = p.Results;
if ischar(opts.NVertices)
    opts.NVertices = str2double(opts.NVertices);
    if isnan(opts.NVertices)
        error('NVertices must be a valid number, got: %s', p.Results.NVertices);
    end
end

SubLabel = opts.SubjectLabel;
SubjectName = ['sub-' SubLabel];
ProtocolName = ['nsp_' SubjectName];

fprintf('\n');
fprintf('================================================================\n');
fprintf(' BST_RUN_CUSTOM_SCRIPT — Per-subject custom pipeline\n');
fprintf('================================================================\n');
fprintf(' Subject:     %s\n', SubjectName);
fprintf(' Base module: %s (stop position before custom script)\n', opts.BaseModule);
fprintf(' Script:      %s\n', opts.ScriptPath);
fprintf(' BIDS dir:    %s\n', opts.BidsDir);
fprintf(' Output dir:  %s\n', opts.OutputDir);
fprintf('================================================================\n\n');

%% ========================================================================
%% Resolve paths (expand ~ — Java IO does NOT handle tilde)
%% ========================================================================
opts.BidsDir = expand_tilde(opts.BidsDir);
opts.OutputDir = expand_tilde(opts.OutputDir);
opts.BstDir = expand_tilde(opts.BstDir);
opts.BstDbDir = expand_tilde(opts.BstDbDir);
opts.ScriptPath = expand_tilde(opts.ScriptPath);

if ~exist(opts.ScriptPath, 'file')
    error('Custom script not found: %s', opts.ScriptPath);
end

BstDir = opts.BstDir;
if isempty(BstDir)
    if exist('brainstorm', 'file') == 2
        BstDir = fileparts(which('brainstorm'));
        fprintf('Auto-detected BstDir from path: %s\n', BstDir);
    else
        error('BstDir not specified and brainstorm3 not on MATLAB path');
    end
else
    if ~isdeployed
        addpath(BstDir);
        fprintf('Added BstDir to path: %s\n', BstDir);
    else
        fprintf('Compiled mode — skipping addpath. BstDir for templates: %s\n', BstDir);
    end
end

BstDbDir = opts.BstDbDir;
if isempty(BstDbDir)
    slurm_tmpdir = getenv('SLURM_TMPDIR');
    if ~isempty(slurm_tmpdir)
        BstDbDir = fullfile(slurm_tmpdir, 'brainstorm_db');
    else
        BstDbDir = fullfile(tempdir, 'brainstorm_db');
    end
end
if ~exist(BstDbDir, 'dir'); mkdir(BstDbDir); end
if ~exist(opts.OutputDir, 'dir'); mkdir(opts.OutputDir); end

BidsDir = opts.BidsDir;
OutputDir = opts.OutputDir;

%% ========================================================================
%% Start logging
%% ========================================================================
LogFile = fullfile(opts.OutputDir, [SubjectName '_log.txt']);
diary(LogFile);
fprintf('Log file: %s\n', LogFile);
fprintf('Started: %s\n', datestr(now, 'yyyy-mm-dd HH:MM:SS'));

%% ========================================================================
%% Initialize Brainstorm + throwaway protocol
%% ========================================================================
bst_session_init(ProtocolName, BstDbDir);

%% ========================================================================
%% Run base stages, then the user script (handles in scope)
%% ========================================================================
MODULE_ORDER = {'import', 'preprocess', 'source', 'timefreq'};
target_idx = find(strcmp(MODULE_ORDER, opts.BaseModule));
modules_to_run = MODULE_ORDER(1:target_idx);
fprintf('Base pipeline: %s\n', strjoin(modules_to_run, ' -> '));

try
    H = bst_pipeline_stages(modules_to_run, opts.BidsDir, SubjectName, opts.NVertices, struct());

    % Expose intermediate handles to the user script's workspace.
    if isfield(H, 'sFilesRaw');  sFilesRaw  = H.sFilesRaw;  end %#ok<NASGU>
    if isfield(H, 'sFilesRest'); sFilesRest = H.sFilesRest; end %#ok<NASGU>
    if isfield(H, 'sFilesBand'); sFilesBand = H.sFilesBand; end %#ok<NASGU>
    if isfield(H, 'sFilesSrc');  sFilesSrc  = H.sFilesSrc;  end %#ok<NASGU>

    fprintf('\n========================================\n');
    fprintf(' Custom script: %s\n', opts.ScriptPath);
    fprintf('========================================\n');
    run(opts.ScriptPath);

    fprintf('\n--- Custom script completed successfully ---\n');

catch ME
    fprintf('\nERROR during custom pipeline: %s\n', ME.message);
    for k = 1:length(ME.stack)
        fprintf('  %s (line %d)\n', ME.stack(k).name, ME.stack(k).line);
    end
    ReportFile = bst_report('Save');
    if ~isempty(ReportFile)
        copyfile(ReportFile, fullfile(opts.OutputDir, [SubjectName '_report_error.html']));
    end
    brainstorm stop;
    diary off;
    rethrow(ME);
end

%% ========================================================================
%% Export subject as self-contained .zip
%% ========================================================================
bst_session_export(SubjectName, opts.OutputDir);

end


%% ########################################################################
%% UTILITY: expand_tilde
%% ########################################################################
function p = expand_tilde(p)
% Expand leading ~ to user home directory (Java IO treats ~ as literal).
if ~isempty(p) && p(1) == '~'
    home = char(java.lang.System.getProperty('user.home'));
    p = fullfile(home, p(2:end));
end
end
