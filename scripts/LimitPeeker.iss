; The installer: an Inno Setup program for one person's account, made from
; the bundle in target/dist by scripts/package.ps1, which gives it Version,
; Source and the folder to write to. It asks for no administrator rights:
; LimitPeeker started as administrator draws no boxes. It closes LimitPeeker
; itself and never closes or restarts Explorer.

#ifndef Version
  #error Give /DVersion=<the version>, as scripts/package.ps1 does
#endif
#ifndef Source
  #error Give /DSource=<the bundle's folder>, as scripts/package.ps1 does
#endif

[Setup]
; Windows knows the installed product by this. Never change it.
AppId={{5B1DDB54-FB60-45C8-8E7B-DBE638D3A016}
AppName=LimitPeeker
AppVersion={#Version}
AppPublisher=LimitPeeker contributors
VersionInfoVersion={#Version}
; Not the data folder, %LOCALAPPDATA%\LimitPeeker: --remove deletes that
; one with all in it. PrepareToInstall refuses it when /DIR names it.
DefaultDirName={localappdata}\Programs\LimitPeeker
PrivilegesRequired=lowest
DisableDirPage=yes
DisableProgramGroupPage=yes
; x64 Windows only, as the DLL runs inside Explorer itself.
ArchitecturesAllowed=x64os
ArchitecturesInstallIn64BitMode=x64os
MinVersion=10.0.22000
; Restart Manager would name Explorer, which holds the DLL, as a program to
; close. PrepareToInstall closes LimitPeeker instead.
CloseApplications=no
RestartApplications=no
SetupIconFile=..\assets\limitpeeker.ico
UninstallDisplayName=LimitPeeker
UninstallDisplayIcon={app}\limitpeeker.exe
OutputBaseFilename=LimitPeeker-{#Version}-win-x64-setup
WizardStyle=modern
Compression=lzma2
SolidCompression=yes

[Files]
Source: "{#Source}\limitpeeker.exe"; DestDir: "{app}"; Flags: ignoreversion
; Explorer keeps the DLL until it ends, so the old one is set aside under
; another name and the new one written in its place.
Source: "{#Source}\limitpeeker_xaml.dll"; DestDir: "{app}"; Flags: ignoreversion; BeforeInstall: SetDllAside
Source: "{#Source}\LimitPeeker.Settings.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#Source}\README.md"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#Source}\LICENSE"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#Source}\THIRD_PARTY_NOTICES.md"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#Source}\docs\*.md"; DestDir: "{app}\docs"; Flags: ignoreversion
Source: "{#Source}\docs\images\*.png"; DestDir: "{app}\docs\images"; Flags: ignoreversion

[Icons]
Name: "{autoprograms}\LimitPeeker"; Filename: "{app}\limitpeeker.exe"

[Run]
Filename: "{app}\limitpeeker.exe"; Description: "{cm:LaunchProgram,LimitPeeker}"; Flags: nowait postinstall skipifsilent
; The .NET the settings window needs: winget installs it where this PC has
; winget, in a window that stays open if it fails; elsewhere the download
; page opens. Setup downloads nothing itself.
Filename: "{cmd}"; Parameters: "/d /c """"{localappdata}\Microsoft\WindowsApps\winget.exe"" install --id Microsoft.DotNet.DesktopRuntime.10 --exact --source winget --architecture x64 || pause"""; Description: "Install the .NET Desktop Runtime 10 with winget"; Flags: nowait postinstall skipifsilent; Check: (not HasDesktopRuntime) and HasWinget
Filename: "https://dotnet.microsoft.com/download/dotnet/10.0"; Description: "Open the .NET Desktop Runtime download page"; Flags: shellexec nowait postinstall skipifsilent; Check: (not HasDesktopRuntime) and (not HasWinget)
; A silent update starts again the LimitPeeker it closed; not from a Setup
; run as administrator, which would start it as administrator, without boxes.
Filename: "{app}\limitpeeker.exe"; Flags: nowait skipifnotsilent; Check: WasRunning and not IsAdmin

[InstallDelete]
; DLLs set aside by earlier updates, which Explorer has let go since.
Type: files; Name: "{app}\limitpeeker_xaml.dll.old-*"

[UninstallDelete]
Type: files; Name: "{app}\limitpeeker.log"
Type: files; Name: "{app}\limitpeeker.?.log"
Type: files; Name: "{app}\limitpeeker_xaml.dll.old-*"
Type: files; Name: "{app}\agy-probe-*.txt"

[Messages]
; The page with the box of UpdateReadyMemo is the first, with no Back.
ReadyLabel2a=Click Install to continue with the installation.
ConfirmUninstall=Remove %1 and what it keeps on this PC?%n%nIts start with Windows, its settings, custom boxes and logos in AppData, and its entries in Claude Code's .claude.json are removed too.
UninstalledAll=%1 was removed from your computer.
UninstalledMost=%1 was removed. A file is still in use, most likely limitpeeker_xaml.dll, which Windows Explorer holds until it restarts or you sign out. It stays in LimitPeeker's install folder; delete the folder then.

[Code]
const
  ControllerMutex = 'Local\LimitPeekerController';
  ControllerWindow = 'LimitPeekerController';
  CloseMessage = $0010;
  ClosingMs = 30000;

var
  Running: Boolean;
  Installed: Boolean;
  Dll: String;
  Aside: String;

function WasRunning(): Boolean;
begin
  Result := Running;
end;

// Whether the .NET Desktop Runtime 10 (x64), which only the settings window
// needs, is where its installer puts it.
// shortcut: DOTNET_ROOT and a registered other place are not looked at; look there too if the notice shows with the runtime installed.
function HasDesktopRuntime(): Boolean;
var
  Found: TFindRec;
begin
  Result := FindFirst(ExpandConstant('{commonpf64}\dotnet\shared\Microsoft.WindowsDesktop.App\10.*'), Found);
  if Result then
    FindClose(Found);
end;

// Whether this account has winget, by the name Windows gives it there.
function HasWinget(): Boolean;
begin
  Result := FileExists(ExpandConstant('{localappdata}\Microsoft\WindowsApps\winget.exe'));
end;

// What the page before installing shows: where LimitPeeker goes, as no page
// asks for the folder, and that the settings window will not open yet.
function UpdateReadyMemo(Space, NewLine, MemoUserInfoInfo, MemoDirInfo, MemoTypeInfo, MemoComponentsInfo, MemoGroupInfo, MemoTasksInfo: String): String;
begin
  Result := 'Destination location:' + NewLine + Space + WizardDirValue + NewLine + NewLine
    + 'Start menu:' + NewLine + Space + 'LimitPeeker';
  if not HasDesktopRuntime() then
    Result := Result + NewLine + NewLine + 'Settings window:' + NewLine
      + Space + 'Needs the .NET Desktop Runtime 10 (x64), which Setup did not find on this PC.' + NewLine
      + Space + 'The boxes and the popup work without it.';
end;

// Whether another program still has the file open, as a running EXE is.
function Held(const Path: String): Boolean;
var
  Stream: TFileStream;
begin
  Result := False;
  if not FileExists(Path) then
    Exit;
  try
    Stream := TFileStream.Create(Path, fmOpenReadWrite or fmShareExclusive);
    Stream.Free;
  except
    Result := True;
  end;
end;

// Whether LimitPeeker or its settings window, which goes when it does, is
// still there.
function StillOpen(): Boolean;
begin
  Result := CheckForMutexes(ControllerMutex)
    or Held(ExpandConstant('{app}\limitpeeker.exe'))
    or Held(ExpandConstant('{app}\LimitPeeker.Settings.exe'));
end;

// Closes LimitPeeker as Exit in its popup does, and waits for it to let
// its files go.
function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  Window: HWND;
  Waited: Integer;
  Data: String;
begin
  Result := '';
  // Uninstalling deletes the data folder with all in it, so the programs
  // must not be in it.
  Data := Lowercase(AddBackslash(ExpandFileName(ExpandConstant('{localappdata}\LimitPeeker'))));
  if Pos(Data, Lowercase(AddBackslash(ExpandFileName(ExpandConstant('{app}'))))) = 1 then
  begin
    Result := 'LimitPeeker cannot be installed in the folder where it keeps its settings. Choose another folder.';
    Exit;
  end;
  Running := CheckForMutexes(ControllerMutex);
  Window := FindWindowByClassName(ControllerWindow);
  if Window <> 0 then
    PostMessage(Window, CloseMessage, 0, 0);
  Waited := 0;
  while StillOpen() and (Waited < ClosingMs) do
  begin
    Sleep(250);
    Waited := Waited + 250;
  end;
  if StillOpen() then
    Result := 'LimitPeeker did not close within 30 seconds. Exit it from its tray icon, then run Setup again.';
end;

// A DLL in use can be renamed but not overwritten or deleted.
procedure SetDllAside();
var
  Number: Integer;
begin
  Dll := ExpandConstant(CurrentFileName);
  if not FileExists(Dll) then
    Exit;
  Number := 1;
  while FileExists(Dll + '.old-' + IntToStr(Number)) do
    Number := Number + 1;
  if RenameFile(Dll, Dll + '.old-' + IntToStr(Number)) then
    Aside := Dll + '.old-' + IntToStr(Number);
end;

// With all installed, the DLL set aside goes at once when Explorer did not
// have it; otherwise a later update or the uninstall deletes it.
procedure CurStepChanged(CurStep: TSetupStep);
begin
  if CurStep <> ssPostInstall then
    Exit;
  Installed := True;
  if Aside <> '' then
    DeleteFile(Aside);
end;

// A Setup that failed or was cancelled takes back the files it wrote, the
// new DLL among them, so the DLL set aside returns to its name.
procedure DeinitializeSetup();
begin
  if (not Installed) and (Aside <> '') and (not FileExists(Dll)) then
    RenameFile(Aside, Dll);
end;

// Before the files go, LimitPeeker takes away what it keeps on this PC and
// closes itself. If it is still running after that, nothing was removed and
// its files cannot be deleted, so the uninstall stops there. Otherwise it
// goes on whatever was left: a DLL that Explorer holds may stay.
procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  Code: Integer;
  Waited: Integer;
begin
  if CurUninstallStep <> usUninstall then
    Exit;
  if Exec(ExpandConstant('{app}\limitpeeker.exe'), '--remove --silent', '', SW_HIDE, ewWaitUntilTerminated, Code) then
    Log(Format('limitpeeker.exe --remove --silent ended with %d', [Code]))
  else
    Log('limitpeeker.exe --remove --silent did not start: ' + SysErrorMessage(Code));
  if CheckForMutexes(ControllerMutex) then
  begin
    if not UninstallSilent then
      MsgBox('LimitPeeker did not close, so nothing was removed. Exit it from its tray icon, then uninstall again.', mbError, MB_OK);
    Abort;
  end;
  Waited := 0;
  while Held(ExpandConstant('{app}\LimitPeeker.Settings.exe')) and (Waited < 10000) do
  begin
    Sleep(250);
    Waited := Waited + 250;
  end;
end;
