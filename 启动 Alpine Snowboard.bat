@echo off
cd /d "%~dp0"
if exist "build\windows\AlpineSnowboard.exe" (
  start "" "build\windows\AlpineSnowboard.exe"
) else (
  echo AlpineSnowboard.exe not found. Please run from the project root or open build\windows\AlpineSnowboard.exe directly.
  pause
)
