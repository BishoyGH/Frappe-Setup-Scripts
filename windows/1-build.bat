@echo off
rem 1-build.bat - builds the reference Frappe environment in a WSL 2 distro, one bench per Frappe version
rem in VERSIONS, then exports it to distro\ext4.vhdx so 2-restore.bat can bring it back on another machine.
rem Run as Administrator. Settings come from config\settings.env. Logs go to logs\.
setlocal EnableExtensions EnableDelayedExpansion
set "ROOT=%~dp0"
set "WIN_ROOT=%ROOT:~0,-1%"
set "STEP=start"
set "EXITCODE=0"

call "%ROOT%lib\common.bat" :load_settings || goto :fail
call "%ROOT%lib\common.bat" :init_stamp || goto :fail
echo Frappe portable build - distro %DISTRO_NAME% from Ubuntu %UBUNTU_VERSION%, versions %VERSIONS%

call :step checks
call :L INFO Checking administrator rights and WSL 2
call "%ROOT%lib\common.bat" :check_admin || goto :fail
call "%ROOT%lib\common.bat" :check_wsl || goto :fail
call "%ROOT%lib\common.bat" :ensure_wsl2 || goto :fail

call :step existing-distro
call "%ROOT%lib\common.bat" :distro_exists
if not errorlevel 1 (
    call :L WARN A distro named %DISTRO_NAME% already exists.
    choice /c RS /n /m "Press R to REBUILD it (its contents are deleted) or S to STOP: "
    if errorlevel 2 goto :stopped
    set "CONFIRM="
    set /p "CONFIRM=Type %DISTRO_NAME% to confirm the rebuild: "
    if not "!CONFIRM!"=="%DISTRO_NAME%" goto :stopped
    call :L INFO Unregistering the old distro
    wsl.exe --unregister "%DISTRO_NAME%" >>"%LOG_FILE%" 2>&1 || goto :fail
)

call :step create-distro
call :L INFO Installing %UBUNTU_WSL_NAME% as %DISTRO_NAME% - this downloads the image
wsl.exe --install -d "%UBUNTU_WSL_NAME%" --name "%DISTRO_NAME%" --no-launch >>"%LOG_FILE%" 2>&1
if errorlevel 1 goto :fail
call "%ROOT%lib\common.bat" :distro_exists
if errorlevel 1 (
    call :L ERROR The new distro is not named %DISTRO_NAME%. This WSL version may lack --name. See the Windows docs page.
    goto :fail
)
wsl.exe --set-version "%DISTRO_NAME%" 2 >>"%LOG_FILE%" 2>&1
wsl.exe -d "%DISTRO_NAME%" -u root -- true >>"%LOG_FILE%" 2>&1 || goto :fail
call "%ROOT%lib\common.bat" :find_inside || goto :fail

call :step systemd
call :L INFO Enabling systemd in /etc/wsl.conf
wsl.exe -d "%DISTRO_NAME%" -u root -- bash "%INSIDE%" enable-systemd >>"%LOG_FILE%" 2>&1 || goto :fail
wsl.exe --terminate "%DISTRO_NAME%" >>"%LOG_FILE%" 2>&1
wsl.exe -d "%DISTRO_NAME%" -u root -- true >>"%LOG_FILE%" 2>&1 || goto :fail
timeout /t 5 /nobreak >nul

call :step install-frappe
for %%V in (%VERSIONS:,= %) do (
    call :L INFO Building the %%V bench. install.sh runs unattended; generated passwords are printed once on this screen and are not logged.
    wsl.exe -d "%DISTRO_NAME%" -u root -- bash "%INSIDE%" build "%WIN_ROOT%" %%V || goto :fail
)
call :L INFO install.sh and the app lists finished for every version

call :step warn-git
call :L INFO Checking the apps for changes that are not in git yet
wsl.exe -d "%DISTRO_NAME%" -u root -- bash "%INSIDE%" git-warn "%WIN_ROOT%"

call :step cleanup
call :L INFO Stopping services, removing download caches
wsl.exe -d "%DISTRO_NAME%" -u root -- bash "%INSIDE%" cleanup "%WIN_ROOT%" >>"%LOG_FILE%" 2>&1 || goto :fail
wsl.exe --terminate "%DISTRO_NAME%" >>"%LOG_FILE%" 2>&1

call :step export
call "%ROOT%lib\common.bat" :distro_base_path || goto :fail
set "SRC_VHDX=%DISTRO_BASE%\ext4.vhdx"
if not exist "%SRC_VHDX%" (
    call :L ERROR Cannot find %SRC_VHDX%
    goto :fail
)
if not exist "%ROOT%distro" mkdir "%ROOT%distro"
call :L INFO Copying the virtual disk into distro\ext4.vhdx
copy /Y "%SRC_VHDX%" "%ROOT%distro\ext4.vhdx" >>"%LOG_FILE%" 2>&1 || goto :fail

call :step checksum
call "%ROOT%lib\common.bat" :sha256 "%ROOT%distro\ext4.vhdx" || goto :fail
> "%ROOT%logs\%STAMP%-ext4.vhdx.sha256" echo %HASH% *ext4.vhdx
> "%ROOT%distro\ext4.vhdx.sha256" echo %HASH% *ext4.vhdx
call :L INFO SHA256 %HASH% written to distro\ext4.vhdx.sha256 and logs
call :L INFO Build finished. Copy the whole windows folder to the other machine, then run 2-restore.bat there.
call :L WARN distro\ext4.vhdx holds the build passwords until 2-restore.bat rotates them. Do not share it publicly.
goto :end

:stopped
call :L INFO Stopped. Nothing was changed.
goto :end

:fail
call :L ERROR Build failed at step %STEP%. Details are in %LOG_FILE%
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
