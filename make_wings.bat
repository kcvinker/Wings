@echo off
if exist wings.exe goto DONE
dmd wings\wings_build.d -of=wings.exe
if not %errorlevel% equ 0 goto FAILED
echo wings.exe is compiled successfully! Now you can run your source files with wings!
echo.
echo Do you want to add wings.exe to PATH, so you can use it from any folder?
echo [Y] Yes - add to PATH, shared mode
echo [N] No - use copy mode, copy wings folder into each project
choice /C YN /M "Add to PATH"
if errorlevel 2 goto DONE
if errorlevel 1 goto ADDPATH
goto DONE

:ADDPATH
setx PATH "%PATH%;%~dp0"
echo Added to PATH. Close and reopen cmd, then use: wings C:\AppA\app.d -run
goto DONE

:FAILED
echo Failed to compile wings.exe. Check the errors above.
goto DONE

:DONE