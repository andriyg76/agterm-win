; agterm-win's per-user installer, compiled by scripts/release.ps1 from a stage.ps1 folder:
;   ISCC /DAppVersion=0.44.2 /DAgtermVersion=0.44.1 /DArch=x64|arm64 /DStage=... /DOutput=... /DZmxRev=... [/DSign /Sagterm=...] agterm.iss
; Silent install for winget and the Store: /VERYSILENT /SUPPRESSMSGBOXES /NORESTART
; /CHANNEL=winget|choco names the install channel Check for Updates follows; without it the channel is github
; /TASKS=icon<color> (iconemerald, iconblue, iconterracotta, iconred, iconcrimson, iconnavy, iconocean, iconlime) picks the app icon; without it the icon is indigo
; sshlinks and defaultterminal start ticked only while agterm holds that registration now, whatever an earlier install
; chose (Wanted); /TASKS or /MERGETASKS naming one decides it instead

#ifndef AppVersion
  #error pass /DAppVersion
#endif
#ifndef AgtermVersion
  #error pass /DAgtermVersion
#endif
#ifndef Arch
  #define Arch "x64"
#endif
; x64compatible also admits arm64 Windows 11, which emulates x64; the arm64 installer is native there
#if Arch == "arm64"
  #define Architectures "arm64"
#else
  #define Architectures "x64compatible"
#endif

[Setup]
AppId={{33086B3F-821D-4FAF-9EC9-F6490E82190B}
AppName=agterm
AppVersion={#AppVersion}
AppVerName=agterm-win {#AppVersion} (agterm {#AgtermVersion})
AppPublisher=andriyg76
AppPublisherURL=https://agterm-win.gushuley.com
AppSupportURL=https://github.com/andriyg76/agterm-win/issues
DefaultDirName={autopf}\agterm
PrivilegesRequired=lowest
DisableDirPage=yes
DisableProgramGroupPage=yes
; ConPTY
MinVersion=10.0.17763
ArchitecturesAllowed={#Architectures}
ArchitecturesInstallIn64BitMode={#Architectures}
OutputDir={#Output}
OutputBaseFilename=agterm-win-{#AppVersion}-{#Arch}-setup
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
VersionInfoProductName=agterm
VersionInfoVersion={#AppVersion}
VersionInfoProductVersion={#AppVersion}
SetupIconFile=..\Resources\agterm.ico
UninstallDisplayIcon={app}\agterm.exe
; windows close for the upgrade; the zmx daemons behind their sessions are not in the filter and keep running
CloseApplications=yes
CloseApplicationsFilter=agterm.exe,agterm-win.exe
RestartApplications=no
; agtermctl is on the user PATH, so open shells hear about it
ChangesEnvironment=yes
#ifdef Sign
SignTool=agterm
SignedUninstaller=yes
#endif

[InstallDelete]
; the terminal's exe before #630; the shortcuts below are rewritten to agterm.exe, a taskbar pin to it is not
Type: files; Name: "{app}\agterm-win.exe"
; the ssh shim's name before #630: an old copy left here would keep running an outdated shim for an sshd DefaultShell
; that still names it, so it goes, and the notice bar says how to repoint DefaultShell
Type: files; Name: "{app}\agterm-ssh.exe"

[Files]
Source: "{#Stage}\*"; DestDir: "{app}"; Excludes: "\zmx"; Flags: recursesubdirs ignoreversion
; a running daemon holds its zmx.exe open, so a revision's folder is written once and never replaced
Source: "{#Stage}\zmx\{#ZmxRev}\*"; DestDir: "{app}\zmx\{#ZmxRev}"; Flags: onlyifdoesntexist
Source: "{#Stage}\zmx\current"; DestDir: "{app}\zmx"; Flags: ignoreversion

[Tasks]
; IconIndex and the icon file follow AppIconColor's order, the exe's icon groups from 1 (make-icon.py)
Name: "iconindigo"; Description: "Indigo"; GroupDescription: "App icon:"; Flags: exclusive
Name: "iconemerald"; Description: "Emerald"; GroupDescription: "App icon:"; Flags: exclusive unchecked
Name: "iconblue"; Description: "Blue (original)"; GroupDescription: "App icon:"; Flags: exclusive unchecked
Name: "iconterracotta"; Description: "Terracotta (Ubuntu)"; GroupDescription: "App icon:"; Flags: exclusive unchecked
Name: "iconred"; Description: "Red (Red Hat)"; GroupDescription: "App icon:"; Flags: exclusive unchecked
Name: "iconcrimson"; Description: "Crimson (Debian)"; GroupDescription: "App icon:"; Flags: exclusive unchecked
Name: "iconnavy"; Description: "Navy (Fedora)"; GroupDescription: "App icon:"; Flags: exclusive unchecked
Name: "iconocean"; Description: "Ocean (Alpine)"; GroupDescription: "App icon:"; Flags: exclusive unchecked
Name: "iconlime"; Description: "Lime (Linux Mint)"; GroupDescription: "App icon:"; Flags: exclusive unchecked
; the same keys Settings > SSH writes (SshLinkHandler.swift, #909); the ssh scheme's own key only while no other app holds it
Name: "sshlinks"; Description: "Open ssh:// links in agterm"; GroupDescription: "System:"; Flags: unchecked
; agterm as Windows' default terminal (#908): written in [Code], since it keeps the choice it replaces
Name: "defaultterminal"; Description: "Open console programs in agterm (Windows' default terminal)"; GroupDescription: "System:"; Flags: unchecked

[Registry]
Root: HKCU; Subkey: "Software\Classes\agterm.ssh"; ValueType: string; ValueData: "agterm ssh link"; Flags: uninsdeletekey; Check: Wanted('sshlinks')
Root: HKCU; Subkey: "Software\Classes\agterm.ssh"; ValueType: string; ValueName: "URL Protocol"; ValueData: ""; Check: Wanted('sshlinks')
Root: HKCU; Subkey: "Software\Classes\agterm.ssh\DefaultIcon"; ValueType: string; ValueData: """{app}\agterm.exe"",0"; Check: Wanted('sshlinks')
Root: HKCU; Subkey: "Software\Classes\agterm.ssh\shell\open\command"; ValueType: string; ValueData: """{app}\agterm.exe"" --url ""%1"""; Check: Wanted('sshlinks')
Root: HKCU; Subkey: "Software\agterm\Capabilities"; ValueType: string; ValueName: "ApplicationName"; ValueData: "agterm"; Flags: uninsdeletekey; Check: Wanted('sshlinks')
Root: HKCU; Subkey: "Software\agterm\Capabilities"; ValueType: string; ValueName: "ApplicationDescription"; ValueData: "A simply good terminal with a full control API."; Check: Wanted('sshlinks')
Root: HKCU; Subkey: "Software\agterm\Capabilities\URLAssociations"; ValueType: string; ValueName: "ssh"; ValueData: "agterm.ssh"; Check: Wanted('sshlinks')
Root: HKCU; Subkey: "Software\RegisteredApplications"; ValueType: string; ValueName: "agterm"; ValueData: "Software\agterm\Capabilities"; Flags: uninsdeletevalue; Check: Wanted('sshlinks')
Root: HKCU; Subkey: "Software\Classes\ssh"; ValueType: string; ValueData: "URL:ssh"; Check: Wanted('sshlinks') and SshSchemeFree
Root: HKCU; Subkey: "Software\Classes\ssh"; ValueType: string; ValueName: "URL Protocol"; ValueData: ""; Check: Wanted('sshlinks') and SshSchemeFree
Root: HKCU; Subkey: "Software\Classes\ssh\DefaultIcon"; ValueType: string; ValueData: """{app}\agterm.exe"",0"; Check: Wanted('sshlinks') and SshSchemeFree
Root: HKCU; Subkey: "Software\Classes\ssh\shell\open\command"; ValueType: string; ValueData: """{app}\agterm.exe"" --url ""%1"""; Check: Wanted('sshlinks') and SshSchemeFree
; an uninstall takes away what Settings > SSH and System registered, without the task
Root: HKCU; Subkey: "Software\Classes\agterm.ssh"; ValueType: none; Flags: uninsdeletekey dontcreatekey
Root: HKCU; Subkey: "Software\agterm\Capabilities"; ValueType: none; Flags: uninsdeletekey dontcreatekey
Root: HKCU; Subkey: "Software\RegisteredApplications"; ValueType: none; ValueName: "agterm"; Flags: uninsdeletevalue dontcreatekey

[Icons]
; the AppUserModelID agterm-win sets on itself, so a pinned shortcut and the running window are one taskbar button
Name: "{autoprograms}\agterm"; Filename: "{app}\agterm.exe"; AppUserModelID: "andriyg76.agterm-win"; IconIndex: 0; Tasks: iconindigo
Name: "{autoprograms}\agterm"; Filename: "{app}\agterm.exe"; AppUserModelID: "andriyg76.agterm-win"; IconIndex: 1; Tasks: iconemerald
Name: "{autoprograms}\agterm"; Filename: "{app}\agterm.exe"; AppUserModelID: "andriyg76.agterm-win"; IconIndex: 2; Tasks: iconblue
Name: "{autoprograms}\agterm"; Filename: "{app}\agterm.exe"; AppUserModelID: "andriyg76.agterm-win"; IconIndex: 3; Tasks: iconterracotta
Name: "{autoprograms}\agterm"; Filename: "{app}\agterm.exe"; AppUserModelID: "andriyg76.agterm-win"; IconIndex: 4; Tasks: iconred
Name: "{autoprograms}\agterm"; Filename: "{app}\agterm.exe"; AppUserModelID: "andriyg76.agterm-win"; IconIndex: 5; Tasks: iconcrimson
Name: "{autoprograms}\agterm"; Filename: "{app}\agterm.exe"; AppUserModelID: "andriyg76.agterm-win"; IconIndex: 6; Tasks: iconnavy
Name: "{autoprograms}\agterm"; Filename: "{app}\agterm.exe"; AppUserModelID: "andriyg76.agterm-win"; IconIndex: 7; Tasks: iconocean
Name: "{autoprograms}\agterm"; Filename: "{app}\agterm.exe"; AppUserModelID: "andriyg76.agterm-win"; IconIndex: 8; Tasks: iconlime

[Run]
Filename: "{app}\agterm.exe"; Description: "Launch agterm"; Flags: nowait postinstall skipifsilent

[UninstallDelete]
Type: filesandordirs; Name: "{app}\zmx"
Type: files; Name: "{app}\channel"
Type: files; Name: "{app}\icon"

[Code]
// {app} goes on the user PATH so agtermctl runs from any shell, not only agterm's own sessions
function PathHas(Path, Dir: String): Boolean;
begin
  Result := Pos(';' + Uppercase(Dir) + ';', ';' + Uppercase(Path) + ';') > 0;
end;

procedure AddToUserPath(Dir: String);
var
  Path: String;
begin
  if not RegQueryStringValue(HKCU, 'Environment', 'Path', Path) then Path := '';
  if PathHas(Path, Dir) then Exit;
  if (Path <> '') and (Path[Length(Path)] <> ';') then Path := Path + ';';
  RegWriteExpandStringValue(HKCU, 'Environment', 'Path', Path + Dir);
end;

procedure RemoveFromUserPath(Dir: String);
var
  Path: String;
begin
  if not RegQueryStringValue(HKCU, 'Environment', 'Path', Path) or not PathHas(Path, Dir) then Exit;
  Path := ';' + Path + ';';
  StringChangeEx(Path, ';' + Dir + ';', ';', True);
  RegWriteExpandStringValue(HKCU, 'Environment', 'Path', Copy(Path, 2, Length(Path) - 2));
end;

// agterm as Windows' default terminal (#908): the keys DefaultTerminal.swift writes, with the choice it replaces kept
const
  AgtermClsid = '{5C270304-1889-451F-BBC7-67FB692348ED}';
  OpenConsoleClsid = '{2EACA947-7F5F-4CFA-BA87-8F7FBEEFBE69}';
  ProxyClsid = '{3171DE52-6EFA-4AEF-8A9F-D02BD67E7A4F}';
  WindowsDecides = '{00000000-0000-0000-0000-000000000000}';
  Startup = 'Console\%%Startup';
  Saved = 'Software\agterm\DefaultTerminal';
  ChoiceFormat = '2';

function ValueOr(Key, Name, Default: String): String;
begin
  if not RegQueryStringValue(HKCU, Key, Name, Result) then Result := Default;
end;

// SharedKeys are the keys OpenConsole's chain shares with other terminals, and SharedData what agterm writes there
procedure SharedKeys(var Keys, Data: TArrayOfString);
var
  App: String;
  I: Integer;
begin
  App := ExpandConstant('{app}');
  SetArrayLength(Keys, 7);
  SetArrayLength(Data, 7);
  Keys[0] := 'Software\Classes\CLSID\' + OpenConsoleClsid + '\LocalServer32';
  Data[0] := '"' + App + '\OpenConsole.exe"';
  Keys[1] := 'Software\Classes\CLSID\' + ProxyClsid + '\InprocServer32';
  Data[1] := App + '\OpenConsoleProxy.dll';
  Keys[2] := '{59D55CCE-FC8A-48B4-ACE8-0A9286C6557F}';
  Keys[3] := '{AA6B364F-4A50-4176-9002-0AE755E7B5EF}';
  Keys[4] := '{6F23DA90-15C5-4203-9DB0-64E73F1B1B00}';
  Keys[5] := '{E686C757-9A35-4A1C-B3CE-0BCC8B5C69F4}';
  Keys[6] := '{746E6BC0-AB05-4E38-AB14-71E86763141F}';
  for I := 2 to 6 do begin
    Keys[I] := 'Software\Classes\Interface\' + Keys[I] + '\ProxyStubClsid32';
    Data[I] := ProxyClsid;
  end;
end;

// ParentKey is a key's path without its last part
function ParentKey(Key: String): String;
var
  I: Integer;
begin
  Result := Key;
  for I := Length(Key) downto 1 do
    if Key[I] = '\' then begin
      Result := Copy(Key, 1, I - 1);
      Exit;
    end;
end;

procedure RegisterDefaultTerminal();
var
  Keys, Data: TArrayOfString;
  Held: String;
  I: Integer;
begin
  SharedKeys(Keys, Data);
  // the first registration keeps every shared key another terminal holds
  if not RegValueExists(HKCU, Saved, 'DelegationTerminal') then
    for I := 0 to GetArrayLength(Keys) - 1 do
      if RegQueryStringValue(HKCU, Keys[I], '', Held) then
        RegWriteStringValue(HKCU, Saved + '\Displaced', Keys[I], Held);
  // the choice agterm replaces now, which a user may have changed in Windows since an earlier registration
  // each value on its own, an absent one kept as '' (TerminalChoice's format 2), so uninstall leaves them as they were
  if CompareText(ValueOr(Startup, 'DelegationTerminal', ''), AgtermClsid) <> 0 then begin
    RegWriteStringValue(HKCU, Saved, 'DelegationConsole', ValueOr(Startup, 'DelegationConsole', ''));
    RegWriteStringValue(HKCU, Saved, 'DelegationTerminal', ValueOr(Startup, 'DelegationTerminal', ''));
    RegWriteStringValue(HKCU, Saved, 'Format', ChoiceFormat);
  end;
  RegWriteStringValue(HKCU, 'Software\Classes\CLSID\' + AgtermClsid, '', 'agterm default terminal');
  RegWriteStringValue(HKCU, 'Software\Classes\CLSID\' + AgtermClsid + '\LocalServer32', '', '"' + ExpandConstant('{app}') + '\agterm.exe"');
  RegWriteStringValue(HKCU, 'Software\Classes\CLSID\' + ProxyClsid + '\InprocServer32', 'ThreadingModel', 'Both');
  for I := 0 to GetArrayLength(Keys) - 1 do
    RegWriteStringValue(HKCU, Keys[I], '', Data[I]);
  RegWriteStringValue(HKCU, Startup, 'DelegationConsole', OpenConsoleClsid);
  RegWriteStringValue(HKCU, Startup, 'DelegationTerminal', AgtermClsid);
end;

// RestoreChoice gives back one kept value of the choice, deleting it when it was absent; an earlier build kept an absent
// value as WindowsDecides and wrote no Format, so such a zero is deleted too (the same to Windows), as in TerminalChoice
procedure RestoreChoice(Name: String);
var
  Value: String;
begin
  Value := ValueOr(Saved, Name, '');
  if (Value = '') or ((ValueOr(Saved, 'Format', '') <> ChoiceFormat) and (CompareText(Value, WindowsDecides) = 0)) then
    RegDeleteValue(HKCU, Startup, Name)
  else
    RegWriteStringValue(HKCU, Startup, Name, Value);
end;

// UnregisterDefaultTerminal gives the choice back and puts back the shared keys agterm displaced, removing those it
// wrote that still point into {app}
procedure UnregisterDefaultTerminal();
var
  Keys, Data: TArrayOfString;
  Value: String;
  I: Integer;
begin
  // nothing to undo when agterm never registered: shared keys with agterm's values may be another terminal's
  if not RegValueExists(HKCU, Saved, 'DelegationTerminal') then begin
    RegDeleteKeyIncludingSubkeys(HKCU, 'Software\Classes\CLSID\' + AgtermClsid);
    // only the mark of the banner a refused hand-over showed can be there (#928)
    RegDeleteKeyIncludingSubkeys(HKCU, Saved);
    Exit;
  end;
  SharedKeys(Keys, Data);
  // a terminal the user picked since stays theirs
  if CompareText(ValueOr(Startup, 'DelegationTerminal', ''), AgtermClsid) = 0 then begin
    RestoreChoice('DelegationConsole');
    RestoreChoice('DelegationTerminal');
  end;
  for I := 0 to GetArrayLength(Keys) - 1 do
    if RegQueryStringValue(HKCU, Keys[I], '', Value) and (CompareText(Value, Data[I]) = 0) then begin
      if RegQueryStringValue(HKCU, Saved + '\Displaced', Keys[I], Value) then
        RegWriteStringValue(HKCU, Keys[I], '', Value)
      else begin
        // only the subkey agterm wrote; the class or interface above it goes only when nothing else is left there
        RegDeleteKeyIncludingSubkeys(HKCU, Keys[I]);
        RegDeleteKeyIfEmpty(HKCU, ParentKey(Keys[I]));
      end;
    end;
  RegDeleteKeyIncludingSubkeys(HKCU, Saved);
  RegDeleteKeyIncludingSubkeys(HKCU, 'Software\Classes\CLSID\' + AgtermClsid);
end;

// HeldSsh and HeldTerminal say whether agterm held each registration when setup started, before it wrote anything:
// Settings > SSH removes agterm.ssh when it turns links off, and a terminal picked since leaves DelegationTerminal
var
  HeldSsh, HeldTerminal, TasksPageSeen: Boolean;

function InitializeSetup(): Boolean;
var
  Command: String;
begin
  HeldSsh := RegKeyExists(HKCU, 'Software\Classes\agterm.ssh')
    or (RegQueryStringValue(HKCU, 'Software\Classes\ssh\shell\open\command', '', Command)
      and (Pos(Lowercase('\agterm.exe" --url "%1"'), Lowercase(Command)) > 0));
  HeldTerminal := CompareText(ValueOr(Startup, 'DelegationTerminal', ''), AgtermClsid) = 0;
  Result := True;
end;

function Held(Task: String): Boolean;
begin
  if Task = 'sshlinks' then Result := HeldSsh else Result := HeldTerminal;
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

// Inno ticks the tasks an earlier install chose (UsePreviousTasks, which keeps the icon); the system tasks follow
// what agterm holds now instead, so an update never registers again what was turned off in Settings since
procedure CurPageChanged(CurPageID: Integer);
begin
  if (CurPageID <> wpSelectTasks) or TasksPageSeen then Exit;
  TasksPageSeen := True;
  if not NamedOnCommandLine('sshlinks') then
    if HeldSsh then WizardSelectTasks('sshlinks') else WizardSelectTasks('!sshlinks');
  if not NamedOnCommandLine('defaultterminal') then
    if HeldTerminal then WizardSelectTasks('defaultterminal') else WizardSelectTasks('!defaultterminal');
end;

// Wanted: a ticked system task is carried out when the user saw it on the tasks page, the command line named it or
// agterm holds it now; a silent install skips the page, so an earlier choice alone never registers it
function Wanted(Task: String): Boolean;
begin
  Result := WizardIsTaskSelected(Task) and (TasksPageSeen or NamedOnCommandLine(Task) or Held(Task));
end;

// the ssh scheme's key is agterm's to write or remove only while it is free or runs this agterm.exe (#909)
function SshCommand(): String;
begin
  Result := '"' + ExpandConstant('{app}') + '\agterm.exe" --url "%1"';
end;

function SshSchemeFree(): Boolean;
var
  Command: String;
begin
  // this user's key first, then the machine's, which a key of this user's would shadow
  if RegQueryStringValue(HKCU, 'Software\Classes\ssh\shell\open\command', '', Command) then
    Result := CompareText(Command, SshCommand()) = 0
  else
    Result := not RegQueryStringValue(HKLM, 'Software\Classes\ssh\shell\open\command', '', Command);
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  Command: String;
begin
  if CurUninstallStep = usUninstall then UnregisterDefaultTerminal();
  if CurUninstallStep = usUninstall then
    if RegQueryStringValue(HKCU, 'Software\Classes\ssh\shell\open\command', '', Command)
      and (CompareText(Command, SshCommand()) = 0) then RegDeleteKeyIncludingSubkeys(HKCU, 'Software\Classes\ssh');
  if CurUninstallStep = usPostUninstall then RemoveFromUserPath(ExpandConstant('{app}'));
end;

// earlier zmx revisions go once no daemon runs them; a folder a daemon still holds stays for the next upgrade
procedure CurStepChanged(CurStep: TSetupStep);
var
  Found: TFindRec;
  Root, Icon: String;
begin
  if CurStep <> ssPostInstall then Exit;
  AddToUserPath(ExpandConstant('{app}'));
  if Wanted('defaultterminal') then RegisterDefaultTerminal();
  // where Check for Updates looks and what it offers: winget and choco pass /CHANNEL, a plain run is GitHub's installer
  SaveStringToFile(ExpandConstant('{app}\channel'), Lowercase(ExpandConstant('{param:CHANNEL|github}')), False);
  // the icon a window shows while Settings names none, matching the Start menu shortcut's
  if WizardIsTaskSelected('iconemerald') then Icon := 'emerald'
  else if WizardIsTaskSelected('iconblue') then Icon := 'blue'
  else if WizardIsTaskSelected('iconterracotta') then Icon := 'terracotta'
  else if WizardIsTaskSelected('iconred') then Icon := 'red'
  else if WizardIsTaskSelected('iconcrimson') then Icon := 'crimson'
  else if WizardIsTaskSelected('iconnavy') then Icon := 'navy'
  else if WizardIsTaskSelected('iconocean') then Icon := 'ocean'
  else if WizardIsTaskSelected('iconlime') then Icon := 'lime'
  else Icon := 'indigo';
  SaveStringToFile(ExpandConstant('{app}\icon'), Icon, False);
  Root := ExpandConstant('{app}\zmx\');
  if FindFirst(Root + '*', Found) then
  try
    repeat
      if (Found.Attributes and FILE_ATTRIBUTE_DIRECTORY <> 0) and (Found.Name <> '.') and (Found.Name <> '..')
        and (Found.Name <> '{#ZmxRev}') then
        DelTree(Root + Found.Name, True, True, True);
    until not FindNext(Found);
  finally
    FindClose(Found);
  end;
end;
