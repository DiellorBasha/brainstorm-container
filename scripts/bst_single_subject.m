function bst_single_subject(BidsDir, OutputDir, SubjectLabel, Module, varargin)
% BST_SINGLE_SUBJECT  Single-subject Brainstorm pipeline for HPC/container use.
%
% Usage:
%   bst_single_subject(BidsDir, OutputDir, SubjectLabel, Module)
%   bst_single_subject(BidsDir, OutputDir, SubjectLabel, Module, 'Key', Value, ...)
%
% Required arguments:
%   BidsDir      - Path to BIDS dataset root (must contain sub-<label>/)
%   OutputDir    - Where to write the exported .zip protocol
%   SubjectLabel - Subject label WITHOUT 'sub-' prefix (e.g., '0002')
%   Module       - Pipeline stop position: 'import', 'preprocess', 'source', 'timefreq'
%
% Optional key-value pairs:
%   'BstDir'     - Path to brainstorm3 source tree (default: auto-detect from path)
%   'BstDbDir'   - Path for throwaway protocol database (default: tempdir/brainstorm_db)
%   'NVertices'  - Cortex downsampling target (default: 15000)
%
% The Module argument is a STOP POSITION — the pipeline always starts from
% raw BIDS and runs all stages up to and including the requested module:
%
%   'import'     = import only
%   'preprocess' = import -> preprocess
%   'source'     = import -> preprocess -> source
%   'timefreq'   = import -> preprocess -> source -> timefreq
%
% This follows the same pattern as FreeSurfer's recon-all stages: always
% starts from the same input (BIDS dataset), the flag controls how far
% processing goes. No "resume from protocol" mode — each run is fully
% self-contained with a throwaway protocol on BstDbDir.
%
% Output:
%   <OutputDir>/sub-<SubjectLabel>_brainstorm.zip
%
% Examples:
%   % Full pipeline (import + preprocess + source + timefreq)
%   bst_single_subject('/data/omega', '/output', '0002', 'timefreq')
%
%   % Import only
%   bst_single_subject('/data/omega', '/output', '0002', 'import')
%
%   % Source with custom DB location (for SLURM $SLURM_TMPDIR)
%   bst_single_subject('/data/omega', '/output', '0002', 'source', ...
%       'BstDbDir', fullfile(getenv('SLURM_TMPDIR'), 'brainstorm_db'))
%
% Follows the OMEGA resting-state tutorial processing chain:
%   import     -> process_import_bids (BIDS -> Brainstorm protocol)
%   preprocess -> notch 60Hz, bandpass 0.3Hz+, SSP cardiac
%   source     -> noise cov (emptyroom), head model, dSPM
%   timefreq   -> PSD on sources with frequency bands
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
addRequired(p, 'Module', @(x) ismember(x, {'import','preprocess','source','timefreq'}));
addParameter(p, 'BstDir', '', @ischar);
addParameter(p, 'BstDbDir', '', @ischar);
% In compiled mode (mcc), all CLI arguments arrive as char.
% Relax the validator so inputParser accepts either type, then convert below.
if isdeployed
    addParameter(p, 'NVertices', 15000, @(x) isnumeric(x) || ischar(x));
else
    addParameter(p, 'NVertices', 15000, @isnumeric);
end
parse(p, BidsDir, OutputDir, SubjectLabel, Module, varargin{:});

opts = p.Results;

% Convert char → numeric for compiled-mode string arguments
if ischar(opts.NVertices)
    opts.NVertices = str2double(opts.NVertices);
    if isnan(opts.NVertices)
        error('NVertices must be a valid number, got: %s', p.Results.NVertices);
    end
end
SubjectName = ['sub-' opts.SubjectLabel];
ProtocolName = ['nsp_' SubjectName];

fprintf('\n');
fprintf('================================================================\n');
fprintf(' BST_SINGLE_SUBJECT — Per-subject Brainstorm Pipeline\n');
fprintf('================================================================\n');
fprintf(' Subject:    %s\n', SubjectName);
fprintf(' Module:     %s (stop position)\n', opts.Module);
fprintf(' BIDS dir:   %s\n', opts.BidsDir);
fprintf(' Output dir: %s\n', opts.OutputDir);
fprintf(' NVertices:  %d\n', opts.NVertices);
fprintf('================================================================\n\n');

%% ========================================================================
%% Resolve paths (expand ~ — Java IO does NOT handle tilde)
%% ========================================================================

% Expand tilde in all path arguments (Java's FileInputStream treats ~ as literal)
opts.BidsDir = expand_tilde(opts.BidsDir);
opts.OutputDir = expand_tilde(opts.OutputDir);
opts.BstDir = expand_tilde(opts.BstDir);
opts.BstDbDir = expand_tilde(opts.BstDbDir);

% Brainstorm source tree
BstDir = opts.BstDir;
if isempty(BstDir)
    % Auto-detect: check if brainstorm3 is already on the path
    if exist('brainstorm', 'file') == 2
        BstDir = fileparts(which('brainstorm'));
        fprintf('Auto-detected BstDir from path: %s\n', BstDir);
    else
        error('BstDir not specified and brainstorm3 not on MATLAB path');
    end
else
    % In compiled mode, addpath is forbidden — the toolbox is frozen in
    % the CTF archive. BstDir is only needed for templates/defaults.
    if ~isdeployed
        addpath(BstDir);
        fprintf('Added BstDir to path: %s\n', BstDir);
    else
        fprintf('Compiled mode — skipping addpath. BstDir for templates: %s\n', BstDir);
    end
end

% Brainstorm DB directory (throwaway — destroyed after export)
BstDbDir = opts.BstDbDir;
if isempty(BstDbDir)
    slurm_tmpdir = getenv('SLURM_TMPDIR');
    if ~isempty(slurm_tmpdir)
        BstDbDir = fullfile(slurm_tmpdir, 'brainstorm_db');
        fprintf('Using SLURM_TMPDIR for DB: %s\n', BstDbDir);
    else
        BstDbDir = fullfile(tempdir, 'brainstorm_db');
        fprintf('Using tempdir for DB: %s\n', BstDbDir);
    end
end

if ~exist(BstDbDir, 'dir')
    mkdir(BstDbDir);
end

if ~exist(opts.OutputDir, 'dir')
    mkdir(opts.OutputDir);
end

%% ========================================================================
%% Start logging (diary captures all command window output)
%% ========================================================================
LogFile = fullfile(opts.OutputDir, [SubjectName '_log.txt']);
diary(LogFile);
fprintf('Log file: %s\n', LogFile);
fprintf('Started: %s\n', datestr(now, 'yyyy-mm-dd HH:MM:SS'));

%% ========================================================================
%% Determine modules to run (module = stop position)
%% ========================================================================
MODULE_ORDER = {'import', 'preprocess', 'source', 'timefreq'};
target_idx = find(strcmp(MODULE_ORDER, opts.Module));
modules_to_run = MODULE_ORDER(1:target_idx);

fprintf('Pipeline: %s\n', strjoin(modules_to_run, ' -> '));

%% ========================================================================
%% Initialize Brainstorm + throwaway protocol (shared with custom pipeline)
%% ========================================================================
bst_session_init(ProtocolName, BstDbDir);

%% ========================================================================
%% Run pipeline modules
%% ========================================================================
try
    % Stage logic is shared with bst_run_custom_script via bst_pipeline_stages.
    bst_pipeline_stages(modules_to_run, opts.BidsDir, SubjectName, opts.NVertices, struct());

    fprintf('\n--- All modules completed successfully ---\n');

catch ME
    fprintf('\nERROR during pipeline: %s\n', ME.message);
    for k = 1:length(ME.stack)
        fprintf('  %s (line %d)\n', ME.stack(k).name, ME.stack(k).line);
    end
    % Save report before exit
    ReportFile = bst_report('Save');
    if ~isempty(ReportFile)
        copyfile(ReportFile, fullfile(opts.OutputDir, [SubjectName '_report_error.html']));
    end
    brainstorm stop;
    diary off;
    rethrow(ME);
end

%% ========================================================================
%% Export subject as self-contained .zip (shared with custom pipeline)
%% ========================================================================
bst_session_export(SubjectName, opts.OutputDir);

end


%% ########################################################################
%% UTILITY: expand_tilde
%% ########################################################################
function p = expand_tilde(p)
% Expand leading ~ to user home directory.
% Java's FileInputStream does NOT handle tilde — it treats '~' as a literal
% character, causing FileNotFoundException on .nii.gz reads.
if ~isempty(p) && p(1) == '~'
    home = char(java.lang.System.getProperty('user.home'));
    p = fullfile(home, p(2:end));
end
end
