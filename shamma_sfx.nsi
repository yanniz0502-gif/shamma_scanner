!include "MUI2.nsh"

Name "Shamma Scanner"
OutFile "C:\Users\yanni\Desktop\Shamma_Scanner.exe"
Icon "C:\Users\yanni\Desktop\shamma_scanner\windows\runner\resources\app_icon.ico"
InstallDir "$TEMP\ShammaScanner"
RequestExecutionLevel user
SilentInstall silent

Section
  RMDir /r "$INSTDIR"
  SetOutPath "$INSTDIR"
  File /r "C:\Users\yanni\Desktop\shamma_scanner\build\windows\x64\runner\Release\*.*"
  ExecWait '"$INSTDIR\shamma_scanner.exe"'
  RMDir /r "$INSTDIR"
SectionEnd
