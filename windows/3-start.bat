@echo off
rem 3-start.bat - menu for the Frappe environment: start, stop, status, shell, backup, relink apps.
rem Settings come from config\settings.env. Logs and backups go to logs\ and backups\.
setlocal EnableExtensions EnableDelayedExpansion
set "ROOT=%~dp0"
set "WIN_ROOT=%ROOT:~0,-1%"

call "%ROOT%lib\common.bat" :load_settings || goto :fail
call "%ROOT%lib\common.bat" :init_stamp || goto :fail

:menu
echo.
echo ===== Frappe environment: %DISTRO_NAME% ^(bench %BENCH_NAME%, site %SITE_NAME%^) =====
echo   1^) Start  - MariaDB and Redis, then bench in its own window
echo   2^) Stop   - bench, then the services, then the distro
echo   3^) Status - distro, services, bench
echo   4^) Open a shell in the bench folder
echo   5^) Backup - site backup into windows\backups
echo   6^) Relink custom apps
echo   7^) Exit
set "CHOICE="
set /p "CHOICE=Choose 1-7: "
if "%CHOICE%"=="1" call :start
if "%CHOICE%"=="2" call :stop
if "%CHOICE%"=="3" call :status
if "%CHOICE%"=="4" call :shell
if "%CHOICE%"=="5" call :backup
if "%CHOICE%"=="6" call :relink
if "%CHOICE%"=="7" goto :end
goto :menu

rem ---------------------------------------------------------------------------
:require_distro
call "%ROOT%lib\common.bat" :distro_exists
if errorlevel 1 (
    call :L ERROR The distro %DISTRO_NAME% does not exist on this machine.
    call :L INFO Run 2-restore.bat first ^(or 1-build.bat on the build machine^).
    exit /b 1
)
call "%ROOT%lib\common.bat" :find_inside || exit /b 1
exit /b 0

:start
call :require_distro || exit /b 0
call :step start
call :L INFO Starting MariaDB and Redis
wsl.exe -d "%DISTRO_NAME%" -u "%LINUX_USER%" -- bash "%INSIDE%" services start >>"%LOG_FILE%" 2>&1
if errorlevel 1 (
    call :L ERROR The services did not start. See %LOG_FILE%
    exit /b 0
)
call :L INFO Starting bench in its own window. Keep that window open while you work.
start "Frappe bench" wsl.exe -d "%DISTRO_NAME%" -u "%LINUX_USER%" -- bash -lc "cd ~/%BENCH_NAME% && bench start"
call :L INFO Open http://%SITE_NAME%:8000 in your browser. Stop the bench with option 2.
exit /b 0

:stop
call :require_distro || exit /b 0
call :step stop
call :L INFO Stopping bench
wsl.exe -d "%DISTRO_NAME%" -u "%LINUX_USER%" -- bash "%INSIDE%" bench-stop "%WIN_ROOT%" >>"%LOG_FILE%" 2>&1
call :L INFO Stopping the services
wsl.exe -d "%DISTRO_NAME%" -u "%LINUX_USER%" -- bash "%INSIDE%" services stop >>"%LOG_FILE%" 2>&1
call :L INFO Shutting the distro down
wsl.exe --terminate "%DISTRO_NAME%" >>"%LOG_FILE%" 2>&1
exit /b 0

:status
call :require_distro || exit /b 0
call :step status
call :L INFO Distro %DISTRO_NAME% is running - started by this check if it was not
wsl.exe -d "%DISTRO_NAME%" -u "%LINUX_USER%" -- bash "%INSIDE%" services status
wsl.exe -d "%DISTRO_NAME%" -u "%LINUX_USER%" -- bash "%INSIDE%" bench-status "%WIN_ROOT%"
exit /b 0

:shell
call :require_distro || exit /b 0
start "Frappe bench shell" wsl.exe -d "%DISTRO_NAME%" -u "%LINUX_USER%" -- bash -lc "cd ~/%BENCH_NAME% && exec bash -l"
exit /b 0

:backup
call :require_distro || exit /b 0
call :step backup
set "BACKUP_DIR=%ROOT%backups\%STAMP%"
call :L INFO Backing up %SITE_NAME% into %BACKUP_DIR%
wsl.exe -d "%DISTRO_NAME%" -u "%LINUX_USER%" -- bash "%INSIDE%" backup "%WIN_ROOT%" "%BACKUP_DIR%" >>"%LOG_FILE%" 2>&1
if errorlevel 1 (
    call :L ERROR The backup failed. See %LOG_FILE%
    exit /b 0
)
call :L INFO Backup done
exit /b 0

:relink
call :require_distro || exit /b 0
call :step relink
call :L INFO Cloning and linking the custom apps listed in settings.env
wsl.exe -d "%DISTRO_NAME%" -u root -- bash "%INSIDE%" link-apps "%WIN_ROOT%" >>"%LOG_FILE%" 2>&1
if errorlevel 1 (
    call :L ERROR Relinking failed. See %LOG_FILE%
    exit /b 0
)
call :L INFO Relink done
exit /b 0

rem ---------------------------------------------------------------------------
:step
set "STEP=%~1"
call "%ROOT%lib\common.bat" :step %~1
exit /b 0

:L
call "%ROOT%lib\common.bat" :log %*
exit /b 0

:fail
echo ERROR: could not read config\settings.env
pause
exit /b 1

:end
endlocal
exit /b 0
