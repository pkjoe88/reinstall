@echo off
REM Launcher for the prepare-and-reinstall GUI.
REM Double-click this file. It starts prepare-and-reinstall-gui.ps1.
REM If the GUI is not running as Administrator, it offers to relaunch elevated.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0prepare-and-reinstall-gui.ps1"
if errorlevel 1 pause
