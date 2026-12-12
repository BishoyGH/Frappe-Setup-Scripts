@echo off
rem Shared functions for the Windows portable environment.
rem Call them as:  call "%ROOT%lib\common.bat" :label arguments
rem ROOT (the windows\ folder with a trailing backslash) must be set by the caller.
rem Messages passed to :log must not contain & | < > ( ) ! or quotes.
if "%~1"=="" goto :eof
goto %~1

rem ---------------------------------------------------------------------------
:load_settings
rem Reads config\settings.env into variables of the same name. Comment lines start with #.
set "SETTINGS_FILE=%ROOT%config\settings.env"
if not exist "%SETTINGS_FILE%" (
    echo ERROR: missing %SETTINGS_FILE%
    exit /b 1
)
for /f "usebackq eol=# tokens=1,* delims==" %%A in ("%SETTINGS_FILE%") do set "%%A=%%B"
exit /b 0

rem ---------------------------------------------------------------------------
:init_stamp
rem Sets STAMP (yyyyMMdd-HHmmss) and creates logs\.
for /f "usebackq delims=" %%T in (`powershell -NoProfile -Command "Get-Date -Format yyyyMMdd-HHmmss"`) do set "STAMP=%%T"
if not exist "%ROOT%logs" mkdir "%ROOT%logs"
exit /b 0

rem ---------------------------------------------------------------------------
:step
rem call "%ROOT%lib\common.bat" :step NAME   starts logs\<stamp>-NAME.log and makes it LOG_FILE.
set "STEP_NAME=%~1"
set "LOG_FILE=%ROOT%logs\%STAMP%-%~1.log"
echo [%date% %time%] step %~1 started>>"%LOG_FILE%"
exit /b 0

rem ---------------------------------------------------------------------------
:log
rem call "%ROOT%lib\common.bat" :log LEVEL message   shows the message and appends it to LOG_FILE.
echo [%date% %time%] %*>>"%LOG_FILE%"
echo %*
exit /b 0

rem ---------------------------------------------------------------------------
:check_admin
net session >nul 2>&1
if errorlevel 1 (
    echo ERROR: this script must run as Administrator.
    echo Right-click the file and choose "Run as administrator".
    exit /b 1
)
exit /b 0

rem ---------------------------------------------------------------------------
:check_wsl
rem Stops with instructions when WSL is missing. Never installs WSL itself.
wsl.exe --status >nul 2>&1
if errorlevel 1 (
    echo ERROR: WSL is not installed.
    echo Open PowerShell as Administrator, run:   wsl --install
    echo then reboot, and run this script again.
    exit /b 1
)
exit /b 0

rem ---------------------------------------------------------------------------
:ensure_wsl2
rem Makes WSL 2 the default version. Does nothing when it already is.
wsl.exe --status 2>nul | findstr /i /c:"Default Version: 2" >nul
if errorlevel 1 (
    echo Setting WSL 2 as the default version
    wsl.exe --set-default-version 2
    if errorlevel 1 exit /b 1
)
exit /b 0

rem ---------------------------------------------------------------------------
:distro_exists
rem Exit code 0 when a distro named DISTRO_NAME is registered, 1 when not.
powershell -NoProfile -Command "$n='%DISTRO_NAME%'; if (Get-ChildItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss' -ErrorAction SilentlyContinue | Where-Object { (Get-ItemProperty $_.PSPath).DistributionName -eq $n }) { exit 0 } else { exit 1 }"
exit /b %errorlevel%

rem ---------------------------------------------------------------------------
:distro_base_path
rem Sets DISTRO_BASE to the folder that holds the distro's ext4.vhdx.
set "DISTRO_BASE="
for /f "usebackq delims=" %%P in (`powershell -NoProfile -Command "Get-ChildItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss' | Where-Object { (Get-ItemProperty $_.PSPath).DistributionName -eq '%DISTRO_NAME%' } | ForEach-Object { (Get-ItemProperty $_.PSPath).BasePath }"`) do set "DISTRO_BASE=%%P"
set "DISTRO_BASE=%DISTRO_BASE:\\?\=%"
if "%DISTRO_BASE%"=="" exit /b 1
exit /b 0

rem ---------------------------------------------------------------------------
:find_inside
rem Sets INSIDE to the Linux path of lib\inside.sh. The distro must exist.
set "INSIDE="
for /f "usebackq delims=" %%P in (`wsl.exe -d "%DISTRO_NAME%" -u root -- wslpath -a "%ROOT%lib\inside.sh"`) do set "INSIDE=%%P"
if "%INSIDE%"=="" exit /b 1
exit /b 0

rem ---------------------------------------------------------------------------
:sha256
rem call "%ROOT%lib\common.bat" :sha256 "path"   sets HASH to the SHA256 of the file.
set "HASH="
for /f "usebackq delims=" %%H in (`powershell -NoProfile -Command "(Get-FileHash -Algorithm SHA256 -LiteralPath '%~1').Hash"`) do set "HASH=%%H"
if "%HASH%"=="" exit /b 1
exit /b 0
