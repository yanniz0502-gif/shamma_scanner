!include "MUI2.nsh"

!define APP_VERSION "6.9.18"

Name "Shamma Scanner ${APP_VERSION}"
OutFile "C:\Users\yanni\Desktop\Shamma_Scanner_v${APP_VERSION}.exe"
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
