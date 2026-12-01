@echo off
setlocal
title Setup Lentera Search (tanpa Docker)
echo ============================================
echo   Setup Lentera Search (tanpa Docker)
echo ============================================
echo.

net session >nul 2>&1
if errorlevel 1 (
  echo [!] Klik kanan file ini lalu pilih "Run as administrator".
  pause
  exit /b 1
)

set "SCRIPT=%~dp0lentera_search.py"
if not exist "%SCRIPT%" (
  echo [!] File lentera_search.py tidak ditemukan di folder yang sama.
  pause
  exit /b 1
)

where python >nul 2>&1
if errorlevel 1 (
  echo [!] Python belum terpasang atau tidak ada di PATH.
  echo     Pasang dari https://www.python.org/downloads/ dan centang "Add python.exe to PATH".
  pause
  exit /b 1
)

echo [1/5] Memasang library (pencarian, pembaca dokumen, video, suara) ...
echo       Pertama kali bisa beberapa menit.
python -m pip install -U ddgs "markitdown[all]" opencv-python-headless
if errorlevel 1 (
  echo [!] Gagal memasang library utama. Cek koneksi internet dan versi Python ^(minimal 3.10^).
  pause
  exit /b 1
)
python -m pip install -U faster-whisper
if errorlevel 1 (
  echo [i] faster-whisper gagal dipasang: transkrip suara video/audio tidak aktif.
  echo     Fitur lain tetap berjalan.
)
echo       Pembaca halaman web: Trafilatura ...
python -m pip install -U trafilatura
if errorlevel 1 (
  echo [i] Trafilatura gagal dipasang: halaman web tetap dibaca oleh HP.
)
rem Crawl4AI opsional dan tidak dipasang otomatis. Kalau suatu saat mau:
rem   python -m pip install crawl4ai
rem   lalu pasang browser Chromium-nya (python -m playwright install --only-shell chromium)

echo [2/5] Membuat agar berjalan otomatis saat login (tanpa jendela) ...
set "STARTUP=%APPDATA%\Microsoft\Windows\Start Menu\Programs\Startup"
(
echo Set sh = CreateObject("WScript.Shell"^)
echo sh.Run "pythonw ""%SCRIPT%""", 0, False
) > "%STARTUP%\lentera-search.vbs"

echo [3/5] Membuka port 8888 di Windows Firewall (jaringan Private) ...
netsh advfirewall firewall delete rule name="Lentera Search 8888" >nul 2>&1
netsh advfirewall firewall add rule name="Lentera Search 8888" dir=in action=allow protocol=TCP localport=8888 profile=private,domain >nul

echo [4/5] Menjalankan ulang server ...
powershell -NoProfile -Command "Get-CimInstance Win32_Process | Where-Object { $_.Name -eq 'pythonw.exe' -and $_.CommandLine -like '*lentera_search.py*' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }"
timeout /t 2 /nobreak >nul
wscript "%STARTUP%\lentera-search.vbs"

echo [5/5] Menguji pencarian ...
timeout /t 5 /nobreak >nul
powershell -NoProfile -Command "try { $r = Invoke-RestMethod 'http://localhost:8888/search?q=harga+ikan+cupang&format=json' -TimeoutSec 40; if ($r.results.Count -gt 0) { Write-Host ('    OK! ' + $r.results.Count + ' hasil. Contoh: ' + $r.results[0].title) -ForegroundColor Green } else { Write-Host ('    Server jalan, tapi 0 hasil. ' + $r.error) -ForegroundColor Yellow } } catch { Write-Host ('    Tes gagal: ' + $_.Exception.Message) -ForegroundColor Red }"

echo.
echo ============================================
echo   Isi di Lentera (Pengaturan - Server PC):
echo   Alamat PC (IP) :
powershell -NoProfile -Command "$ips = Get-NetIPAddress -AddressFamily IPv4 | Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' -and $_.PrefixOrigin -ne 'WellKnown' }; if (-not $ips) { Write-Host '     (IP tidak ditemukan, cek ipconfig)' -ForegroundColor Red } else { foreach ($i in $ips) { Write-Host ('     ' + $i.IPAddress) -ForegroundColor Cyan -NoNewline; Write-Host ('   (' + $i.InterfaceAlias + ')') } }"
echo.
echo   Pakai alamat dari adaptor Wi-Fi/Ethernet yang
echo   satu jaringan dengan HP ^(biasanya 192.168.x.x^).
echo ============================================
pause
