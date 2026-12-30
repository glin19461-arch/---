@echo off
setlocal
pushd "%~dp0" || exit /b 1
set "G="
if defined GODOT_BIN if exist "%GODOT_BIN%" set "G=%GODOT_BIN%"
for %%P in ("%CD%" "%CD%\engine") do (
  for %%F in ("%%~P\Godot_v4*win64_console.exe" "%%~P\godot4.exe" "%%~P\godot.exe" "%%~P\Godot_v4*win64.exe") do if not defined G if exist "%%~fF" set "G=%%~fF"
)
for %%G in (godot4.exe godot.exe) do if not defined G if not "%%~$PATH:G"=="" set "G=%%~$PATH:G"
for %%P in ("%ProgramFiles%\Godot" "C:\Godot" "D:\Godot") do (
  for %%F in ("%%~P\Godot_v4*win64_console.exe" "%%~P\Godot_v4*win64.exe") do if not defined G if exist "%%~fF" set "G=%%~fF"
)
if not defined G (
    echo Godot 4.7.2 not found. Place Godot beside this launcher or set GODOT_BIN.
    goto failed
)
if not exist ".godot\global_script_class_cache.cfg" goto first
if not exist "assets\audio\ferry_return.ogg.import" goto first
goto ready
:first
"%G%" --headless --path "%CD%" --import
if errorlevel 1 goto failed
:ready
if /i "%~1"=="--check" (
    "%G%" --headless --path "%CD%" --quit-after 10
) else (
    "%G%" --path "%CD%"
)
if errorlevel 1 goto failed
popd
exit /b 0
:failed
echo Could not start the game. Check the console above.
if /i not "%~1"=="--check" pause
popd
exit /b 1
