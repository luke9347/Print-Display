; Installer for Printer Display. Installs for the current user only (no admin prompt), into a
; folder the app can update itself in: %LOCALAPPDATA%\Programs\Printer Display
#ifndef AppBuild
  #define AppBuild "0"
#endif

[Setup]
AppId={{6E3F2A1C-8B4D-4E7A-9C21-5D0B7F3A9E44}
AppName=Printer Display
AppVersion=3.1.{#AppBuild}
AppPublisher=Brian
DefaultDirName={localappdata}\Programs\Printer Display
DefaultGroupName=Printer Display
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
OutputDir=..
OutputBaseFilename=PrinterDisplay-Setup
Compression=lzma2
SolidCompression=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
UninstallDisplayIcon={app}\printer_display.exe
CloseApplications=yes
RestartApplications=no
WizardStyle=modern

[Tasks]
Name: "desktopicon"; Description: "Create a desktop shortcut"; GroupDescription: "Shortcuts:"

[Files]
Source: "..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\Printer Display"; Filename: "{app}\printer_display.exe"
Name: "{group}\Uninstall Printer Display"; Filename: "{uninstallexe}"
Name: "{userdesktop}\Printer Display"; Filename: "{app}\printer_display.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\printer_display.exe"; Description: "Open Printer Display now"; Flags: nowait postinstall skipifsilent
