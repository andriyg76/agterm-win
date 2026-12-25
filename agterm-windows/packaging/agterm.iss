; agterm-win's per-user installer, compiled by scripts/release.ps1 from a stage.ps1 folder:
;   ISCC /DAppVersion=0.44.2 /DAgtermVersion=0.44.1 /DArch=x64|arm64 /DStage=... /DOutput=... /DZmxRev=... [/DSign /Sagterm=...] agterm.iss
; Silent install for winget and the Store: /VERYSILENT /SUPPRESSMSGBOXES /NORESTART
; /CHANNEL=winget|choco names the install channel Check for Updates follows; without it the channel is github
; /TASKS=icon<color> (iconemerald, iconblue, iconterracotta, iconred, iconcrimson, iconnavy, iconocean, iconlime) picks the app icon; without it the icon is indigo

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
; the same keys Settings > System writes (SshLinkHandler.swift, #909); the ssh scheme's own key only while no other app holds it
Name: "sshlinks"; Description: "Open ssh:// links in agterm"; GroupDescription: "Links:"; Flags: unchecked

[Registry]
Root: HKCU; Subkey: "Software\Classes\agterm.ssh"; ValueType: string; ValueData: "agterm ssh link"; Flags: uninsdeletekey; Tasks: sshlinks
Root: HKCU; Subkey: "Software\Classes\agterm.ssh"; ValueType: string; ValueName: "URL Protocol"; ValueData: ""; Tasks: sshlinks
Root: HKCU; Subkey: "Software\Classes\agterm.ssh\DefaultIcon"; ValueType: string; ValueData: """{app}\agterm.exe"",0"; Tasks: sshlinks
Root: HKCU; Subkey: "Software\Classes\agterm.ssh\shell\open\command"; ValueType: string; ValueData: """{app}\agterm.exe"" --url ""%1"""; Tasks: sshlinks
Root: HKCU; Subkey: "Software\agterm\Capabilities"; ValueType: string; ValueName: "ApplicationName"; ValueData: "agterm"; Flags: uninsdeletekey; Tasks: sshlinks
Root: HKCU; Subkey: "Software\agterm\Capabilities"; ValueType: string; ValueName: "ApplicationDescription"; ValueData: "A simply good terminal with a full control API."; Tasks: sshlinks
Root: HKCU; Subkey: "Software\agterm\Capabilities\URLAssociations"; ValueType: string; ValueName: "ssh"; ValueData: "agterm.ssh"; Tasks: sshlinks
Root: HKCU; Subkey: "Software\RegisteredApplications"; ValueType: string; ValueName: "agterm"; ValueData: "Software\agterm\Capabilities"; Flags: uninsdeletevalue; Tasks: sshlinks
Root: HKCU; Subkey: "Software\Classes\ssh"; ValueType: string; ValueData: "URL:ssh"; Tasks: sshlinks; Check: SshSchemeFree
Root: HKCU; Subkey: "Software\Classes\ssh"; ValueType: string; ValueName: "URL Protocol"; ValueData: ""; Tasks: sshlinks; Check: SshSchemeFree
Root: HKCU; Subkey: "Software\Classes\ssh\DefaultIcon"; ValueType: string; ValueData: """{app}\agterm.exe"",0"; Tasks: sshlinks; Check: SshSchemeFree
Root: HKCU; Subkey: "Software\Classes\ssh\shell\open\command"; ValueType: string; ValueData: """{app}\agterm.exe"" --url ""%1"""; Tasks: sshlinks; Check: SshSchemeFree
; an uninstall takes away what Settings > System registered, without the task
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
