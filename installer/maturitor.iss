; Instalátor Maturitoru pro Windows (Inno Setup).
; Sestavuje ho GitHub Actions: iscc /DAppVersion=1.0.X /DSourceDir=<Release složka> installer\maturitor.iss
; Instaluje se jen pro aktuálního uživatele, takže nepotřebuje práva správce.

#ifndef AppVersion
  #define AppVersion "1.0.0"
#endif
#ifndef SourceDir
  #define SourceDir "..\build\windows\x64\runner\Release"
#endif

[Setup]
AppId={{6F1B6C2E-3B7A-4C1D-9F2E-8A5D4C3B2A10}
AppName=Maturitor
AppVersion={#AppVersion}
AppPublisher=Maturitor
DefaultDirName={autopf}\Maturitor
DefaultGroupName=Maturitor
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir=..\dist
OutputBaseFilename=Maturitor-Setup
SetupIconFile=..\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\maturitor.exe
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
CloseApplications=yes

[Languages]
Name: "czech"; MessagesFile: "compiler:Languages\Czech.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"

[Files]
Source: "{#SourceDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\Maturitor"; Filename: "{app}\maturitor.exe"
Name: "{group}\{cm:UninstallProgram,Maturitor}"; Filename: "{uninstallexe}"
Name: "{autodesktop}\Maturitor"; Filename: "{app}\maturitor.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\maturitor.exe"; Description: "{cm:LaunchProgram,Maturitor}"; Flags: nowait postinstall skipifsilent
; aktualizace z appky běží s /SILENT → po dokončení appku znovu spustit
Filename: "{app}\maturitor.exe"; Flags: nowait; Check: WizardSilent
