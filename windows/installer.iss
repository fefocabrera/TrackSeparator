[Setup]
AppId=TrackSeparator.Windows
AppName=Spotify Stem Filter
AppVersion={#AppVersion}
AppPublisher=TrackSeparator
AppPublisherURL=https://github.com/fefocabrera/TrackSeparator
DefaultDirName={localappdata}\Programs\TrackSeparator
DefaultGroupName=Spotify Stem Filter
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
Name: "{group}\Spotify Stem Filter"; Filename: "{app}\Start.cmd"; WorkingDir: "{app}"
Name: "{group}\Guía de Windows"; Filename: "{app}\README.md"

[Run]
Filename: "{app}\Start.cmd"; Description: "Abrir Spotify Stem Filter"; WorkingDir: "{app}"; Flags: shellexec postinstall nowait skipifsilent unchecked

[UninstallDelete]
Type: filesandordirs; Name: "{app}\.venv"
