@echo off
if exist wings.exe goto DONE
dmd wings\wings_build.d -of=wings.exe
if not %errorlevel% equ 0 goto FAILED
echo wings.exe is compiled successfully! Now you can run your source files with wings!
set "WINGS_DIR=%~dp0"
powershell -NoProfile -Command "$d=$env:WINGS_DIR.TrimEnd('\'); $p=[Environment]::GetEnvironmentVariable('Path','User'); foreach ($e in $p -split ';') { if ($e.Trim().TrimEnd('\') -ieq $d) { exit 0 } }; exit 1"
if not errorlevel 1 goto ALREADYINPATH
echo.
echo Do you want to add wings.exe to PATH, so you can use it from any folder?
echo [Y] Yes - add to PATH, shared mode
echo [N] No - use copy mode, copy wings folder into each project
choice /C YN /M "Add to PATH"
if errorlevel 2 goto DONE
if errorlevel 1 goto ADDPATH
goto DONE

:ALREADYINPATH
echo wings.exe folder is already in PATH. You can use it from any folder: wings C:\AppA\app.d -run
goto DONE

:ADDPATH
powershell -NoProfile -Command "$d=$env:WINGS_DIR.TrimEnd('\'); $p=[Environment]::GetEnvironmentVariable('Path','User'); foreach ($e in $p -split ';') { if ($e.Trim().TrimEnd('\') -ieq $d) { exit 0 } }; if ($p) { $p=$p.TrimEnd(';')+';'+$env:WINGS_DIR } else { $p=$env:WINGS_DIR }; [Environment]::SetEnvironmentVariable('Path', $p, 'User')"
echo Added to PATH. Close and reopen cmd, then use: wings C:\AppA\app.d -run
goto DONE

:FAILED
echo Failed to compile wings.exe. Check the errors above.
goto DONE

:DONE
