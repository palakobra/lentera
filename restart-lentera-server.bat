@echo off
setlocal
title Restart Lentera Server
echo ============================================
echo   Restart Lentera Server
echo ============================================
echo.

set "SCRIPT=%~dp0lentera_search.py"
if not exist "%SCRIPT%" (
  echo [!] lentera_search.py tidak ditemukan di folder yang sama dengan file ini.
  pause
  exit /b 1
)

where pythonw >nul 2>&1
if errorlevel 1 (
  echo [!] pythonw tidak ditemukan. Pastikan Python terpasang dan ada di PATH.
  pause
  exit /b 1
)

echo [1/3] Menghentikan server lama ...
powershell -NoProfile -Command "Get-CimInstance Win32_Process | Where-Object { $_.Name -eq 'pythonw.exe' -and $_.CommandLine -like '*lentera_search.py*' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }"
timeout /t 2 /nobreak >nul

echo [2/3] Menjalankan server baru (tanpa jendela) ...
start "" pythonw "%SCRIPT%"
timeout /t 4 /nobreak >nul

echo [3/3] Menguji ...
powershell -NoProfile -Command "try { $null = Invoke-RestMethod 'http://localhost:8888/' -TimeoutSec 5; Write-Host '    Server BERJALAN.' -ForegroundColor Green } catch { Write-Host '    Server TIDAK menjawab. Coba jalankan: python lentera_search.py (untuk melihat error).' -ForegroundColor Red }"
powershell -NoProfile -Command "try { $t = Get-Date; $r = Invoke-RestMethod 'http://localhost:8888/read?fast=1&url=https://en.wikipedia.org/wiki/Larian_Studios' -TimeoutSec 20; $s = [math]::Round(((Get-Date) - $t).TotalSeconds, 1); if ($r.text) { Write-Host ('    Baca halaman OK (' + $s + ' dtk, ' + $r.via + ')') -ForegroundColor Green } else { Write-Host ('    Baca halaman gagal: ' + $r.error) -ForegroundColor Yellow } } catch { Write-Host ('    Tes baca gagal: ' + $_.Exception.Message) -ForegroundColor Red }"
echo.
pause
