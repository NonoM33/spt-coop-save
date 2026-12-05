@echo off
title SPT Coop - Rejoindre
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Coop.ps1" -Mode Join
