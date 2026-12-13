@echo off
rem 3-start.bat - menu for the Frappe environment. Everyday work happens here: start and stop a bench,
rem status, shell, backup, and the apps of each version (list, add, remove, sync, git work, VS Code).
rem Settings come from config\settings.env, app lists from apps\<version>.txt. Nothing needs hand editing.
rem Logs go to logs\, backups to backups\.
setlocal EnableExtensions EnableDelayedExpansion
set "ROOT=%~dp0"
set "WIN_ROOT=%ROOT:~0,-1%"
set "SETTINGS_FILE=%ROOT%config\settings.env"

call "%ROOT%lib\common.bat" :load_settings || goto :fail_settings
call "%ROOT%lib\common.bat" :init_stamp || goto :fail_settings

:menu
echo.
echo ===== Frappe environment: %DISTRO_NAME%   versions: %VERSIONS% =====
echo   1^) Start a bench      - MariaDB and Redis, then the bench in its own window
echo   2^) Stop a bench       - the bench, then the services and the distro when nothing else runs
echo   3^) Status             - distro, services and every bench
echo   4^) Shell in a bench
echo   5^) Backup a site
echo   6^) Apps               - list, add, remove, sync, git work, VS Code
echo   7^) Git identity       - name and email used for commits
echo   8^) Exit
set "CHOICE="
set /p "CHOICE=Choose 1-8: "
if "%CHOICE%"=="1" call :start
if "%CHOICE%"=="2" call :stop
if "%CHOICE%"=="3" call :status
if "%CHOICE%"=="4" call :shell
if "%CHOICE%"=="5" call :backup
if "%CHOICE%"=="6" call :apps_menu
if "%CHOICE%"=="7" call :git_identity
if "%CHOICE%"=="8" goto :end
goto :menu

rem ---------------------------------------------------------------------------
:start
call :require_distro || exit /b 0
call :pick_version || exit /b 0
call :need_bench || exit /b 0
call :step start-%VER%
if /i "%BENCH_STATE%"=="running" (
    echo The %VER% bench is already running at %BENCH_URL%
    exit /b 0
)
call :L INFO Starting MariaDB and Redis
wsl.exe -d "%DISTRO_NAME%" -u root -- bash "%INSIDE%" services start >>"%LOG_FILE%" 2>&1
if errorlevel 1 (
    echo ERROR: the services did not start. See %LOG_FILE%
    exit /b 0
)
echo Starting the %VER% bench in its own window. Open %BENCH_URL% in your browser when it is ready.
echo Keep that window open while you work. Stop the bench with option 2.
start "Frappe bench %VER%" wsl.exe -d "%DISTRO_NAME%" -u "%LINUX_USER%" -- bash -lc "cd %BENCH_PATH% && exec bench start"
exit /b 0

:stop
call :require_distro || exit /b 0
call :pick_version || exit /b 0
call :step stop-%VER%
call :L INFO Stopping the %VER% bench
wsl.exe -d "%DISTRO_NAME%" -u root -- bash "%INSIDE%" bench-stop "%WIN_ROOT%" %VER% >>"%LOG_FILE%" 2>&1
set "IDLE="
for /f "usebackq delims=" %%I in (`wsl.exe -d "%DISTRO_NAME%" -u root -- bash "%INSIDE%" bench-idle "%WIN_ROOT%"`) do set "IDLE=%%I"
if not "%IDLE%"=="idle" (
    echo Another bench may still be running, so the services and the distro stay up.
    exit /b 0
)
call :L INFO No bench is running: stopping the services and shutting the distro down
wsl.exe -d "%DISTRO_NAME%" -u root -- bash "%INSIDE%" services stop >>"%LOG_FILE%" 2>&1
wsl.exe --terminate "%DISTRO_NAME%" >>"%LOG_FILE%" 2>&1
echo Stopped. The distro is shut down.
exit /b 0

:status
call :require_distro || exit /b 0
echo Distro %DISTRO_NAME%: WSL starts it when a command runs.
wsl.exe -d "%DISTRO_NAME%" -u root -- bash "%INSIDE%" services status
for %%V in (%VERSIONS:,= %) do call :status_one %%V
exit /b 0

:status_one
set "VER=%~1"
call :bench_info
echo %VER%: bench !BENCH_STATE!   address !BENCH_URL!   folder !BENCH_PATH!
exit /b 0

:shell
call :require_distro || exit /b 0
call :pick_version || exit /b 0
call :need_bench || exit /b 0
start "Frappe %VER% shell" wsl.exe -d "%DISTRO_NAME%" -u "%LINUX_USER%" -- bash -lc "cd %BENCH_PATH% && exec bash -l"
exit /b 0

:backup
call :require_distro || exit /b 0
call :pick_version || exit /b 0
call :need_bench || exit /b 0
call :step backup-%VER%
set "BACKUP_DIR=%ROOT%backups\%VER%-%STAMP%"
call :L INFO Checking the apps for changes that are not in git yet
wsl.exe -d "%DISTRO_NAME%" -u root -- bash "%INSIDE%" git-warn "%WIN_ROOT%" %VER%
call :L INFO Backing up the %VER% site into %BACKUP_DIR%
wsl.exe -d "%DISTRO_NAME%" -u root -- bash "%INSIDE%" backup "%WIN_ROOT%" %VER% "%BACKUP_DIR%" >>"%LOG_FILE%" 2>&1
if errorlevel 1 (
    echo ERROR: the backup failed. See %LOG_FILE%
    exit /b 0
)
echo Backup done: %BACKUP_DIR%
exit /b 0

:git_identity
call :require_distro || exit /b 0
set "GNAME="
set /p "GNAME=Name for your commits: "
if "%GNAME%"=="" exit /b 0
set "GMAIL="
set /p "GMAIL=Email for your commits: "
if "%GMAIL%"=="" exit /b 0
wsl.exe -d "%DISTRO_NAME%" -u root -- bash "%INSIDE%" git-identity "%WIN_ROOT%" "%GNAME%" "%GMAIL%"
exit /b 0

rem ---------------------------------------------------------------------------
:apps_menu
echo.
echo ----- Apps -----
echo   1^) List the apps of a version, with git state
echo   2^) Add an app to a version's list, then sync
echo   3^) Remove an app from a version's list (it stays installed)
echo   4^) Sync apps (fetch missing apps, switch branches, install, migrate)
echo   5^) Work on one app (git status, pull, commit, push, VS Code)
echo   6^) Open a bench in VS Code
echo   7^) Back
set "APPCHOICE="
set /p "APPCHOICE=Choose 1-7: "
if "%APPCHOICE%"=="1" call :app_list
if "%APPCHOICE%"=="2" call :app_add
if "%APPCHOICE%"=="3" call :app_remove
if "%APPCHOICE%"=="4" call :app_sync
if "%APPCHOICE%"=="5" call :app_one
if "%APPCHOICE%"=="6" call :bench_vscode
if "%APPCHOICE%"=="7" exit /b 0
goto :apps_menu

:app_list
call :require_distro || exit /b 0
call :pick_version || exit /b 0
wsl.exe -d "%DISTRO_NAME%" -u root -- bash "%INSIDE%" list "%WIN_ROOT%" %VER%
exit /b 0

:app_add
call :require_distro || exit /b 0
call :pick_version || exit /b 0
set "SRC="
set /p "SRC=Git URL of the app (https://github.com/owner/repo.git) or an app name: "
if "%SRC%"=="" exit /b 0
set "BR="
set /p "BR=Branch or tag (Enter for the default branch): "
if "%BR%"=="" (
    wsl.exe -d "%DISTRO_NAME%" -u root -- bash "%INSIDE%" add-app "%WIN_ROOT%" %VER% "%SRC%"
) else (
    wsl.exe -d "%DISTRO_NAME%" -u root -- bash "%INSIDE%" add-app "%WIN_ROOT%" %VER% "%SRC%" "%BR%"
)
if errorlevel 1 (
    echo The app was not added. The message above says why.
    exit /b 0
)
call :app_sync_now
exit /b 0

:app_remove
call :require_distro || exit /b 0
call :pick_version || exit /b 0
wsl.exe -d "%DISTRO_NAME%" -u root -- bash "%INSIDE%" list "%WIN_ROOT%" %VER%
set "NUM="
set /p "NUM=Number of the app to remove from the list (Enter to cancel): "
if "%NUM%"=="" exit /b 0
set "CONFIRM="
set /p "CONFIRM=Type REMOVE to take it off the list. The app stays installed: "
if not "%CONFIRM%"=="REMOVE" (
    echo Not confirmed. Nothing was changed.
    exit /b 0
)
wsl.exe -d "%DISTRO_NAME%" -u root -- bash "%INSIDE%" remove-app "%WIN_ROOT%" %VER% %NUM%
exit /b 0

:app_sync
call :require_distro || exit /b 0
set "WHICH="
set /p "WHICH=Version to sync, or Enter for all versions: "
call :step sync
if "%WHICH%"=="" goto :app_sync_all
set "VER=%WHICH%"
call :check_version || exit /b 0
call :app_sync_now
exit /b 0

:app_sync_all
powershell -NoProfile -ExecutionPolicy Bypass -File "%ROOT%lib\prompt-secret.ps1" -SettingsFile "%SETTINGS_FILE%" -Keys GITHUB_TOKEN -Optional | wsl.exe -d "%DISTRO_NAME%" -u root -- bash "%INSIDE%" sync-all "%WIN_ROOT%" >>"%LOG_FILE%" 2>&1
if errorlevel 1 (
    echo ERROR: syncing failed for at least one version. Details are in %LOG_FILE%
    exit /b 0
)
echo Sync finished for all versions. Details are in %LOG_FILE%
exit /b 0

:app_sync_now
rem Syncs VER. The GitHub token (optional, hidden) goes to the distro on stdin and is never logged.
call :step sync-%VER%
powershell -NoProfile -ExecutionPolicy Bypass -File "%ROOT%lib\prompt-secret.ps1" -SettingsFile "%SETTINGS_FILE%" -Keys GITHUB_TOKEN -Optional | wsl.exe -d "%DISTRO_NAME%" -u root -- bash "%INSIDE%" sync "%WIN_ROOT%" %VER% >>"%LOG_FILE%" 2>&1
if errorlevel 1 (
    echo ERROR: the sync of %VER% failed. Details are in %LOG_FILE%
    exit /b 1
)
echo Sync of %VER% finished. Details are in %LOG_FILE%
exit /b 0

:app_one
call :require_distro || exit /b 0
call :pick_version || exit /b 0
wsl.exe -d "%DISTRO_NAME%" -u root -- bash "%INSIDE%" list "%WIN_ROOT%" %VER%
set "APPNAME="
set /p "APPNAME=App folder name, as shown above (Enter to cancel): "
if "%APPNAME%"=="" exit /b 0
set "OP="
echo   1^) git status    2^) pull    3^) commit all changes    4^) push    5^) open in VS Code
set /p "OP=Choose 1-5: "
if "%OP%"=="1" wsl.exe -d "%DISTRO_NAME%" -u root -- bash "%INSIDE%" app-git "%WIN_ROOT%" %VER% "%APPNAME%" status
if "%OP%"=="2" call :app_remote pull
if "%OP%"=="3" call :app_commit
if "%OP%"=="4" call :app_remote push
if "%OP%"=="5" call :open_vscode
exit /b 0

:app_remote
rem Pulls or pushes APPNAME. The argument is pull or push. The token is asked hidden and sent on stdin.
set "GITOP=%~1"
call :step app-%GITOP%-%APPNAME%
powershell -NoProfile -ExecutionPolicy Bypass -File "%ROOT%lib\prompt-secret.ps1" -SettingsFile "%SETTINGS_FILE%" -Keys GITHUB_TOKEN -Optional | wsl.exe -d "%DISTRO_NAME%" -u root -- bash "%INSIDE%" app-git "%WIN_ROOT%" %VER% "%APPNAME%" %GITOP% >>"%LOG_FILE%" 2>&1
if errorlevel 1 (
    echo ERROR: git %GITOP% of %APPNAME% failed. Details are in %LOG_FILE%
    exit /b 0
)
echo git %GITOP% of %APPNAME% done.
exit /b 0

:app_commit
set "MSG="
set /p "MSG=Commit message (avoid quotes and the characters & | < > ^ ! %%): "
if "%MSG%"=="" exit /b 0
call :step commit-%APPNAME%
wsl.exe -d "%DISTRO_NAME%" -u root -- bash "%INSIDE%" app-git "%WIN_ROOT%" %VER% "%APPNAME%" commit "%MSG%" >>"%LOG_FILE%" 2>&1
if errorlevel 1 (
    echo ERROR: the commit failed. If git asks for an identity, use option 7 of the menu first. See %LOG_FILE%
    exit /b 0
)
echo Committed the changes of %APPNAME%. Option 2 of the app menu pushes them.
exit /b 0

:bench_vscode
call :require_distro || exit /b 0
call :pick_version || exit /b 0
set "APPNAME="
call :open_vscode
exit /b 0

:open_vscode
rem Opens APPNAME, or the whole bench when APPNAME is empty, in VS Code through Remote - WSL.
where code >nul 2>&1
if errorlevel 1 (
    echo ERROR: the code command is not on PATH. In VS Code press Ctrl+Shift+P and run Shell Command: Install code command in PATH.
    exit /b 0
)
call :need_bench || exit /b 0
if "%APPNAME%"=="" (
    set "TARGET=%BENCH_PATH%"
) else (
    set "TARGET=%BENCH_PATH%/apps/%APPNAME%"
)
start "" code --remote wsl+%DISTRO_NAME% "%TARGET%"
exit /b 0

rem ---------------------------------------------------------------------------
:require_distro
call "%ROOT%lib\common.bat" :distro_exists
if errorlevel 1 (
    echo ERROR: the distro %DISTRO_NAME% does not exist on this machine.
    echo Run 2-restore.bat first ^(or 1-build.bat on the build machine^).
    exit /b 1
)
call "%ROOT%lib\common.bat" :find_inside
if errorlevel 1 (
    echo ERROR: could not find lib\inside.sh from the distro.
    exit /b 1
)
exit /b 0

:pick_version
rem Sets VER to the version typed (Enter = DEFAULT_VERSION). Returns 1 when it is not one of VERSIONS.
set "VER="
set /p "VER=Version (%VERSIONS%, Enter for %DEFAULT_VERSION%): "
if "%VER%"=="" set "VER=%DEFAULT_VERSION%"
call :check_version || exit /b 1
exit /b 0

:check_version
echo ,%VERSIONS%,|findstr /i /c:",%VER%," >nul
if errorlevel 1 (
    echo ERROR: %VER% is not in VERSIONS in config\settings.env. Known versions: %VERSIONS%
    exit /b 1
)
exit /b 0

:bench_info
rem Sets BENCH_STATE, BENCH_PATH and BENCH_URL for VER, from inside.sh bench-info.
set "BENCH_STATE="
set "BENCH_PATH="
set "BENCH_URL="
for /f "usebackq tokens=1,* delims==" %%A in (`wsl.exe -d "%DISTRO_NAME%" -u root -- bash "%INSIDE%" bench-info "%WIN_ROOT%" %VER%`) do set "BENCH_%%A=%%B"
if "%BENCH_PATH%"=="" exit /b 1
exit /b 0

:need_bench
call :bench_info
if "%BENCH_STATE%"=="missing" (
    echo ERROR: the %VER% bench is not built on this distro. Build it with 1-build.bat.
    exit /b 1
)
if "%BENCH_PATH%"=="" (
    echo ERROR: could not read the %VER% bench from the distro. See the message above.
    exit /b 1
)
exit /b 0

rem ---------------------------------------------------------------------------
:step
set "STEP=%~1"
call "%ROOT%lib\common.bat" :step %~1
exit /b 0

:L
call "%ROOT%lib\common.bat" :log %*
exit /b 0

:fail_settings
echo ERROR: could not read config\settings.env
pause
exit /b 1

:end
endlocal
exit /b 0
