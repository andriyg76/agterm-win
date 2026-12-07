; agterm-win's per-user installer, compiled by scripts/release.ps1 from a stage.ps1 folder:
;   ISCC /DAppVersion=0.44.2 /DAgtermVersion=0.44.1 /DArch=x64|arm64 /DStage=... /DOutput=... /DZmxRev=... [/DSign /Sagterm=...] agterm.iss
; Silent install for winget and the Store: /VERYSILENT /SUPPRESSMSGBOXES /NORESTART
; /CHANNEL=winget|choco names the install channel Check for Updates follows; without it the channel is github
; /TASKS=icon\emerald or icon\blue picks the app icon; without it the icon is indigo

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
UninstallDisplayIcon={app}\agterm-win.exe
; windows close for the upgrade; the zmx daemons behind their sessions are not in the filter and keep running
CloseApplications=yes
CloseApplicationsFilter=agterm-win.exe
RestartApplications=no
; agtermctl is on the user PATH, so open shells hear about it
ChangesEnvironment=yes
#ifdef Sign
SignTool=agterm
SignedUninstaller=yes
#endif

[Files]
Source: "{#Stage}\*"; DestDir: "{app}"; Excludes: "\zmx"; Flags: recursesubdirs ignoreversion
; a running daemon holds its zmx.exe open, so a revision's folder is written once and never replaced
Source: "{#Stage}\zmx\{#ZmxRev}\*"; DestDir: "{app}\zmx\{#ZmxRev}"; Flags: onlyifdoesntexist
Source: "{#Stage}\zmx\current"; DestDir: "{app}\zmx"; Flags: ignoreversion

[Tasks]
; IconIndex and the icon file follow AppIconColor's order, the exe's icon groups from 1 (make-icon.py)
Name: "icon\indigo"; Description: "Indigo"; GroupDescription: "App icon:"; Flags: exclusive
Name: "icon\emerald"; Description: "Emerald"; GroupDescription: "App icon:"; Flags: exclusive unchecked
Name: "icon\blue"; Description: "Blue (original)"; GroupDescription: "App icon:"; Flags: exclusive unchecked

[Icons]
; the AppUserModelID agterm-win sets on itself, so a pinned shortcut and the running window are one taskbar button
Name: "{autoprograms}\agterm"; Filename: "{app}\agterm-win.exe"; AppUserModelID: "andriyg76.agterm-win"; IconIndex: 0; Tasks: icon\indigo
Name: "{autoprograms}\agterm"; Filename: "{app}\agterm-win.exe"; AppUserModelID: "andriyg76.agterm-win"; IconIndex: 1; Tasks: icon\emerald
Name: "{autoprograms}\agterm"; Filename: "{app}\agterm-win.exe"; AppUserModelID: "andriyg76.agterm-win"; IconIndex: 2; Tasks: icon\blue

[Run]
Filename: "{app}\agterm-win.exe"; Description: "Launch agterm"; Flags: nowait postinstall skipifsilent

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

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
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
  if WizardIsTaskSelected('icon\emerald') then Icon := 'emerald'
  else if WizardIsTaskSelected('icon\blue') then Icon := 'blue'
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
