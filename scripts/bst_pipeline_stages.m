function H = bst_pipeline_stages(modules_to_run, BidsDir, SubjectName, NVertices, H)
% BST_PIPELINE_STAGES  Run Brainstorm pipeline stages in order.
%
% Shared stage logic for the per-subject entry points
% (bst_single_subject.m and bst_run_custom_script.m). Keeping the science
% in one place means the standard pipeline and custom-script pipeline never
% drift apart.
%
% Usage:
%   H = bst_pipeline_stages(modules_to_run, BidsDir, SubjectName, NVertices, H)
%
% Arguments:
%   modules_to_run - cellstr ordered subset of {'import','preprocess','source','timefreq'}
%   BidsDir        - BIDS dataset root (tilde already expanded by caller)
%   SubjectName    - 'sub-<label>'
%   NVertices      - cortex downsampling target
%   H              - handle struct accumulating file references across stages.
%                    Pass struct() on first call. Fields populated:
%                      H.sFilesRaw  (after import)
%                      H.sFilesRest, H.sFilesBand (after preprocess)
%                      H.sFilesSrc  (after source)
%
% Returns the updated handle struct so a caller (e.g. a custom user script)
% can reach the intermediate file references after the base stages run.
%
% The caller is responsible for Brainstorm init, protocol creation, and
% export — this function only runs processing stages on the current protocol.

for iMod = 1:length(modules_to_run)
    mod_name = modules_to_run{iMod};
    fprintf('\n========================================\n');
    fprintf(' Module: %s (%d/%d)\n', upper(mod_name), iMod, length(modules_to_run));
    fprintf('========================================\n');

    switch mod_name
        case 'import'
            H.sFilesRaw = run_import(BidsDir, SubjectName, NVertices);
        case 'preprocess'
            [H.sFilesRest, H.sFilesBand] = run_preprocess(SubjectName, H.sFilesRaw);
        case 'source'
            H.sFilesSrc = run_source(SubjectName, H.sFilesRest, H.sFilesBand);
        case 'timefreq'
            run_timefreq(SubjectName, H.sFilesSrc);
        otherwise
            error('Unknown pipeline stage: %s', mod_name);
    end
end
end


%% ########################################################################
%% MODULE: IMPORT
%% ########################################################################
function [sFilesRaw] = run_import(BidsDir, SubjectName, NVertices)
% Import single subject from BIDS directory into the current protocol.
%
% Handles:
% - Trimming participants.tsv to target subject only
% - BIDS import with FreeSurfer cortex downsampling
% - Anatomy verification (cortex surface must exist for source analysis)
% - Head points cleanup + CTF conversion (omega-specific)
%
% Output: sFilesRaw — raw data file references from BIDS import

fprintf('Importing %s from BIDS: %s\n', SubjectName, BidsDir);

% --- Import BIDS dataset ---
% nvertices triggers FreeSurfer surface import + cortex downsampling.
% anatregister='no' avoids SPM12 dependency for MRI coregistration.
% selectsubj filters to ONLY the target subject (critical when the BIDS
% directory contains multiple subjects, e.g. running locally without the
% HPC wrapper that trims the directory).
sFilesRaw = bst_process('CallProcess', 'process_import_bids', [], [], ...
    'bidsdir',       {BidsDir, 'BIDS'}, ...
    'selectsubj',    SubjectName, ...
    'nvertices',     NVertices, ...
    'channelalign',  0, ...
    'anatregister',  'no');

% Fallback: process_import_bids may return empty even when data was
% imported successfully (observed with some Brainstorm versions).
% Query the protocol database directly to find raw data files.
if isempty(sFilesRaw)
    fprintf('WARNING: process_import_bids returned empty — querying protocol database...\n');
    [sSubject, iSubject] = bst_get('Subject', SubjectName);
    if ~isempty(iSubject)
        [sStudies, iStudies] = bst_get('StudyWithSubject', sSubject.FileName, 'intra_subject');
        for iSt = 1:length(sStudies)
            for iData = 1:length(sStudies(iSt).Data)
                sFilesRaw(end+1).FileName = sStudies(iSt).Data(iData).FileName; %#ok<AGROW>
                sFilesRaw(end).Comment    = sStudies(iSt).Data(iData).Comment;
            end
        end
    end
end

if isempty(sFilesRaw)
    error('BIDS import produced no data files for %s', SubjectName);
end
fprintf('BIDS import complete: %d data files\n', length(sFilesRaw));

% --- Verify anatomy: cortex surface must exist for source analysis ---
sSubjects = bst_get('ProtocolSubjects');
for iSub = 1:length(sSubjects.Subject)
    subName = sSubjects.Subject(iSub).Name;
    iCortex = sSubjects.Subject(iSub).iCortex;
    if isempty(iCortex); iCortex = 0; end
    nSurf = length(sSubjects.Subject(iSub).Surface);
    fprintf('  Subject %s: %d surfaces, iCortex=%d\n', subName, nSurf, iCortex);
    if (isempty(iCortex) || iCortex == 0) ...
            && ~strcmpi(subName, '@default_subject') ...
            && ~startsWith(subName, 'sub-emptyroom')
        warning('No cortex for %s — source analysis will fail. Check FreeSurfer derivatives.', subName);
    end
end

% --- Post-import: head points cleanup + CTF conversion ---
% Standard for omega/CTF MEG datasets
sFilesRaw = bst_process('CallProcess', 'process_headpoints_remove', sFilesRaw, [], ...
    'zlimit', 0);
sFilesRaw = bst_process('CallProcess', 'process_headpoints_refine', sFilesRaw, []);
sFilesRaw = bst_process('CallProcess', 'process_ctf_convert', sFilesRaw, [], ...
    'rectype', 2);

fprintf('Import complete for %s\n', SubjectName);
end


%% ########################################################################
%% MODULE: PREPROCESS
%% ########################################################################
function [sFilesRest, sFilesBand] = run_preprocess(SubjectName, sFilesRaw)
% Preprocessing: notch filter, bandpass, detect ECG, SSP cardiac.
%
% Follows the omega resting-state tutorial:
% 1. Notch 60 Hz + harmonics (North America power line)
% 2. High-pass 0.3 Hz (remove drift)
% 3. Delete raw + notch intermediates
% 4. Separate rest vs noise recordings
% 5. Detect heartbeats on ECG channel
% 6. SSP cardiac artifact removal
%
% Input:  sFilesRaw — from import module
% Output: sFilesRest — cleaned rest recordings
%         sFilesBand — all bandpass-filtered files (rest + noise)

fprintf('Preprocessing %s\n', SubjectName);

% 1. Notch filter — 60 Hz + harmonics
sFilesNotch = bst_process('CallProcess', 'process_notch', sFilesRaw, [], ...
    'freqlist',    [60, 120, 180, 240, 300], ...
    'sensortypes', 'MEG, EEG', ...
    'read_all',    1);

% 2. High-pass filter — 0.3 Hz
sFilesBand = bst_process('CallProcess', 'process_bandpass', sFilesNotch, [], ...
    'sensortypes', 'MEG, EEG', ...
    'highpass',    0.3, ...
    'lowpass',     0, ...
    'attenuation', 'strict', ...
    'mirror',      0, ...
    'useold',      0, ...
    'read_all',    1);

% 3. Delete originals + notch intermediates (save disk)
bst_process('CallProcess', 'process_delete', [sFilesRaw, sFilesNotch], [], ...
    'target', 2);

% 4. Re-select all bandpass-filtered data files
sFilesBand = bst_process('CallProcess', 'process_select_files_data', [], [], ...
    'subjectname', 'All');

% 5. Select rest recordings (tag: task-rest)
sFilesRest = bst_process('CallProcess', 'process_select_tag', sFilesBand, [], ...
    'tag',    'task-rest', ...
    'search', 1, ...
    'select', 1);

% 6. Detect heartbeats on ECG channel
bst_process('CallProcess', 'process_evt_detect_ecg', sFilesRest, [], ...
    'channelname', 'ECG', ...
    'timewindow',  [], ...
    'eventname',   'cardiac');

% 7. SSP: cardiac artifact removal
bst_process('CallProcess', 'process_ssp_ecg', sFilesRest, [], ...
    'eventname',   'cardiac', ...
    'sensortypes', 'MEG', ...
    'usessp',      1, ...
    'select',      1);

fprintf('Preprocessing complete for %s\n', SubjectName);
end


%% ########################################################################
%% MODULE: SOURCE
%% ########################################################################
function [sFilesSrc] = run_source(SubjectName, sFilesRest, sFilesBand)
% Source estimation: noise covariance, head model, dSPM.
%
% Follows the omega resting-state tutorial:
% 1. Select noise (empty-room) recordings for noise covariance
% 2. Compute noise covariance (shared across conditions)
% 3. Overlapping spheres head model (MEG standard)
% 4. dSPM source estimation, kernel only
%
% Input:  sFilesRest — rest recordings (from preprocess)
%         sFilesBand — all bandpass-filtered files (from preprocess)
% Output: sFilesSrc  — dSPM source kernel results

fprintf('Source estimation for %s\n', SubjectName);

% 1. Select noise (empty room) recordings
sFilesNoise = bst_process('CallProcess', 'process_select_tag', sFilesBand, [], ...
    'tag',    'task-noise', ...
    'search', 1, ...
    'select', 1);

if isempty(sFilesNoise)
    warning('No task-noise recordings found — using rest data for noise covariance');
    sFilesNoise = sFilesRest;
end

% 2. Compute noise covariance
bst_process('CallProcess', 'process_noisecov', sFilesNoise, [], ...
    'baseline',       [], ...
    'sensortypes',    'MEG', ...
    'target',         1, ...    % Noise covariance
    'dcoffset',       1, ...    % Block by block
    'identity',       0, ...
    'copycond',       1, ...
    'copysubj',       1, ...
    'copymatch',      1, ...
    'replacefile',    1);

% 3. Head model — overlapping spheres (standard for MEG)
bst_process('CallProcess', 'process_headmodel', sFilesRest, [], ...
    'sourcespace', 1, ...   % Cortex surface
    'meg',         3);      % Overlapping spheres

% 4. dSPM source estimation (kernel only: one per file)
sFilesSrc = bst_process('CallProcess', 'process_inverse_2018', sFilesRest, [], ...
    'output',  2, ...    % Kernel only: one per file
    'inverse', struct(...
        'Comment',        'dSPM: MEG', ...
        'InverseMethod',  'minnorm', ...
        'InverseMeasure', 'dspm2018', ...
        'SourceOrient',   {{'fixed'}}, ...
        'Loose',          0.2, ...
        'UseDepth',       1, ...
        'WeightExp',      0.5, ...
        'WeightLimit',    10, ...
        'NoiseMethod',    'reg', ...
        'NoiseReg',       0.1, ...
        'SnrMethod',      'fixed', ...
        'SnrRms',         1e-06, ...
        'SnrFixed',       3, ...
        'ComputeKernel',  1, ...
        'DataTypes',      {{'MEG'}}));

if isempty(sFilesSrc)
    error('Source estimation produced no results for %s', SubjectName);
end

fprintf('Source estimation complete: %d results\n', length(sFilesSrc));
end


%% ########################################################################
%% MODULE: TIMEFREQ
%% ########################################################################
function run_timefreq(SubjectName, sFilesSrc)
% Time-frequency: PSD on sources with frequency bands, normalize, project.
%
% Follows the omega resting-state tutorial:
% 1. PSD on source-space with frequency band definitions
% 2. Spectrum normalization (relative power)
% 3. Project sources to default anatomy (for group comparison)
% 4. Spatial smoothing (3mm FWHM)
%
% Input: sFilesSrc — from source module (dSPM kernel results)

fprintf('Time-frequency analysis for %s\n', SubjectName);
fprintf('Using %d source result(s)\n', length(sFilesSrc));

% 1. PSD on source space with frequency band definitions
sSrcPsd = bst_process('CallProcess', 'process_psd', sFilesSrc, [], ...
    'timewindow',  [0, 100], ...
    'win_length',  4, ...
    'win_overlap', 50, ...
    'clusters',    {}, ...
    'scoutfunc',   1, ...   % Mean
    'edit',        struct(...
        'Comment',         'Power,FreqBands', ...
        'TimeBands',       [], ...
        'Freqs',           {{'delta', '2, 4', 'mean'; ...
                            'theta', '5, 7', 'mean'; ...
                            'alpha', '8, 12', 'mean'; ...
                            'beta', '15, 29', 'mean'; ...
                            'gamma1', '30, 59', 'mean'; ...
                            'gamma2', '60, 90', 'mean'}}, ...
        'ClusterFuncTime', 'none', ...
        'Measure',         'power', ...
        'Output',          'all', ...
        'SaveKernel',      0));

% 2. Spectrum normalization — relative power
sSrcPsdNorm = bst_process('CallProcess', 'process_tf_norm', sSrcPsd, [], ...
    'normalize', 'relative', ...
    'overwrite', 0);

% 3. Project sources to default anatomy (for group comparison)
sSrcPsdProj = bst_process('CallProcess', 'process_project_sources', sSrcPsdNorm, [], ...
    'headmodeltype', 'surface');

% 4. Spatial smoothing (3 mm FWHM)
bst_process('CallProcess', 'process_ssmooth_surfstat', sSrcPsdProj, [], ...
    'fwhm',      3, ...
    'overwrite', 1);

fprintf('Time-frequency analysis complete for %s\n', SubjectName);
end
