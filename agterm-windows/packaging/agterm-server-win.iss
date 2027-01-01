; agterm-server-win's installer (#610), compiled by scripts/server-setup.ps1 from the release's server zip, unpacked:
;   ISCC /DAppVersion=0.50.0 /DServerVersion=0.50.0-agw /DArch=x64|arm64 /DStage=<unpacked zip> /DOutput=... [/DSign /Sagterm=...] agterm-server-win.iss
; It is a shell around the server's own commands and repeats none of their steps: "Just me" unpacks into
; %USERPROFILE%\.local\lib\agterm-server.new, where `agterm-server install` expects a release, and runs it; removal runs
; `agterm-server uninstall`. Both print each step, which this installer shows and keeps in its log. "All users" (UAC) puts
; the program in Program Files and runs `install --here` for the user who started it; other users turn it on for themselves
; from the Start menu. Only "All users" may set OpenSSH's DefaultShell, to the shared agterm-sh.exe, never to a profile's.
; Silent: /VERYSILENT /SUPPRESSMSGBOXES /NORESTART [/CURRENTUSER | /ALLUSERS] [/TASKS="autostart,trayicon[,openssh,defaultshell]"]
;         [/CHANNEL=winget|chocolatey] [/LOG=<file>]
;   without /TASKS an upgrade keeps what the user chose before, and a first install beside agterm-win does not start
; Exit codes: Inno's own, 10 when the files are in place but `agterm-server install` failed (its message is in the log),
;   and 11 when agterm-server runs but the OpenSSH Server asked for could not be installed or started.

#ifndef AppVersion
  #error pass /DAppVersion
#endif
#ifndef ServerVersion
  #error pass /DServerVersion
#endif
#ifndef Arch
  #define Arch "x64"
#endif
#if Arch == "arm64"
  #define Architectures "arm64"
#else
  #define Architectures "x64compatible"
#endif

[Setup]
; not agterm-win's AppId: the two are installed and removed on their own
AppId={{250DBF7C-C2BF-4691-A139-E1F977051D06}
AppName=agterm-server-win
AppVersion={#AppVersion}
AppVerName=agterm-server-win {#AppVersion}
AppPublisher=andriyg76
AppPublisherURL=https://agterm-win.gushuley.com
AppSupportURL=https://github.com/andriyg76/agterm-win/issues
; where `agterm-server install` takes a release from; it moves everything into .local\lib\agterm-server
; (Just me), or Program Files (All users)
DefaultDirName={code:AppDir}
UsePreviousAppDir=no
DisableDirPage=yes
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog commandline
; Just me: Inno's uninstaller lives apart from the program folder, which install moves and uninstall removes
UninstallFilesDir={code:UninstallDir}
UninstallDisplayName=agterm-server-win
UninstallDisplayIcon={code:ProgramDir}\agterm-server-tray.exe
; install stops the server and the icon itself, and leaves the sessions' zmx daemons running
CloseApplications=no
RestartApplications=no
; install puts .local\bin on the user's Path
ChangesEnvironment=yes
MinVersion=10.0.17763
ArchitecturesAllowed={#Architectures}
ArchitecturesInstallIn64BitMode={#Architectures}
OutputDir={#Output}
OutputBaseFilename=agterm-server-win-{#AppVersion}-{#Arch}-setup
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
VersionInfoProductName=agterm-server-win
VersionInfoVersion={#AppVersion}
VersionInfoProductVersion={#AppVersion}
SetupIconFile=..\Resources\agterm.ico
#ifdef Sign
SignTool=agterm
SignedUninstaller=yes
#endif

[Messages]
WelcomeLabel1=agterm-server-win {#AppVersion}
WelcomeLabel2=agterm-server keeps your terminal sessions running on this PC, so the agterm iPhone app and agterm on your other computers can reach them over ssh. It runs in the background from when you sign in.%n%nIf agterm-server is already installed, it is upgraded in place. Your sessions keep running.
ConfirmUninstall=Remove agterm-server-win?%n%nagterm-server stops and no longer starts at sign-in. Your sessions, their history and your paired phones stay, so installing it again brings them back.%n%nInstalled for all users, it also stops the agterm-server of every other user of this PC: their phones and computers lose the connection, and their sessions keep running.
StatusRunProgram=Setting up agterm-server...
PrivilegesRequiredOverrideTitle=Who will use agterm-server on this PC?
PrivilegesRequiredOverrideInstruction=Install for
PrivilegesRequiredOverrideText1=Installs into your profile. No administrator needed. Install it for all users to set up this PC's ssh server for agterm.
PrivilegesRequiredOverrideText2=Install it for all users, into Program Files, to set up this PC's ssh server for agterm, or just for you, in your profile.
PrivilegesRequiredOverrideAllUsers=&All users (needs an administrator)
PrivilegesRequiredOverrideAllUsersRecommended=&All users (recommended)
PrivilegesRequiredOverrideCurrentUser=&Just me
PrivilegesRequiredOverrideCurrentUserRecommended=&Just me (recommended)

[Tasks]
Name: "autostart"; Description: "Start agterm-server when I sign in to Windows"; GroupDescription: "Start:"
Name: "trayicon"; Description: "Show its icon in the notification area: status, stop and start, pairing a phone"; GroupDescription: "Start:"
Name: "openssh"; Description: "Install the OpenSSH Server and start it"; GroupDescription: "This PC's ssh server:"; Flags: unchecked; Check: IsAdminInstallMode and not SshdInstalled
; checked by CurPageChanged when DefaultShell names a file in someone's profile, which locks other accounts out of ssh
Name: "defaultshell"; Description: "Use agterm for every ssh login to this PC (OpenSSH's DefaultShell)"; GroupDescription: "This PC's ssh server:"; Flags: unchecked; Check: IsAdminInstallMode

[InstallDelete]
; Just me: what an earlier, interrupted install left where install takes a release from
Type: filesandordirs; Name: "{app}"; Check: not IsAdminInstallMode

[Files]
; Just me: install moves these into .local\lib\agterm-server, so Inno's uninstaller has nothing of them to delete
Source: "{#Stage}\*"; DestDir: "{app}"; Flags: recursesubdirs ignoreversion uninsneveruninstall; Check: not IsAdminInstallMode
; All users: PrepareToInstall has set aside what a running server or zmx daemon holds; a file still held at removal goes at
; the next restart
Source: "{#Stage}\*"; DestDir: "{app}"; Flags: recursesubdirs ignoreversion uninsrestartdelete; Check: IsAdminInstallMode
; All users: how removal stops the servers other users run from this copy, asking each one first
Source: "stop-others.ps1"; DestDir: "{app}"; Flags: ignoreversion uninsrestartdelete; Check: IsAdminInstallMode

[Icons]
; All users: every other user turns agterm-server on for themselves, and sees what it did
Name: "{commonprograms}\Turn on agterm-server for me"; Filename: "{cmd}"; Parameters: "/c """"{app}\agterm-server.exe"" install --here & pause"""; IconFilename: "{app}\agterm-server-tray.exe"; Check: IsAdminInstallMode

[UninstallDelete]
; All users: the whole folder, also what Inno did not put there (the channel, an update's set-aside .old files, the logs)
Type: filesandordirs; Name: "{app}"; Check: IsAdminInstallMode
Type: files; Name: "{localappdata}\agterm-server-win\install.log"
Type: files; Name: "{localappdata}\agterm-server-win\uninstall.log"

[Code]
const
  RunKey = 'Software\Microsoft\Windows\CurrentVersion\Run';
  OwnKey = 'Software\agterm-server-win';
  OpenSshKey = 'SOFTWARE\OpenSSH';
  AppKey = 'Software\Microsoft\Windows\CurrentVersion\Uninstall\{250DBF7C-C2BF-4691-A139-E1F977051D06}_is1';
  NoShell = '(none)';
  InstallFailed = 10;
  OpenSshFailed = 11;

var
  BesidePage: TOutputMsgWizardPage;
  TasksShown: Boolean;
  // a Just me copy's start at sign-in and icon, read before All users removes it (PrepareToInstall)
  JustMeFlags: String;
  Output: TArrayOfString;
  InstallCode: Integer;
  ByPackageManager: Boolean;
  OpenSshProblem: String;

// ── where things are ─────────────────────────────────────────────────────────

function Lib(): String;
begin
  Result := ExpandConstant('{%USERPROFILE}\.local\lib\agterm-server');
end;

function AppDir(Param: String): String;
begin
  if IsAdminInstallMode() then Result := ExpandConstant('{autopf}\agterm-server-win')
  else Result := Lib() + '.new';
end;

function UninstallDir(Param: String): String;
begin
  if IsAdminInstallMode() then Result := ExpandConstant('{app}') else Result := ExpandConstant('{localappdata}\agterm-server-win');
end;

// the folder the program runs from once installed
function ProgramDir(Param: String): String;
begin
  if IsAdminInstallMode() then Result := ExpandConstant('{app}') else Result := Lib();
end;

function Installed(): Boolean;
begin
  if IsAdminInstallMode() then Result := FileExists(ExpandConstant('{autopf}\agterm-server-win\agterm-server.exe'))
  else Result := FileExists(Lib() + '\agterm-server.exe');
end;

// agterm-win for this user: its installer's folder (winget's and Chocolatey's too) or Scoop's
function AgtermWinInstalled(): Boolean;
var
  Scoop: String;
begin
  Scoop := GetEnv('SCOOP');
  if Scoop = '' then Scoop := ExpandConstant('{%USERPROFILE}\scoop');
  Result := FileExists(ExpandConstant('{localappdata}\Programs\agterm\agterm.exe'))
    or FileExists(AddBackslash(Scoop) + 'apps\agterm-win\current\agterm.exe');
end;

// the copy `install --here` recorded for this user (ServerWindowsInstall.programValue), '' when none
function RecordedProgram(): String;
begin
  if not RegQueryStringValue(HKCU, OwnKey, 'Program', Result) or not FileExists(AddBackslash(Result) + 'agterm-server.exe') then Result := '';
end;

function SshdInstalled(): Boolean;
begin
  Result := FileExists(ExpandConstant('{sys}\OpenSSH\sshd.exe'));
end;

function DefaultShell(): String;
begin
  if not RegQueryStringValue(HKLM, OpenSshKey, 'DefaultShell', Result) then Result := '';
end;

// a DefaultShell in someone's profile: only its owner can run it, so every other account's ssh login drops at once
function ShellInAProfile(): Boolean;
begin
  Result := (DefaultShell() <> '') and (Pos(Lowercase(ExpandConstant('{sd}\Users\')), Lowercase(DefaultShell())) = 1);
end;

function OurShell(): String;
begin
  Result := ExpandConstant('{app}\agterm-sh.exe');
end;

// ── the user's choices ───────────────────────────────────────────────────────

// whether this user's server starts at logon now: its Run value or its own task (ServerWindowsInstall.taskName)
function HasLogonStart(): Boolean;
var
  Code, I: Integer;
  Captured: TExecOutput;
  Xml, User: String;
begin
  Result := RegValueExists(HKCU, RunKey, 'agterm-server');
  if not Result then
    Result := Exec(ExpandConstant('{sys}\schtasks.exe'),
      '/Query /TN "agterm-server-' + GetUserNameString() + '@' + GetEnv('USERDOMAIN') + '"', '', SW_HIDE, ewWaitUntilTerminated, Code)
      and (Code = 0);
  // the shared task an install before #759 registered counts when it runs as this user, as install itself reads it
  if not Result and ExecAndCaptureOutput(ExpandConstant('{sys}\schtasks.exe'), '/Query /TN "agterm-server" /XML', '', SW_HIDE,
                                         ewWaitUntilTerminated, Code, Captured) and (Code = 0) then begin
    Xml := '';
    for I := 0 to GetArrayLength(Captured.StdOut) - 1 do Xml := Xml + Captured.StdOut[I];
    Xml := Lowercase(Xml);
    User := Lowercase(GetUserNameString());
    Result := (Pos('<userid>' + User + '</userid>', Xml) > 0) or (Pos('\' + User + '</userid>', Xml) > 0);
  end;
end;

// a first install beside agterm-win leaves the server stopped: it would take the sessions from agterm (question 1 of #610)
// InstallLog is where the install command's lines are kept: All users in {app}\logs, which only administrators write
function InstallLog(): String;
begin
  if IsAdminInstallMode() then Result := ExpandConstant('{app}\logs\install.log')
  else Result := ExpandConstant('{localappdata}\agterm-server-win\install.log');
end;

function StartsByDefault(): Boolean;
begin
  if FileExists(Lib() + '\agterm-server.exe') or (RecordedProgram() <> '') then Result := HasLogonStart()
  else Result := not AgtermWinInstalled();
end;

function IconByDefault(): Boolean;
begin
  Result := (not FileExists(ProgramDir('') + '\agterm-server-tray.exe')) or RegValueExists(HKCU, RunKey, 'agterm-server-tray');
end;

// ── the two modes never overlap ──────────────────────────────────────────────

function InitializeSetup(): Boolean;
var
  Recorded, Reason: String;
begin
  Result := True;
  Recorded := RecordedProgram();
  Reason := '';
  if (Pos('\scoop\apps\', Lowercase(Recorded)) > 0) then
    Reason := 'agterm-server-win is installed with Scoop. Remove it with scoop uninstall agterm-server-win first.'
  else if not IsAdminInstallMode() and (RegKeyExists(HKLM, AppKey) or (Recorded <> '')) then
    Reason := 'agterm-server is installed for all users. Remove it from Installed apps first, or install for all users again.';
  if Reason <> '' then begin
    SuppressibleMsgBox(Reason, mbError, MB_OK, IDOK);
    Result := False;
  end;
end;

procedure InitializeWizard();
begin
  BesidePage := CreateOutputMsgPage(wpWelcome, 'agterm is installed for you',
    'Only one of them can serve your sessions.',
    'agterm and agterm-server cannot both serve your sessions: whichever starts first serves them, and the other one stops.' + #13#10#13#10 +
    'With agterm-server starting at sign-in, agterm will say so and close; your sessions are then reached through ' +
    'agterm-server, from your phone or another computer.' + #13#10#13#10 +
    'So "Start agterm-server when I sign in" is left off on the next page, and agterm keeps working as it does now. ' +
    'You can turn it on there, or later in agterm-server''s icon.');
end;

function ShouldSkipPage(PageID: Integer): Boolean;
begin
  Result := (PageID = BesidePage.ID) and (FileExists(Lib() + '\agterm-server.exe') or (RecordedProgram() <> '') or not AgtermWinInstalled());
end;

// ── pages ────────────────────────────────────────────────────────────────────

function ShellText(): String;
begin
  if DefaultShell() = '' then Result := 'Windows'' default (cmd)' else Result := DefaultShell();
end;

// NamedOnCommandLine: /TASKS lists every task it wants, so it decides them all; /MERGETASKS only those it names
function NamedOnCommandLine(Task: String): Boolean;
var
  I: Integer;
  Arg, List: String;
begin
  Result := False;
  for I := 1 to ParamCount do begin
    Arg := Lowercase(ParamStr(I));
    if Pos('/tasks=', Arg) = 1 then begin
      Result := True;
      Exit;
    end;
    if Pos('/mergetasks=', Arg) = 1 then begin
      List := ',' + Copy(Arg, Length('/mergetasks=') + 1, Length(Arg)) + ',';
      StringChangeEx(List, ' ', '', True);
      StringChangeEx(List, '"', '', True);
      StringChangeEx(List, '!', '', True);
      StringChangeEx(List, '*', '', True);
      if Pos(',' + Task + ',', List) > 0 then Result := True;
    end;
  end;
end;

// the boxes start as this PC is now, so Next on an upgrade changes nothing
procedure CurPageChanged(CurPageID: Integer);
var
  Lines: String;
  I: Integer;
  Delta: Integer;
begin
  if (CurPageID = wpSelectTasks) and not TasksShown then begin
    TasksShown := True;
    // what this user has now; a task the command line names keeps the command line's choice
    if not NamedOnCommandLine('autostart') then
      if StartsByDefault() then WizardSelectTasks('autostart') else WizardSelectTasks('!autostart');
    if not NamedOnCommandLine('trayicon') then
      if IconByDefault() then WizardSelectTasks('trayicon') else WizardSelectTasks('!trayicon');
    if IsAdminInstallMode() then begin
      // ticked while it names this shim (which leaves it as it is); a shell in a profile is offered ticked only at a first
      // install, since an update leaves the user's DefaultShell as it is unless they tick the box
      if not NamedOnCommandLine('defaultshell') then
        if (CompareText(DefaultShell(), OurShell()) = 0) or (ShellInAProfile() and not RegKeyExists(HKLM, AppKey)) then
          WizardSelectTasks('defaultshell')
        else
          WizardSelectTasks('!defaultshell');
      WizardForm.SelectTasksLabel.Caption := 'agterm as the ssh shell sets OpenSSH''s DefaultShell to agterm-sh.exe in Program Files. ' +
        'Phones need it. It changes the shell of every account''s ssh logins, and uninstalling puts back the current one: ' + ShellText() + '.';
      if ShellInAProfile() then begin
        WizardForm.SelectTasksLabel.Caption := WizardForm.SelectTasksLabel.Caption + #13#10 + 'DefaultShell now names ' + DefaultShell() +
          ', which only its owner can run, so other accounts cannot log in over ssh.';
        // the box is ticked for this reason only at a first install (an update leaves it as the user has it)
        if not RegKeyExists(HKLM, AppKey) and not NamedOnCommandLine('defaultshell') then
          WizardForm.SelectTasksLabel.Caption := WizardForm.SelectTasksLabel.Caption + ' That is why the box below is ticked.';
      end;
      // the label is two lines high by default: grow it to its text and move the task list down by as much
      Delta := WizardForm.AdjustLabelHeight(WizardForm.SelectTasksLabel);
      WizardForm.TasksList.Top := WizardForm.TasksList.Top + Delta;
      WizardForm.TasksList.Height := WizardForm.TasksList.Height - Delta;
    end;
  end;
  if CurPageID = wpFinished then begin
    Lines := '';
    for I := 0 to GetArrayLength(Output) - 1 do
      // what a phone would meet (#758), and the hooks when they are incomplete
      if (Pos('DefaultShell', Output[I]) > 0) or (Pos('agent hooks are incomplete', Output[I]) > 0) then
        Lines := Lines + #13#10#13#10 + Output[I];
    if OpenSshProblem <> '' then Lines := Lines + #13#10#13#10 + OpenSshProblem;
    if IsAdminInstallMode() then
      Lines := Lines + #13#10#13#10 + 'Other users of this PC turn it on for themselves: Start menu, Turn on agterm-server for me.';
    if (InstallCode = 0) or (InstallCode = 3) then begin
      if WizardIsTaskSelected('autostart') then begin
        WizardForm.FinishedHeadingLabel.Caption := 'agterm-server is running';
        WizardForm.FinishedLabel.Caption := 'To pair a phone, open the icon''s menu and choose Pair a phone..., or run agtermctl phone pair.' + Lines;
      end else begin
        WizardForm.FinishedHeadingLabel.Caption := 'agterm-server is installed';
        WizardForm.FinishedLabel.Caption := 'It is stopped and does not start at sign-in. Start it from its icon or with agterm-server start ' +
          'when agterm is not serving your sessions.' + Lines;
      end;
    end else begin
      WizardForm.FinishedHeadingLabel.Caption := 'agterm-server is installed, but did not start';
      if GetArrayLength(Output) > 0 then Lines := Output[GetArrayLength(Output) - 1] else Lines := 'agterm-server install exited with ' + IntToStr(InstallCode);
      WizardForm.FinishedLabel.Caption := Lines + '.' + #13#10#13#10 + 'The full output is in ' + InstallLog() +
        '. Run agterm-server start once you have fixed it.';
    end;
  end;
end;

// ── running the server's commands ────────────────────────────────────────────

procedure KeepLines(var Lines: TArrayOfString; LogFile: String; Code: Integer);
var
  I: Integer;
begin
  for I := 0 to GetArrayLength(Lines) - 1 do Log(Lines[I]);
  Log('exit ' + IntToStr(Code));
  ForceDirectories(ExtractFileDir(LogFile));
  SaveStringsToUTF8File(LogFile, Lines, False);
end;

// RunLogged runs one of the server's commands hidden, keeps its lines for the pages and the logs, and returns its exit code
function RunLogged(Exe, Params, LogFile: String; var Lines: TArrayOfString): Integer;
var
  Captured: TExecOutput;
  I, N: Integer;
begin
  Result := -1;
  SetArrayLength(Lines, 0);
  Log('running ' + Exe + ' ' + Params);
  // run from the profile, not the program's folder: the server install starts inherits the folder, which then cannot be removed
  if not ExecAndCaptureOutput(Exe, Params, ExpandConstant('{%USERPROFILE}'), SW_HIDE, ewWaitUntilTerminated, Result, Captured) then begin
    SetArrayLength(Lines, 1);
    Lines[0] := 'could not run ' + Exe + ': ' + SysErrorMessage(Result);
    Result := -1;
  end else begin
    N := GetArrayLength(Captured.StdOut);
    SetArrayLength(Lines, N + GetArrayLength(Captured.StdErr));
    for I := 0 to N - 1 do Lines[I] := Captured.StdOut[I];
    for I := 0 to GetArrayLength(Captured.StdErr) - 1 do Lines[N + I] := Captured.StdErr[I];
  end;
  KeepLines(Lines, LogFile, Result);
end;

// RunAsUser runs a command as the user who started this elevated setup (All users), whose profile its per-user steps are
// for. Its lines come back through a file in that user's own %LOCALAPPDATA%, which no other user can write or link
// elsewhere; when an administrator other than that user elevated the setup, this setup reads its own profile instead and
// finds nothing, and only the exit code comes back. The setup's own logs go under {app}\logs, which only administrators write.
function RunAsUser(Exe, Params, LogFile: String; var Lines: TArrayOfString): Integer;
var
  Shared: String;
begin
  Shared := ExpandConstant('{localappdata}\agterm-server-win\run.txt');
  DeleteFile(Shared);
  Log('running as the original user: ' + Exe + ' ' + Params);
  if not ExecAsOriginalUser(ExpandConstant('{cmd}'), '/c "(if not exist "%LOCALAPPDATA%\agterm-server-win\" mkdir "%LOCALAPPDATA%\agterm-server-win") & ' +
                            '"' + Exe + '" ' + Params + ' > "%LOCALAPPDATA%\agterm-server-win\run.txt" 2>&1"', ExtractFileDir(Exe),
                            SW_HIDE, ewWaitUntilTerminated, Result) then begin
    SetArrayLength(Lines, 1);
    Lines[0] := 'could not run ' + Exe + ': ' + SysErrorMessage(Result);
    Result := -1;
  end else if not LoadStringsFromFile(Shared, Lines) then SetArrayLength(Lines, 0);
  DeleteFile(Shared);
  KeepLines(Lines, LogFile, Result);
end;

// Chosen: a task the user saw on the tasks page, or one the command line names. A silent update skips the page and
// Inno ticks what an earlier install chose (UsePreviousTasks), which the user may have changed since: an update never
// changes a setting the user has (28 Dec), so a remembered task alone decides nothing
function Chosen(Task: String): Boolean;
begin
  Result := TasksShown or NamedOnCommandLine(Task);
end;

// InstallFlags passes the boxes the user chose; for the rest install keeps what this user has now (start at sign-in
// while a logon start is there, the icon while its Run value is), and leaves a first install beside agterm-win stopped
function InstallFlags(): String;
begin
  Result := '';
  if Chosen('autostart') then
    if WizardIsTaskSelected('autostart') then Result := ' --autostart' else Result := ' --no-autostart';
  if Chosen('trayicon') then
    if WizardIsTaskSelected('trayicon') then Result := Result + ' --icon' else Result := Result + ' --no-icon';
  Result := Result + JustMeFlags;
end;

// ── All users ────────────────────────────────────────────────────────────────

// SetAside renames what a running server, icon or zmx daemon of any user holds in Program Files, as install does in a
// profile: Windows renames a file in use but does not delete it. An earlier install's leftovers go first.
procedure SetAside(Dir: String);
var
  Found: TFindRec;
  Stamp: String;
begin
  Stamp := GetDateTimeString('yyyymmddhhnnss', #0, #0);
  if FindFirst(AddBackslash(Dir) + '*', Found) then
    try
      repeat
        if (Found.Attributes and FILE_ATTRIBUTE_DIRECTORY) = 0 then begin
          if Pos('.old-', Found.Name) > 0 then DeleteFile(AddBackslash(Dir) + Found.Name)
          else if (CompareText(ExtractFileExt(Found.Name), '.exe') = 0) or (CompareText(ExtractFileExt(Found.Name), '.dll') = 0) then
            if not DeleteFile(AddBackslash(Dir) + Found.Name) then
              RenameFile(AddBackslash(Dir) + Found.Name, AddBackslash(Dir) + Found.Name + '.old-' + Stamp);
        end;
      until not FindNext(Found);
    finally
      FindClose(Found);
    end;
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  Lines: TArrayOfString;
  Code: Integer;
begin
  Result := '';
  if not IsAdminInstallMode() then Exit;
  // the user's own Just me copy gives way to the shared one: its uninstall keeps sessions, state and phones
  if FileExists(Lib() + '\agterm-server.exe') then begin
    // its uninstall takes away what install --here would keep, so the choices not made on this run go to it as flags
    if not Chosen('autostart') then
      if HasLogonStart() then JustMeFlags := ' --autostart' else JustMeFlags := ' --no-autostart';
    if not Chosen('trayicon') then
      if RegValueExists(HKCU, RunKey, 'agterm-server-tray') then JustMeFlags := JustMeFlags + ' --icon'
      else JustMeFlags := JustMeFlags + ' --no-icon';
    Code := RunAsUser(Lib() + '\agterm-server.exe', 'uninstall', ExpandConstant('{app}\logs\just-me-uninstall.log'), Lines);
    // 3: only files in use are left, which go at the next sign-in; anything else keeps the Just me copy and its entry
    if (Code <> 0) and (Code <> 3) then begin
      Result := 'Your own copy of agterm-server (Just me) could not be removed';
      if GetArrayLength(Lines) > 0 then Result := Result + ': ' + Lines[GetArrayLength(Lines) - 1];
      Result := Result + #13#10#13#10 + 'Remove agterm-server-win from Installed apps, then run this setup again.';
      Exit;
    end;
    RegDeleteKeyIncludingSubkeys(HKCU, AppKey);
    DelTree(ExpandConstant('{localappdata}\agterm-server-win'), True, True, True);
  end;
  if DirExists(ExpandConstant('{app}')) then SetAside(ExpandConstant('{app}'));
end;

// SaveValue keeps an OpenSSH value as it was before this install first changed it, NoShell for one that was absent
procedure SaveValue(Name: String);
var
  Current: String;
begin
  if RegValueExists(HKLM, OwnKey, 'Previous' + Name) then Exit;
  if not RegQueryStringValue(HKLM, OpenSshKey, Name, Current) then Current := NoShell;
  RegWriteStringValue(HKLM, OwnKey, 'Previous' + Name, Current);
end;

procedure RestoreValue(Name: String);
var
  Previous: String;
begin
  if not RegQueryStringValue(HKLM, OwnKey, 'Previous' + Name, Previous) then Exit;
  if Previous = NoShell then RegDeleteValue(HKLM, OpenSshKey, Name)
  else RegWriteStringValue(HKLM, OpenSshKey, Name, Previous);
end;

// agterm-sh.exe takes OpenSSH's command after exactly -c (DefaultShellCommandOption), as the site's setup says
procedure SetDefaultShell();
begin
  // already this install's shim: both values stay as they are, DefaultShellCommandOption included if the user changed it
  if CompareText(DefaultShell(), OurShell()) = 0 then begin
    Log('DefaultShell already names ' + OurShell() + '; left as it is');
    Exit;
  end;
  if CompareText(DefaultShell(), OurShell()) <> 0 then begin
    RegDeleteValue(HKLM, OwnKey, 'PreviousDefaultShell');
    RegDeleteValue(HKLM, OwnKey, 'PreviousDefaultShellCommandOption');
  end;
  SaveValue('DefaultShell');
  SaveValue('DefaultShellCommandOption');
  RegWriteStringValue(HKLM, OpenSshKey, 'DefaultShell', OurShell());
  RegWriteStringValue(HKLM, OpenSshKey, 'DefaultShellCommandOption', '-c');
  Log('DefaultShell is ' + OurShell() + ' -c');
end;

// RestoreDefaultShell puts back both values as they were, while DefaultShell still names this install's shim
procedure RestoreDefaultShell();
begin
  if CompareText(DefaultShell(), OurShell()) = 0 then begin
    RestoreValue('DefaultShell');
    RestoreValue('DefaultShellCommandOption');
  end;
  RegDeleteKeyIncludingSubkeys(HKLM, OwnKey);
end;

// InstallOpenSsh adds Windows' OpenSSH Server and starts it; when it cannot, the Finished page and the exit code say so
procedure InstallOpenSsh();
var
  Code: Integer;
begin
  WizardForm.StatusLabel.Caption := 'Installing the OpenSSH Server...';
  if not Exec(ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe'),
    '-NoProfile -ExecutionPolicy Bypass -Command "$ErrorActionPreference = ''Stop''; try { ' +
    'Add-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0 | Out-Null; ' +
    'Set-Service sshd -StartupType Automatic; Start-Service sshd; if ((Get-Service sshd).Status -ne ''Running'') { exit 2 } } catch { exit 1 }"',
    '', SW_HIDE, ewWaitUntilTerminated, Code) then Code := -1;
  Log('OpenSSH Server: exit ' + IntToStr(Code));
  if Code <> 0 then
    OpenSshProblem := 'The OpenSSH Server could not be installed or started, so phones cannot reach this PC yet. ' +
      'Add it in Settings, System, Optional features, then start the OpenSSH SSH Server service.';
end;

// ── install and removal ──────────────────────────────────────────────────────

procedure CurStepChanged(CurStep: TSetupStep);
var
  Channel: String;
  Tries: Integer;
begin
  if CurStep <> ssPostInstall then Exit;
  // the update channel `agterm-server update` and the icon read (ServerUpdate.manager); Just me's install moves it along
  Channel := Lowercase(ExpandConstant('{param:CHANNEL|installer}'));
  SaveStringToFile(ExpandConstant('{app}\channel'), Channel, False);
  ByPackageManager := Channel <> 'installer';
  if IsAdminInstallMode() then begin
    if WizardIsTaskSelected('openssh') then InstallOpenSsh();
    if WizardIsTaskSelected('defaultshell') and Chosen('defaultshell') then SetDefaultShell();
  end;
  WizardForm.StatusLabel.Caption := 'Starting agterm-server...';
  if IsAdminInstallMode() then
    InstallCode := RunAsUser(ExpandConstant('{app}\agterm-server.exe'), 'install --here' + InstallFlags(),
      InstallLog(), Output)
  else
    InstallCode := RunLogged(ExpandConstant('{app}\agterm-server.exe'), 'install' + InstallFlags(),
      InstallLog(), Output);
  // Just me: install copied the release from .new into .local\lib\agterm-server, but could not remove the folder it ran from
  // (Windows lets go of the exe of a process that just ended a moment later, so it tries for up to 10 seconds)
  if not IsAdminInstallMode() and ((InstallCode = 0) or (InstallCode = 3) or (InstallCode = 4)) then begin
    Tries := 0;
    while not DelTree(ExpandConstant('{app}'), True, True, True) and DirExists(ExpandConstant('{app}')) and (Tries < 20) do begin
      Sleep(500);
      Tries := Tries + 1;
    end;
    if DirExists(ExpandConstant('{app}')) then Log('could not remove ' + ExpandConstant('{app}'));
  end;
  if (InstallCode <> 0) and (InstallCode <> 3) and not WizardSilent() and (GetArrayLength(Output) > 0) then
    MsgBox('agterm-server is installed, but did not start:' + #13#10#13#10 + Output[GetArrayLength(Output) - 1], mbError, MB_OK);
end;

function GetCustomSetupExitCode(): Integer;
begin
  // 4 is installed but not started: a package manager counts any code but 0 as a failed install, and its test machines may
  // start no server (winget-pkgs#523155)
  if (InstallCode = 4) and ByPackageManager then Log('agterm-server is installed but did not start; for a package manager that is installed');
  if (InstallCode <> 0) and (InstallCode <> 3) and not ((InstallCode = 4) and ByPackageManager) then Result := InstallFailed
  else if OpenSshProblem <> '' then Result := OpenSshFailed
  else Result := 0;
end;

// StopOthers ends the servers and icons other users run from this copy, which removing its files would not stop: an
// administrator may. stop-others.ps1 asks each server to stop (it saves first) and ends only what is left; their sessions'
// zmx daemons keep running, and Windows removes their files at the next restart.
procedure StopOthers();
var
  Code: Integer;
begin
  Exec(ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe'),
    '-NoProfile -ExecutionPolicy Bypass -File "' + ExpandConstant('{app}\stop-others.ps1') + '" -App "' + ExpandConstant('{app}') + '"',
    '', SW_HIDE, ewWaitUntilTerminated, Code);
  Log('stop-others: exit ' + IntToStr(Code));
end;

// RemoveOthersTasks deletes the logon tasks of other users that start this copy: an administrator may, and they would fail
// at every logon once the files are gone. Their Run values are in their own hives and stay, failing quietly.
procedure RemoveOthersTasks();
var
  Code: Integer;
begin
  Exec(ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe'),
    '-NoProfile -ExecutionPolicy Bypass -Command "Get-ScheduledTask -TaskName ''agterm-server-*'' -ErrorAction SilentlyContinue | ' +
    'Where-Object { $_.Actions.Execute -like ''' + ExpandConstant('{app}') + '\*'' } | Unregister-ScheduledTask -Confirm:$false"',
    '', SW_HIDE, ewWaitUntilTerminated, Code);
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  Lines: TArrayOfString;
  Code: Integer;
begin
  if CurUninstallStep <> usUninstall then Exit;
  if IsAdminInstallMode() then begin
    // this user's part, then the other users' servers and icons; everyone's sessions keep running
    if FileExists(ExpandConstant('{app}\agterm-server.exe')) then
      Code := RunLogged(ExpandConstant('{app}\agterm-server.exe'), 'uninstall --here', ExpandConstant('{tmp}\uninstall.log'), Lines);
    StopOthers();
    RemoveOthersTasks();
    RestoreDefaultShell();
    Exit;
  end;
  if not FileExists(Lib() + '\agterm-server.exe') then Exit;
  Code := RunLogged(Lib() + '\agterm-server.exe', 'uninstall', ExpandConstant('{localappdata}\agterm-server-win\uninstall.log'), Lines);
  // 3: something busy stays until the next sign-in, which uninstall's own lines name
  if (Code <> 0) and (Code <> 3) and not UninstallSilent() and (GetArrayLength(Lines) > 0) then
    MsgBox('agterm-server could not be removed completely:' + #13#10#13#10 + Lines[GetArrayLength(Lines) - 1], mbError, MB_OK);
end;
