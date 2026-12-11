#ifndef BundleDir
  #error Pass /DBundleDir with the complete Flutter Windows bundle directory.
#endif
#ifndef BuildVersion
  #error Pass /DBuildVersion with the semantic version of AutoLink.
#endif
#ifndef FileVersion
  #error Pass /DFileVersion with the four-part Windows file version.
#endif
#ifndef SetupOutputDir
  #error Pass /DSetupOutputDir with the desired artifact directory.
#endif

[Setup]
AppId={{240F40A2-5F5C-42E9-9894-DA76C6496021}
AppName=AutoLink
AppVersion={#BuildVersion}
AppPublisher=BLxieFox
AppPublisherURL=https://github.com/BLxieFox/AutoLink
AppSupportURL=https://github.com/BLxieFox/AutoLink/issues
AppUpdatesURL=https://github.com/BLxieFox/AutoLink/releases
DefaultDirName={localappdata}\Programs\AutoLink
DefaultGroupName=AutoLink
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0
OutputDir={#SetupOutputDir}
OutputBaseFilename=AutoLink-Setup-{#BuildVersion}-Windows-x64
VersionInfoVersion={#FileVersion}
VersionInfoProductName=AutoLink
UninstallDisplayIcon={app}\autolink.exe
CloseApplications=yes
RestartApplications=no
WizardStyle=modern
Compression=lzma2
SolidCompression=yes
SetupIconFile=..\windows\runner\resources\app_icon.ico

[Tasks]
Name: "desktopicon"; Description: "Create a desktop shortcut"; Flags: unchecked

[Files]
Source: "{#BundleDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{userprograms}\AutoLink"; Filename: "{app}\autolink.exe"; WorkingDir: "{app}"
Name: "{userdesktop}\AutoLink"; Filename: "{app}\autolink.exe"; WorkingDir: "{app}"; Tasks: desktopicon

[Run]
Filename: "{app}\autolink.exe"; Description: "Open AutoLink"; Flags: nowait postinstall skipifsilent

[Code]
procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  StartupCommand, InstalledCommand: String;
begin
  if CurUninstallStep = usPostUninstall then
  begin
    InstalledCommand := '"' + ExpandConstant('{app}\autolink.exe') + '" --hidden';
    if RegQueryStringValue(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Run',
      'AutoLink', StartupCommand) and (CompareText(StartupCommand, InstalledCommand) = 0) then
      RegDeleteValue(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Run', 'AutoLink');
  end;
end;
