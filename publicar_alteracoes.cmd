@echo off
rem Duplo clique para publicar as alteracoes (fabiole + movequi).
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0publicar_alteracoes.ps1"
set RC=%ERRORLEVEL%
echo.
if not "%RC%"=="0" echo Ocorreu um erro (ver acima). Nada foi enviado depois do erro.
pause
if "%RC%"=="0" if not exist "%~dp0publicar_alteracoes.ps1" (goto) 2>nul & del "%~f0"
