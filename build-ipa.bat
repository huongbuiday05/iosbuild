@echo off
rem ================================================================
rem  1-click: push len GitHub -> build .ipa tren macOS (GitHub Actions)
rem           -> tai .ipa ve thu muc dist\
rem  Nhap dup = ban unsigned (Sideloadly / TrollStore).
rem  Ban ky:   build-ipa.bat signed   (can secrets IOS_P12_BASE64, IOS_P12_PASSWORD, IOS_PROFILE_BASE64)
rem  Tuy chon: -NoCommit   -Message "noi dung commit"
rem ================================================================
setlocal
cd /d "%~dp0"
set "METHOD=unsigned"
if /i "%~1"=="signed" (set "METHOD=signed" & shift)
if /i "%~1"=="unsigned" (shift)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0ios-build\build-ipa.ps1" -Method %METHOD% %1 %2 %3 %4
set "RC=%ERRORLEVEL%"
echo.
if "%RC%"=="0" (
  echo Mo thu muc dist...
  start "" "%~dp0dist"
) else (
  echo Build that bai - xem loi o tren.
)
pause
exit /b %RC%
