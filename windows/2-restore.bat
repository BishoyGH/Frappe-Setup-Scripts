@echo off
rem 2-restore.bat - brings the environment built by 1-build.bat back on this machine.
rem The virtual disk is registered in place (no copy). The passwords are rotated. Then the app list of
rem every version (windows\apps\<version>.txt) is synced into the benches. Run as Administrator.
rem Settings come from config\settings.env. Logs go to logs\.
setlocal EnableExtensions EnableDelayedExpansion
set "ROOT=%~dp0"
set "WIN_ROOT=%ROOT:~0,-1%"
set "STEP=start"
set "EXITCODE=0"
set "VHDX=%ROOT%distro\ext4.vhdx"
set "SUMFILE=%ROOT%distro\ext4.vhdx.sha256"
set "SETTINGS_FILE=%ROOT%config\settings.env"

call "%ROOT%lib\common.bat" :load_settings || goto :fail
call "%ROOT%lib\common.bat" :init_stamp || goto :fail
echo Frappe portable restore - distro %DISTRO_NAME%

call :step checks
call :L INFO Checking administrator rights and WSL 2
call "%ROOT%lib\common.bat" :check_admin || goto :fail
call "%ROOT%lib\common.bat" :check_wsl || goto :fail
call "%ROOT%lib\common.bat" :ensure_wsl2 || goto :fail

call :step image-check
if not exist "%VHDX%" (
    call :L ERROR Missing %VHDX%. Copy distro\ext4.vhdx from the build machine first.
    goto :fail
)
if not exist "%SUMFILE%" (
    call :L ERROR Missing %SUMFILE%. The checksum file must come with the image.
    goto :fail
)
set "EXPECTED="
for /f "usebackq tokens=1" %%H in ("%SUMFILE%") do set "EXPECTED=%%H"
call "%ROOT%lib\common.bat" :sha256 "%VHDX%" || goto :fail
if /i not "!HASH!"=="!EXPECTED!" (
    call :L ERROR SHA256 does not match distro\ext4.vhdx.sha256. The image is damaged or incomplete. Stopping.
    goto :fail
)
call :L INFO Checksum matches

call :step existing-distro
call "%ROOT%lib\common.bat" :distro_exists
if not errorlevel 1 (
    call :L WARN A distro named %DISTRO_NAME% is already registered.
    choice /c KR /n /m "Press K to KEEP it and only update its settings, or R to REPLACE it: "
    if errorlevel 2 goto :replace
    goto :keep
)
goto :import

:replace
set "CONFIRM="
set /p "CONFIRM=Replacing deletes the existing %DISTRO_NAME%. Type %DISTRO_NAME% to confirm: "
if not "!CONFIRM!"=="%DISTRO_NAME%" (
    call :L INFO Not confirmed. Nothing was changed.
    goto :end
)
call :L INFO Unregistering the existing distro
wsl.exe --unregister "%DISTRO_NAME%" >>"%LOG_FILE%" 2>&1 || goto :fail

:import
call :step import
call :L INFO Registering the image in place - nothing is copied
wsl.exe --import-in-place "%DISTRO_NAME%" "%VHDX%" >>"%LOG_FILE%" 2>&1 || goto :fail
goto :configure

:keep
call :L INFO Keeping the existing distro

:configure
call :step configure
call "%ROOT%lib\common.bat" :find_inside || goto :fail
wsl.exe -d "%DISTRO_NAME%" -u root -- bash "%INSIDE%" configure "%WIN_ROOT%" >>"%LOG_FILE%" 2>&1 || goto :fail
call :L INFO Default user, systemd and the service sudo rule are set
wsl.exe --terminate "%DISTRO_NAME%" >>"%LOG_FILE%" 2>&1
wsl.exe -d "%DISTRO_NAME%" -u root -- systemctl start mariadb redis-server >>"%LOG_FILE%" 2>&1 || goto :fail

call :step rotate-passwords
call :L INFO Rotating the MariaDB root, Administrator and Linux user passwords
rem The prompt writes KEY=value lines to a pipe; the distro reads them from its stdin.
rem Nothing secret is written to a file or to the log.
powershell -NoProfile -ExecutionPolicy Bypass -File "%ROOT%lib\prompt-secret.ps1" -SettingsFile "%SETTINGS_FILE%" | wsl.exe -d "%DISTRO_NAME%" -u root -- bash "%INSIDE%" rotate "%WIN_ROOT%" >>"%LOG_FILE%" 2>&1
if errorlevel 1 (
    call :L ERROR Password rotation failed. The log has the details without any secret.
    goto :fail
)

call :step sync-apps
call :L INFO Syncing the app list of every version: missing apps are fetched, installed and migrated
rem The GitHub token for private repositories is asked once here, hidden, and is never logged.
powershell -NoProfile -ExecutionPolicy Bypass -File "%ROOT%lib\prompt-secret.ps1" -SettingsFile "%SETTINGS_FILE%" -Keys GITHUB_TOKEN -Optional | wsl.exe -d "%DISTRO_NAME%" -u root -- bash "%INSIDE%" sync-all "%WIN_ROOT%" >>"%LOG_FILE%" 2>&1
if errorlevel 1 (
    call :L ERROR Syncing the apps failed. Details are in the log, without any secret.
    goto :fail
)
call :L INFO Restore finished. Start a bench with 3-start.bat.
goto :end

:fail
call :L ERROR Restore failed at step %STEP%. Details are in %LOG_FILE%
set "EXITCODE=1"
goto :end

:end
pause
exit /b %EXITCODE%

rem ---------------------------------------------------------------------------
:step
set "STEP=%~1"
call "%ROOT%lib\common.bat" :step %~1
exit /b 0

:L
call "%ROOT%lib\common.bat" :log %*
exit /b 0
