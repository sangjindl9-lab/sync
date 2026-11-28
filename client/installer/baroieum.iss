; 바로이음 Windows 설치 파일 (Inno Setup 6)
; 빌드: (client\) flutter build windows --release  →  iscc installer\baroieum.iss
; 설치 위치는 설치 화면에서 바꿀 수 있다. 코드 서명은 docs/release.md 참고.

#define AppName "바로이음"
#define AppVersion "0.1.0"
#define AppExe "baroieum.exe"

[Setup]
AppId={{6C0B0C0A-7E3B-4E0E-9E55-2B1F0E7A61D4}
AppName={#AppName}
AppVersion={#AppVersion}
AppPublisher=EUM Software
DefaultDirName={autopf}\BaroIeum
DefaultGroupName={#AppName}
DisableProgramGroupPage=yes
OutputDir=..\build\installer
OutputBaseFilename=BaroIeum-Setup
Compression=lzma2
SolidCompression=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
WizardStyle=modern
UninstallDisplayName={#AppName}

[Languages]
; Inno Setup 6.3 이상에 포함된 한국어 메시지
Name: "korean"; MessagesFile: "compiler:Languages\Korean.isl"

[Tasks]
Name: "desktopicon"; Description: "바탕화면에 바로가기 만들기"; Flags: unchecked

[Files]
Source: "..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\{#AppName}"; Filename: "{app}\{#AppExe}"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\{#AppExe}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#AppExe}"; Description: "{#AppName} 실행"; Flags: nowait postinstall skipifsilent

; 제거할 때 받은 파일과 사용자가 고른 폴더는 건드리지 않는다.
