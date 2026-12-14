!include "MUI2.nsh"

Name "Shamma Scanner"
OutFile "C:\Users\yanni\Desktop\Shamma_Scanner.exe"
InstallDir "$TEMP\ShammaScanner"
RequestExecutionLevel user
SilentInstall silent

Section
  SetOutPath "$INSTDIR"
  File /r "C:\Users\yanni\Desktop\shamma_scanner\build\windows\x64\runner\Release\*.*"
  ExecWait '"$INSTDIR\shamma_scanner.exe"'
  RMDir /r "$INSTDIR"
SectionEnd
