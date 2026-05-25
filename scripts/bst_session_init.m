function bst_session_init(ProtocolName, BstDbDir)
% BST_SESSION_INIT  Start headless Brainstorm and create a fresh protocol.
%
% Shared session bootstrap for the per-subject entry points. Pre-creates
% ~/.brainstorm/brainstorm.mat (bypasses the first-run wizard that hangs in
% batch mode), starts the server, and creates a clean throwaway protocol on
% BstDbDir — deleting any leftover from a prior run.
%
% Usage:
%   bst_session_init(ProtocolName, BstDbDir)

fprintf('\n--- Initializing Brainstorm ---\n');

% Ensure brainstorm setpath is called (needed for db_template)
brainstorm setpath;

% Pre-create ~/.brainstorm/brainstorm.mat to bypass first-run wizard.
% On first run, bst_startup checks for required fields:
%   iProtocol, ProtocolsListInfo, ProtocolsListSubjects,
%   ProtocolsListStudies, BrainStormDbDir (legacy camelCase)
% If missing, it launches an interactive wizard that hangs in batch mode.
bst_user_dir = fullfile(char(java.lang.System.getProperty('user.home')), '.brainstorm');
if ~exist(bst_user_dir, 'dir')
    mkdir(bst_user_dir);
end
bst_cfg_file = fullfile(bst_user_dir, 'brainstorm.mat');

% Always reset config to THIS job's DB dir — avoids stale protocol references
% from prior SLURM jobs that used a different $SLURM_TMPDIR.
iProtocol = 0;
ProtocolsListInfo     = repmat(db_template('ProtocolInfo'), 0);
ProtocolsListSubjects = repmat(db_template('ProtocolSubjects'), 0);
ProtocolsListStudies  = repmat(db_template('ProtocolStudies'), 0);
BrainStormDbDir = BstDbDir;
DbVersion = 5.03;
save(bst_cfg_file, 'iProtocol', 'ProtocolsListInfo', ...
     'ProtocolsListSubjects', 'ProtocolsListStudies', ...
     'BrainStormDbDir', 'DbVersion');
fprintf('Brainstorm config set: DB = %s\n', BstDbDir);

% Start server mode (no display required)
if ~brainstorm('status')
    brainstorm server;
end
fprintf('Brainstorm server started.\n');

% --- Create throwaway protocol ---
fprintf('\n--- Creating protocol: %s ---\n', ProtocolName);

% Delete if registered in current Brainstorm session
iExisting = bst_get('Protocol', ProtocolName);
if ~isempty(iExisting)
    gui_brainstorm('DeleteProtocol', ProtocolName);
end

% Also nuke the directory on disk if leftover from a prior run
% (happens when Brainstorm was stopped and restarted — protocol is
% no longer registered but folder persists)
protocolDir = fullfile(BstDbDir, ProtocolName);
if exist(protocolDir, 'dir')
    fprintf('Removing leftover protocol directory: %s\n', protocolDir);
    rmdir(protocolDir, 's');
end

gui_brainstorm('CreateProtocol', ProtocolName, 0, 0);
bst_report('Start');
fprintf('Protocol created: %s\n', ProtocolName);
end
