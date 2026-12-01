@echo off
title Info Lentera Server
echo ============================================
echo   Info Lentera Server
echo ============================================
echo.
powershell -NoProfile -Command "try { $r = Invoke-RestMethod 'http://localhost:8888/' -TimeoutSec 5; Write-Host '  Status : BERJALAN' -ForegroundColor Green; if ($r.capabilities) { $on = @($r.capabilities.PSObject.Properties | Where-Object { $_.Value -eq $true } | ForEach-Object { $_.Name }); if ($on.Count -gt 0) { Write-Host ('  Fitur  : ' + ($on -join ', ')) -ForegroundColor Cyan } } } catch { Write-Host '  Status : TIDAK BERJALAN' -ForegroundColor Red; Write-Host '  Jalankan restart-lentera-server.bat atau setup-lentera-search.bat (Run as administrator).' }"
echo.
echo   Alamat PC untuk diisi di Lentera (Pengaturan - Server PC):
powershell -NoProfile -Command "$ips = Get-NetIPAddress -AddressFamily IPv4 | Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' -and $_.PrefixOrigin -ne 'WellKnown' }; if (-not $ips) { Write-Host '     (IP tidak ditemukan, cek ipconfig)' -ForegroundColor Red } else { foreach ($i in $ips) { Write-Host ('     ' + $i.IPAddress) -ForegroundColor Cyan -NoNewline; Write-Host ('   (' + $i.InterfaceAlias + ')') } }"
echo.
echo   Pakai alamat dari adaptor Wi-Fi/Ethernet yang
echo   satu jaringan dengan HP ^(biasanya 192.168.x.x^).
echo.
echo   Tes di browser PC: http://localhost:8888/search?q=tes^&format=json
echo ============================================
pause
