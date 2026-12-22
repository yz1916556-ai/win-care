@echo off
setlocal
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -ExecutionPolicy RemoteSigned -File "%~dp0WinCare.ps1" -Mode Menu
if errorlevel 1 (
    echo WinCare stopped. Check the error above and read README.md.
    pause
    exit /b 1
)
endlocal
