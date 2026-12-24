@echo off
chcp 65001 >nul
title Анализатор параметров МСУ-Т

set "SCRIPT_DIR=%~dp0"
set "CSV_ARG="
if not "%~1"=="" set "CSV_ARG=-CsvPath ""%~1"""

echo ====================================================
echo   Анализатор параметров МСУ-Т (запуск из коробки)
echo ====================================================
echo.

powershell -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT_DIR%msut_analyzer.ps1" %CSV_ARG%
set "RC=%ERRORLEVEL%"

echo.
if "%RC%"=="0" (
    echo Готово. Отчёт сохранён в файл: msut_report.txt
) else (
    echo Возникла ошибка при запуске ^(код %RC%^).
)
echo.
pause
