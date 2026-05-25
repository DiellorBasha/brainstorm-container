function ExportZip = bst_session_export(SubjectName, OutputDir)
% BST_SESSION_EXPORT  Export one subject to a self-contained .zip and stop.
%
% Shared finalization for the per-subject entry points: locates the subject
% in the current protocol, exports it via Brainstorm's official API, saves
% the processing report, and stops the Brainstorm server.
%
% Usage:
%   ExportZip = bst_session_export(SubjectName, OutputDir)
%
% Output file: <OutputDir>/<SubjectName>_brainstorm.zip

fprintf('\n--- Exporting subject ---\n');

% Find the subject index (skip Default Subject at index 0)
[~, iSubject] = bst_get('Subject', SubjectName);
if isempty(iSubject) || iSubject == 0
    % Fallback: grab the first non-default subject
    ProtocolSubjects = bst_get('ProtocolSubjects');
    for iSub = 1:length(ProtocolSubjects.Subject)
        if ~ProtocolSubjects.Subject(iSub).UseDefaultAnat || ...
                ~strcmpi(ProtocolSubjects.Subject(iSub).Name, bst_get('DirDefaultSubject'))
            iSubject = iSub;
            break;
        end
    end
end

if isempty(iSubject) || iSubject == 0
    error('Could not find subject %s in protocol for export', SubjectName);
end

% Export via Brainstorm's official API
iProtocol = bst_get('iProtocol');
ExportZip = fullfile(OutputDir, [SubjectName '_brainstorm.zip']);

fprintf('Exporting subject %s (index %d) to: %s\n', SubjectName, iSubject, ExportZip);
export_protocol(iProtocol, iSubject, ExportZip);

% Verify export
zipInfo = dir(ExportZip);
if isempty(zipInfo) || zipInfo.bytes == 0
    error('Export failed — zip file missing or empty: %s', ExportZip);
end
fprintf('Export complete: %s (%.1f MB)\n', ExportZip, zipInfo.bytes / 1048576);

% Save report
ReportFile = bst_report('Save');
if ~isempty(ReportFile)
    reportDest = fullfile(OutputDir, [SubjectName '_report.html']);
    copyfile(ReportFile, reportDest);
    fprintf('Report saved: %s\n', reportDest);
end

% Stop Brainstorm
brainstorm stop;
fprintf('\nBrainstorm stopped. Pipeline complete for %s.\n', SubjectName);
fprintf('Finished: %s\n', datestr(now, 'yyyy-mm-dd HH:MM:SS'));

% Close diary log
diary off;
end
