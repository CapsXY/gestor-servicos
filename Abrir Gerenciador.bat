@echo off
rem Abre o Gerenciador de Servicos (pede permissao de administrador)
start "" powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0GerenciadorServicos.ps1"
