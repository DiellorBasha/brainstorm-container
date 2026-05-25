function bst_group_analysis(ZipDir, ProtocolName, varargin)
% BST_GROUP_ANALYSIS  Group-level analysis across per-subject exports.
%
% Builds a group protocol from per-subject .zip exports (same inputs as
% bst_aggregate_subjects), then computes a grand average across subjects of
% the time-frequency power maps and exports the group protocol.
%
% Usage:
%   bst_group_analysis(ZipDir, ProtocolName)
%   bst_group_analysis(ZipDir, ProtocolName, 'OutputZip', '/out/group.zip')
%
% Required arguments:
%   ZipDir       - Directory containing per-subject *_brainstorm.zip exports
%                  (from the per-subject bst-timefreq stage)
%   ProtocolName - Name for the group protocol to create
%
% Optional key-value pairs:
%   'BstDir'     - Path to brainstorm3 source tree (default: auto-detect)
%   'BstDbDir'   - Path for protocol database (default: $SLURM_TMPDIR/brainstorm_db)
%   'OutputZip'  - If set, export the group protocol to this .zip path
%
% This is the modern, container-based replacement for the legacy
% `bst-group-timefreq` pipeline. Unlike the per-subject entry points it runs
% as a single (non-array) job after the per-subject stage has populated
% staging. The averaging step is intentionally a sensible default — tune the
% process_average call below for your study design.
%
% Author: Diellor Basha / NSP Pipeline
% Date: 2026

%% ===== Parse inputs =====
p = inputParser;
addRequired(p, 'ZipDir', @ischar);
addRequired(p, 'ProtocolName', @ischar);
addParameter(p, 'BstDir', '', @ischar);
addParameter(p, 'BstDbDir', '', @ischar);
addParameter(p, 'OutputZip', '', @ischar);
parse(p, ZipDir, ProtocolName, varargin{:});
opts = p.Results;

ZipDir = expand_tilde(ZipDir);
if ~isempty(opts.BstDir);   opts.BstDir   = expand_tilde(opts.BstDir);   end
if ~isempty(opts.BstDbDir); opts.BstDbDir = expand_tilde(opts.BstDbDir); end
if ~isempty(opts.OutputZip); opts.OutputZip = expand_tilde(opts.OutputZip); end

fprintf('\n');
fprintf('================================================================\n');
fprintf(' BST_GROUP_ANALYSIS — Group-level time-frequency average\n');
fprintf('================================================================\n');
fprintf(' Zip dir:   %s\n', ZipDir);
fprintf(' Protocol:  %s\n', ProtocolName);
fprintf('================================================================\n\n');

%% ===== Resolve Brainstorm paths =====
if ~isempty(opts.BstDir)
    if ~isdeployed
        addpath(opts.BstDir);
    else
        fprintf('Compiled mode — skipping addpath. BstDir: %s\n', opts.BstDir);
    end
elseif exist('brainstorm', 'file') ~= 2
    error('Brainstorm not on path. Provide ''BstDir'' argument.');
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

%% ===== Find per-subject .zip files =====
zipFiles = dir(fullfile(ZipDir, '**', '*_brainstorm.zip'));
if isempty(zipFiles)
    error('No per-subject .zip files found in: %s', ZipDir);
end
fprintf('Found %d subject .zip files in %s\n', length(zipFiles), ZipDir);

%% ===== Initialize Brainstorm + group protocol (shared bootstrap) =====
bst_session_init(ProtocolName, BstDbDir);

%% ===== Import each subject into the group protocol =====
fprintf('\n=== Importing %d subjects ===\n', length(zipFiles));
nSuccess = 0;
nFailed = 0;
for i = 1:length(zipFiles)
    zipPath = fullfile(zipFiles(i).folder, zipFiles(i).name);
    fprintf('\n--- [%d/%d] Importing: %s ---\n', i, length(zipFiles), zipFiles(i).name);
    try
        import_subject(zipPath);
        nSuccess = nSuccess + 1;
        fprintf('  OK\n');
    catch e
        nFailed = nFailed + 1;
        fprintf('  FAILED: %s\n', e.message);
    end
end
fprintf('\n=== Import complete: %d success, %d failed ===\n', nSuccess, nFailed);
if nSuccess == 0
    error('No subjects imported — cannot run group analysis');
end

%% ===== Group average across subjects =====
% Select all time-frequency results across the imported subjects, then
% compute a grand average (one average per frequency band). avgtype=1
% ("Everything") averages across all selected files into the inter-subject
% analysis folder. Adjust avgtype/scope for your study design.
fprintf('\n=== Computing group average of time-frequency maps ===\n');

sTimefreq = bst_process('CallProcess', 'process_select_files_timefreq', [], [], ...
    'subjectname', 'All');

if isempty(sTimefreq)
    error('No time-frequency files found in group protocol — did the per-subject stage run bst-timefreq?');
end
fprintf('Averaging %d time-frequency files...\n', length(sTimefreq));

sAvg = bst_process('CallProcess', 'process_average', sTimefreq, [], ...
    'avgtype',   1, ...    % Everything (grand average across subjects)
    'avg_func',  1, ...    % Arithmetic mean
    'weighted',  0, ...
    'matchrows', 1, ...
    'iszerobad', 1);

if isempty(sAvg)
    error('Group average produced no output');
end
fprintf('Group average complete: %d result(s)\n', length(sAvg));

%% ===== Optional: export group protocol =====
if ~isempty(opts.OutputZip)
    fprintf('\n=== Exporting group protocol to: %s ===\n', opts.OutputZip);
    iProtocol = bst_get('iProtocol');
    export_protocol(iProtocol, [], opts.OutputZip);
    zipInfo = dir(opts.OutputZip);
    if isempty(zipInfo) || zipInfo.bytes == 0
        error('Group export failed — zip missing or empty: %s', opts.OutputZip);
    end
    fprintf('Export complete: %s (%.1f MB)\n', opts.OutputZip, zipInfo.bytes / 1048576);
end

%% ===== Cleanup =====
brainstorm stop;
fprintf('\nGroup analysis done.\n');
end


%% ===== HELPER: Expand tilde =====
function p = expand_tilde(p)
if ~isempty(p) && p(1) == '~'
    home = char(java.lang.System.getProperty('user.home'));
    p = fullfile(home, p(2:end));
end
end
