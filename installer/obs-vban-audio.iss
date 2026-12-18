; VBAN Stream: install the already-tested release payload into an OBS root.
#ifndef AppVersion
  #error AppVersion must be supplied by tools/package-installer.ps1
#endif
#ifndef PayloadDir
  #error PayloadDir must be supplied by tools/package-installer.ps1
#endif
#ifndef OutputPath
  #error OutputPath must be supplied by tools/package-installer.ps1
#endif
#if Ver < EncodeVer(6, 6, 0)
  #error Inno Setup 6.6 or later is required for the dark installer
#endif
#define DonateURL "https://ko-fi.com/msffixit"

[Setup]
AppId={{CBB7B1A9-2B1D-4AA5-8494-82CBA4EA194C}
AppName=VBAN Stream
AppVersion={#AppVersion}
AppPublisher=ElkaSoft
AppPublisherURL=https://github.com/torment78/vban-stream
AppSupportURL=https://github.com/torment78/vban-stream/issues
AppUpdatesURL=https://github.com/torment78/vban-stream/releases
DefaultDirName={autopf}\obs-studio
UsePreviousAppDir=no
DisableDirPage=yes
DisableProgramGroupPage=yes
DisableWelcomePage=no
LicenseFile=..\LICENSE
InfoAfterFile=installer-finish.txt
OutputDir={#OutputPath}
OutputBaseFilename=vban-stream-{#AppVersion}-windows-x64-setup
Compression=lzma2
SolidCompression=yes
SetupIconFile=vban-audio.ico
WizardStyle=modern dark polar includetitlebar
WizardSizePercent=120,120
WizardImageFile=..\docs\images\vertical-untagged.png
WizardSmallImageFile=..\data\vban-audio.png
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0
PrivilegesRequired=admin
; Allows isolated, non-elevated packaging tests using the same public EXE.
PrivilegesRequiredOverridesAllowed=commandline
UsePreviousPrivileges=no
SetupLogging=yes
CloseApplications=no
RestartApplications=no
Uninstallable=yes
#ifdef SignedUninstallerOutputDir
SignedUninstaller=yes
SignedUninstallerDir={#SignedUninstallerOutputDir}
#else
SignedUninstaller=no
#endif
UninstallFilesDir={app}\data\obs-plugins\obs-vban-audio
CreateUninstallRegKey=IsStandard
UninstallDisplayName=VBAN Stream {#AppVersion}
UninstallDisplayIcon={uninstallexe}
; A reinstall after moving portable OBS must record only the current root.
UninstallLogMode=overwrite
DirExistsWarning=no
AllowRootDirectory=no
AllowNoIcons=yes
VersionInfoDescription=VBAN Stream setup for installed or portable OBS
VersionInfoVersion={#AppVersion}.0

[Files]
Source: "{#PayloadDir}\obs-plugins\64bit\obs-vban-audio.dll"; DestDir: "{app}\obs-plugins\64bit"; Flags: ignoreversion
Source: "{#PayloadDir}\data\obs-plugins\obs-vban-audio\locale\en-US.ini"; DestDir: "{app}\data\obs-plugins\obs-vban-audio\locale"; Flags: ignoreversion
Source: "{#PayloadDir}\data\obs-plugins\obs-vban-audio\vban-audio.png"; DestDir: "{app}\data\obs-plugins\obs-vban-audio"; Flags: ignoreversion
Source: "..\LICENSE"; DestDir: "{app}\data\obs-plugins\obs-vban-audio"; DestName: "LICENSE.txt"; Flags: ignoreversion
Source: "..\docs\INSTALL-OBS-ROOT.txt"; DestDir: "{app}\data\obs-plugins\obs-vban-audio"; DestName: "VBAN-INSTALL.txt"; Flags: ignoreversion
Source: "assets\ElkaSoft.png"; Flags: dontcopy

[Code]
var
  ModePage, FirewallPage: TWizardPage;
  FirewallCheck: TNewCheckBox;
  PortEdit: TNewEdit;
  PortLabel: TNewStaticText;
  FirewallStatus: String;
  FirewallFailed: Boolean;
  StandardRadio, PortableRadio: TNewRadioButton;
  FolderEdit: TNewEdit;
  BrowseButton: TNewButton;
  FolderLabel, FolderHelp, StandardHelp, PortableHelp: TNewStaticText;
  StandardRoot, PortableRoot: String;
  ShowingPortable: Boolean;
  DonateButton: TNewButton;
  WelcomeLogo, FinishedLogo: TBitmapImage;

#include "firewall.iss"

function GetBinaryType(FileName: String; var BinaryType: Cardinal): Boolean;
  external 'GetBinaryTypeW@kernel32.dll stdcall';

function IsStandard: Boolean;
begin
  Result := True;
  if Assigned(StandardRadio) then
    Result := StandardRadio.Checked;
end;

function DetectOBSRoot: String;
var
  Candidate: String;
begin
  Result := ExpandConstant('{autopf}\obs-studio');
  if RegQueryStringValue(HKLM64, 'SOFTWARE\OBS Studio', '', Candidate) or
     RegQueryStringValue(HKLM32, 'SOFTWARE\OBS Studio', '', Candidate) then
    if FileExists(AddBackslash(Candidate) + 'bin\64bit\obs64.exe') then
      Result := Candidate;
end;

function CleanRoot(Value: String): String;
begin
  Result := RemoveBackslashUnlessRoot(Trim(Value));
end;

function ValidateRoot(Root: String): String;
var
  BinaryType: Cardinal;
begin
  Result := '';
  if (Root = '') or not DirExists(Root) then begin
    Result := 'Choose an existing OBS Studio folder.';
    Exit;
  end;
  if not FileExists(AddBackslash(Root) + 'bin\64bit\obs64.exe') or
     not FileExists(AddBackslash(Root) + 'bin\64bit\obs.dll') or
     not DirExists(AddBackslash(Root) + 'data') or
     not DirExists(AddBackslash(Root) + 'obs-plugins') then begin
    Result := 'This is not an OBS Studio root folder.' + #13#10#13#10 +
      'Select the folder containing bin, data, and obs-plugins. ' +
      'Do not select bin, 64bit, or obs-plugins themselves.';
    Exit;
  end;
  if not GetBinaryType(AddBackslash(Root) + 'bin\64bit\obs64.exe', BinaryType) or
     (BinaryType <> 6) then
    Result := 'Select a 64-bit (x64) OBS Studio installation.';
end;

procedure UpdateMode(Sender: TObject);
begin
  if ShowingPortable then
    PortableRoot := FolderEdit.Text
  else
    StandardRoot := FolderEdit.Text;
  ShowingPortable := PortableRadio.Checked;
  if ShowingPortable then begin
    FolderLabel.Caption := '&Portable OBS root folder:';
    FolderEdit.Text := PortableRoot;
  end else begin
    FolderLabel.Caption := '&Installed OBS root folder:';
    FolderEdit.Text := StandardRoot;
  end;
end;

procedure BrowseForOBS(Sender: TObject);
var
  Selected: String;
begin
  Selected := FolderEdit.Text;
  if BrowseForFolder('Choose the OBS root folder containing bin, data, and obs-plugins',
      Selected, False) then
    FolderEdit.Text := Selected;
end;

procedure AddText(Page: TWizardPage; var Control: TNewStaticText; Text: String; X, Y, H: Integer);
begin
  Control := TNewStaticText.Create(Page);
  Control.Parent := Page.Surface;
  Control.AutoSize := False;
  Control.WordWrap := True;
  Control.SetBounds(ScaleX(X), ScaleY(Y), Page.SurfaceWidth - ScaleX(X), ScaleY(H));
  Control.Caption := Text;
end;

procedure FirewallToggle(Sender: TObject);
begin
  PortEdit.Enabled := FirewallCheck.Checked;
  PortLabel.Enabled := FirewallCheck.Checked;
end;

procedure CreateFirewallPage;
var
  Port: String;
  Help, Scope, Notice: TNewStaticText;
begin
  FirewallPage := CreateCustomPage(ModePage.ID, 'Windows Firewall',
    'Optional access for VBAN inputs on your local network.');
  FirewallCheck := TNewCheckBox.Create(FirewallPage);
  FirewallCheck.Parent := FirewallPage.Surface;
  FirewallCheck.SetBounds(0, 0, FirewallPage.SurfaceWidth, ScaleY(24));
  FirewallCheck.Caption := '&Allow incoming VBAN audio and video through Windows Firewall';
  FirewallCheck.Enabled := IsAdminInstallMode;

  AddText(FirewallPage, Scope, 'Only the selected obs64.exe can use this rule. ' +
    'It allows incoming UDP from the local subnet on Private networks only.', 20, 31, 46);
  AddText(FirewallPage, PortLabel, 'UDP listen &port', 20, 91, 22);
  PortEdit := TNewEdit.Create(FirewallPage);
  PortEdit.Parent := FirewallPage.Surface;
  PortEdit.SetBounds(ScaleX(145), ScaleY(87), ScaleX(94), ScaleY(25));
  PortLabel.FocusControl := PortEdit;
  Port := ExpandConstant('{param:FIREWALLPORT|}');
  FirewallCheck.Checked := Port <> '';
  if Port = '' then Port := '6980';
  PortEdit.Text := Port;
  FirewallCheck.OnClick := @FirewallToggle;
  FirewallToggle(nil);

  AddText(FirewallPage, Help, 'Use the same port as Tools > VBAN Stream Settings > VBAN Audio in OBS. ' +
    'The default is 6980. Setup leaves your plugin settings unchanged.', 20, 124, 64);
  if IsAdminInstallMode then
    AddText(FirewallPage, Notice, 'Leave the box clear to keep your current firewall rules. ' +
      'To change the port later, run setup again and select this option.', 0, 204, 66)
  else
    AddText(FirewallPage, Notice, 'To set up a firewall rule, run setup with administrator approval.',
      0, 204, 66);
end;

function FirewallError: String;
begin
  Result := '';
  if not FirewallCheck.Checked then Exit;
  if ListenPort(PortEdit.Text) = 0 then
    Result := 'Enter a UDP listen port from 1 to 65535.'
  else if not IsAdminInstallMode then
    Result := 'Windows Firewall setup requires administrator approval.';
end;

function InitializeSetup: Boolean;
var
  Mode: String;
begin
  Mode := Lowercase(ExpandConstant('{param:MODE|standard}'));
  Result := (Mode = 'standard') or (Mode = 'portable');
  if not Result then
    SuppressibleMsgBox('Unknown installation mode. Use /MODE=standard or /MODE=portable.',
      mbError, MB_OK, IDOK);
end;

procedure DonateClick(Sender: TObject);
var
  ErrorCode: Integer;
begin
  if not ShellExecAsOriginalUser('open', '{#DonateURL}', '', '',
      SW_SHOWNORMAL, ewNoWait, ErrorCode) then
    MsgBox('Open {#DonateURL} in your browser to support ElkaSoft.', mbInformation, MB_OK);
end;

procedure FitWizardArtwork(Image: TBitmapImage);
var
  ArtworkHeight: Integer;
begin
  { Fit the existing 941 x 1672 portrait without cropping or stretching its artwork. }
  ArtworkHeight := (Image.Width * 1672) div 941;
  Image.Top := Image.Top + (Image.Height - ArtworkHeight) div 2;
  Image.Height := ArtworkHeight;
end;

procedure AddBrandLogo(var Logo: TBitmapImage; ParentPage: TNewNotebookPage; LeftEdge: Integer);
begin
  Logo := TBitmapImage.Create(WizardForm);
  Logo.Parent := ParentPage;
  Logo.SetBounds(LeftEdge, ParentPage.Height - ScaleY(120), ScaleX(108), ScaleY(108));
  Logo.Stretch := True;
  Logo.PngImage.LoadFromFile(ExpandConstant('{tmp}\ElkaSoft.png'));
end;

procedure ApplyBranding;
begin
  ExtractTemporaryFile('ElkaSoft.png');
  FitWizardArtwork(WizardForm.WizardBitmapImage);
  FitWizardArtwork(WizardForm.WizardBitmapImage2);
  WizardForm.WelcomeLabel1.Caption := 'VBAN Stream';
  WizardForm.WelcomeLabel2.Caption :=
    'Network audio for OBS Studio.' + #13#10#13#10 +
    'Eight VBAN inputs with up to eight channels per stream.' + #13#10 +
    'Two stereo monitor returns for your other computers.' + #13#10#13#10 +
    'Version {#AppVersion}  /  Windows x64  /  OBS Studio' + #13#10#13#10 +
    'Choose standard or portable OBS on the next setup pages.' + #13#10 +
    'Close OBS before continuing.';
  WizardForm.WelcomeLabel2.Height := ScaleY(180);
  AddBrandLogo(WelcomeLogo, WizardForm.WelcomePage, WizardForm.WelcomeLabel2.Left);
  AddBrandLogo(FinishedLogo, WizardForm.FinishedPage, WizardForm.FinishedLabel.Left);
  DonateButton := TNewButton.Create(WizardForm);
  DonateButton.Parent := WizardForm;
  DonateButton.Caption := 'Donate';
  DonateButton.SetBounds(ScaleX(16), WizardForm.NextButton.Top, ScaleX(90), WizardForm.NextButton.Height);
  DonateButton.Anchors := [akLeft, akBottom];
  DonateButton.OnClick := @DonateClick;
end;

procedure CurPageChanged(CurPageID: Integer);
begin
  if CurPageID = wpFinished then begin
    WizardForm.FinishedHeadingLabel.Caption := 'VBAN Stream is ready';
    WizardForm.FinishedLabel.Caption :=
      'VBAN Stream is installed in:' + #13#10#13#10 +
      WizardDirValue + #13#10#13#10 +
      'Open OBS, then choose Tools > VBAN Stream Settings.' + #13#10 +
      'Your scenes, profiles and audio settings are kept.';
    if FirewallStatus <> '' then
      WizardForm.FinishedLabel.Caption := WizardForm.FinishedLabel.Caption + #13#10#13#10 + FirewallStatus;
    WizardForm.FinishedLabel.Height := ScaleY(150);
  end;
end;

procedure InitializeWizard;
var
  InitialRoot: String;
begin
  ApplyBranding;
  StandardRoot := DetectOBSRoot;
  PortableRoot := '';
  InitialRoot := ExpandConstant('{param:OBSROOT|}');
  if InitialRoot = '' then
    InitialRoot := ExpandConstant('{param:DIR|}');
  ShowingPortable := Lowercase(ExpandConstant('{param:MODE|standard}')) = 'portable';
  if InitialRoot <> '' then begin
    if ShowingPortable then PortableRoot := InitialRoot
    else StandardRoot := InitialRoot;
  end;

  ModePage := CreateCustomPage(wpLicense, 'Choose your OBS installation',
    'Install into a standard Windows installation or a portable OBS folder.');

  StandardRadio := TNewRadioButton.Create(ModePage);
  StandardRadio.Parent := ModePage.Surface;
  StandardRadio.SetBounds(0, 0, ModePage.SurfaceWidth, ScaleY(22));
  StandardRadio.Caption := '&Standard OBS installation (default)';
  StandardRadio.Checked := not ShowingPortable;
  StandardRadio.OnClick := @UpdateMode;
  AddText(ModePage, StandardHelp, 'Finds OBS installed on Windows. Check the detected folder below; ' +
    'use Browse if OBS is installed somewhere else.', 20, 25, 36);

  PortableRadio := TNewRadioButton.Create(ModePage);
  PortableRadio.Parent := ModePage.Surface;
  PortableRadio.SetBounds(0, ScaleY(74), ModePage.SurfaceWidth, ScaleY(22));
  PortableRadio.Caption := '&Portable OBS';
  PortableRadio.Checked := ShowingPortable;
  PortableRadio.OnClick := @UpdateMode;
  AddText(ModePage, PortableHelp, 'Choose the root folder of your portable OBS copy. ' +
    'Only that copy receives the plugin.', 20, 99, 34);

  AddText(ModePage, FolderLabel, '', 0, 149, 20);
  FolderEdit := TNewEdit.Create(ModePage);
  FolderEdit.Parent := ModePage.Surface;
  FolderEdit.SetBounds(0, ScaleY(173), ModePage.SurfaceWidth - ScaleX(92), ScaleY(23));
  FolderLabel.FocusControl := FolderEdit;
  BrowseButton := TNewButton.Create(ModePage);
  BrowseButton.Parent := ModePage.Surface;
  BrowseButton.SetBounds(ModePage.SurfaceWidth - ScaleX(84), ScaleY(172), ScaleX(84), ScaleY(25));
  BrowseButton.Caption := '&Browse...';
  BrowseButton.OnClick := @BrowseForOBS;
  AddText(ModePage, FolderHelp, 'Select the folder containing bin, data, and obs-plugins.' + #13#10 +
    'Example: C:\Program Files\obs-studio or D:\OBS-Portable' + #13#10#13#10 +
    'Close OBS before continuing. Your scenes and audio settings are kept.',
    0, 207, 74);
  if ShowingPortable then begin
    FolderLabel.Caption := '&Portable OBS root folder:';
    FolderEdit.Text := PortableRoot;
  end else begin
    FolderLabel.Caption := '&Installed OBS root folder:';
    FolderEdit.Text := StandardRoot;
  end;
  CreateFirewallPage;
end;

function NextButtonClick(CurPageID: Integer): Boolean;
var
  ErrorText, Root: String;
begin
  Result := True;
  if CurPageID = FirewallPage.ID then begin
    ErrorText := FirewallError;
    Result := ErrorText = '';
    if not Result then begin
      Log('Firewall validation failed: ' + ErrorText);
      SuppressibleMsgBox(ErrorText, mbError, MB_OK, IDOK);
    end;
    Exit;
  end;
  if CurPageID <> ModePage.ID then Exit;
  Root := CleanRoot(FolderEdit.Text);
  ErrorText := ValidateRoot(Root);
  if ErrorText <> '' then begin
    Log('OBS folder validation failed: ' + ErrorText);
    SuppressibleMsgBox(ErrorText, mbError, MB_OK, IDOK);
    Result := False;
    Exit;
  end;
  FolderEdit.Text := Root;
  WizardForm.DirEdit.Text := Root;
end;

function OBSRunning: Boolean;
var
  Service, Processes: Variant;
begin
  { Read-only process query: never close a running OBS session automatically. }
  Service := CreateOleObject('WbemScripting.SWbemLocator');
  Service := Service.ConnectServer('', 'root\CIMV2');
  Processes := Service.ExecQuery('SELECT ProcessId FROM Win32_Process WHERE Name = ''obs64.exe''');
  Result := Processes.Count > 0;
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  OtherCopy: String;
begin
  Result := FirewallError;
  if Result <> '' then Exit;
  Result := ValidateRoot(WizardDirValue);
  if Result <> '' then Exit;
  try
    if OBSRunning then begin
      Result := 'OBS Studio is running. Close OBS completely, then click Retry.';
      Exit;
    end;
  except
    Log('OBS process check failed: ' + GetExceptionMessage);
    Result := 'Setup could not check whether OBS is running. Close OBS, then try again.';
    Exit;
  end;
  if IsStandard then begin
    OtherCopy := ExpandConstant('{commonappdata}\obs-studio\plugins\obs-vban-audio\bin\64bit\obs-vban-audio.dll');
    if FileExists(OtherCopy) then
      Result := 'Another copy of VBAN Stream exists here:' + #13#10 + OtherCopy + #13#10#13#10 + 'Remove that plugin copy first, or keep using its ZIP installation layout. ' +
        'This installer uses the selected OBS folder to avoid loading the plugin twice.';
  end;
end;

function UpdateReadyMemo(Space, NewLine, MemoUserInfoInfo, MemoDirInfo,
  MemoTypeInfo, MemoComponentsInfo, MemoGroupInfo, MemoTasksInfo: String): String;
var
  Mode: String;
begin
  if IsStandard then Mode := 'Standard OBS installation' else Mode := 'Portable OBS';
  Result := Mode + NewLine + NewLine +
    'OBS folder:' + NewLine + Space + WizardDirValue + NewLine + NewLine +
    'Plugin DLL:' + NewLine + Space + WizardDirValue + '\obs-plugins\64bit\obs-vban-audio.dll' +
    NewLine + NewLine + 'Plugin data and uninstaller:' + NewLine +
    Space + WizardDirValue + '\data\obs-plugins\obs-vban-audio' + NewLine + NewLine +
    'Your OBS scenes, profiles and VBAN settings are preserved.' + NewLine + NewLine;
  if FirewallCheck.Checked then
    Result := Result + 'Windows Firewall - incoming UDP ' + IntToStr(ListenPort(PortEdit.Text)) +
      ' (Private networks, local subnet only):' + NewLine + Space + WizardDirValue + '\bin\64bit\obs64.exe'
  else
    Result := Result + 'Windows Firewall rules will stay unchanged.';
end;

function InitializeUninstall: Boolean;
var
  ExpectedFolder: String;
begin
  Result := False;
  ExpectedFolder := ExpandConstant('{app}\data\obs-plugins\obs-vban-audio');
  if CompareText(RemoveBackslashUnlessRoot(ExtractFilePath(ExpandConstant('{uninstallexe}'))),
      ExpectedFolder) <> 0 then begin
    SuppressibleMsgBox('This OBS folder has moved since installation. Run the installer again ' +
      'for its new location before uninstalling, or remove only the plugin DLL and data folder manually.',
      mbError, MB_OK, IDOK);
    Exit;
  end;
  try
    if OBSRunning then begin
      SuppressibleMsgBox('Close OBS Studio before uninstalling VBAN Stream.',
        mbError, MB_OK, IDOK);
      Exit;
    end;
  except
    SuppressibleMsgBox('Unable to check whether OBS is running. Close OBS and try again.',
      mbError, MB_OK, IDOK);
    Exit;
  end;
  Result := True;
end;

procedure CurStepChanged(CurStep: TSetupStep);
var
  Exe: String;
  Port: Integer;
begin
  if CurStep <> ssPostInstall then Exit;
  if not FirewallCheck.Checked then begin
    Log('Windows Firewall unchanged (option not selected).');
    Exit;
  end;
  Exe := ExpandConstant('{app}\bin\64bit\obs64.exe');
  Port := ListenPort(PortEdit.Text);
  try
    if (Port = 0) or not IsAdminInstallMode then RaiseException(FirewallError);
    ApplyFirewallChange(Exe, Port);
    FirewallStatus := 'Windows Firewall rule configured for UDP ' + IntToStr(Port) + ' (Private networks).';
  except
    FirewallFailed := True;
    FirewallStatus := 'Windows Firewall setup failed. Check the inbound rule.';
    Log(FirewallStatus + ' ' + GetExceptionMessage);
    SuppressibleMsgBox('VBAN Stream was installed, but Windows could not configure the inbound rule.' + #13#10#13#10 +
      FirewallName(Exe) + #13#10 + Exe + #13#10 +
      'UDP ' + IntToStr(Port) + ', Private networks, local subnet only.' + #13#10#13#10 +
      'Check Windows Firewall or run setup again with administrator approval.' + #13#10 +
      GetExceptionMessage, mbError, MB_OK, IDOK);
  end;
end;

function GetCustomSetupExitCode: Integer;
begin
  if FirewallFailed then Result := 10 else Result := 0;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  Exe: String;
begin
  if (CurUninstallStep <> usPostUninstall) or not IsAdminInstallMode then Exit;
  Exe := ExpandConstant('{app}\bin\64bit\obs64.exe');
  try
    ApplyFirewallChange(Exe, 0);
  except
    Log('Firewall cleanup failed: ' + GetExceptionMessage);
    SuppressibleMsgBox('Check Windows Firewall for this rule and remove it if no longer needed:' + #13#10#13#10 +
      FirewallName(Exe) + #13#10 + Exe + #13#10#13#10 +
      GetExceptionMessage, mbInformation, MB_OK, IDOK);
  end;
end;
