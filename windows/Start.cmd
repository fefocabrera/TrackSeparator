@echo off
setlocal
cd /d "%~dp0"
if not exist ".venv\Scripts\python.exe" (
    py -3.12-64 -m venv .venv
    if errorlevel 1 goto :failed
)
if exist "VERSION" (
    set /p TRACKSEPARATOR_RELEASE=<VERSION
) else (
    set "TRACKSEPARATOR_RELEASE=source"
)
if not exist ".venv\trackseparator-ready-%TRACKSEPARATOR_RELEASE%" (
    ".venv\Scripts\python.exe" -m pip install --index-url https://download.pytorch.org/whl/cpu torch==2.5.1 torchaudio==2.5.1
    if errorlevel 1 goto :failed
    ".venv\Scripts\python.exe" -m pip install -r requirements.txt
    if errorlevel 1 goto :failed
    type nul > ".venv\trackseparator-ready-%TRACKSEPARATOR_RELEASE%"
)
".venv\Scripts\python.exe" app.py
if errorlevel 1 goto :failed
exit /b 0
:failed
echo.
echo No se pudo iniciar. Revisa el error de arriba y que Python 3.12 x64 este instalado.
pause
exit /b 1
