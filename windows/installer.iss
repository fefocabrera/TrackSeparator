[Setup]
AppId=TrackSeparator.Windows
AppName=Live Track Separator
AppVersion={#AppVersion}
AppPublisher=TrackSeparator
AppPublisherURL=https://github.com/fefocabrera/TrackSeparator
DefaultDirName={localappdata}\Programs\TrackSeparator
DefaultGroupName=Live Track Separator
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0.22000
WizardStyle=modern
Compression=lzma2/fast
SolidCompression=yes
InfoBeforeFile=installer-requirements.txt

[Languages]
Name: "spanish"; MessagesFile: "compiler:Languages\Spanish.isl"

[Files]
Source: "{#Payload}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs

[Icons]
Name: "{group}\Live Track Separator"; Filename: "{app}\Start.cmd"; WorkingDir: "{app}"
Name: "{group}\Guía de Windows"; Filename: "{app}\README.md"

[InstallDelete]
Type: files; Name: "{group}\Spotify Stem Filter.lnk"

[Run]
Filename: "{app}\Start.cmd"; Description: "Abrir Live Track Separator"; WorkingDir: "{app}"; Flags: shellexec postinstall nowait skipifsilent unchecked

[UninstallDelete]
Type: filesandordirs; Name: "{app}\.venv"
