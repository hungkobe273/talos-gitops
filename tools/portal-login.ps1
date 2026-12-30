# portal-login.ps1 - dang nhap captive portal cho host2 tu laptop, khong can man hinh cua host2.
# Chay tren laptop (cung mang voi host2):  powershell -ExecutionPolicy Bypass -File tools\portal-login.ps1
#   -Test   : host2 da co Internet van mo duong va Coc Coc mot lan de thu, roi tu dong lai.
#
# Portal nhan may theo dia chi mang, nen trang dang nhap phai di ra tu host2: ssh mo mot cong SOCKS,
# Coc Coc (ho so rieng) di qua cong do. Script KHONG biet va KHONG luu tai khoan portal: nguoi dung tu nhap,
# hoac de Coc Coc cua ho so rieng nay tu dien neu da bam luu.
# Link trang dang nhap nam trong file ~/.portal-url tren laptop (repo public nen khong ghi o day).
# Khong co file do thi mo $Url va de portal tu chuyen huong.
param(
  [string]$HostName = 'kvm-host2',
  [int]$BootWaitSec = 300,
  [int]$LoginWaitSec = 600,
  [switch]$Test
)
$ErrorActionPreference = 'Stop'
$Url = 'http://connectivitycheck.gstatic.com/generate_204'
$ProfileDir = Join-Path $HOME '.portal-coccoc'
$LoginUrl = $Url
$UrlFile = Join-Path $HOME '.portal-url'
if (Test-Path $UrlFile) {
  $line = "$(Get-Content $UrlFile -TotalCount 1)".Trim()
  if ($line -match '^https?://[^\s"]+$') { $LoginUrl = $line }
  else { Write-Host "CANH BAO: $UrlFile khong chua link hop le, dung link mac dinh" }
}
$SshOpts = @('-T', '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=5')

function Say($m) { Write-Host "$(Get-Date -Format HH:mm:ss) $m" }

# Tra ve ma HTTP nhin tu host2 (204 = co Internet), hoac 'SSH' neu chua ssh vao duoc.
function Get-HostCode {
  $ErrorActionPreference = 'Continue'
  $out = & ssh @SshOpts $HostName "curl -s -o /dev/null -w '%{http_code}' --max-time 8 $Url" 2>$null
  if ($LASTEXITCODE -eq 255) { return 'SSH' }
  return "$out".Trim()
}

function Get-FreePort {
  $l = New-Object System.Net.Sockets.TcpListener ([System.Net.IPAddress]::Loopback, 0)
  $l.Start(); $p = $l.LocalEndpoint.Port; $l.Stop(); return $p
}

function Test-Port($p) {
  $c = New-Object System.Net.Sockets.TcpClient
  try { $c.Connect('127.0.0.1', $p); return $true } catch { return $false } finally { $c.Close() }
}

$CocCoc = @("$env:ProgramFiles\CocCoc\Browser\Application\browser.exe",
            "${env:ProgramFiles(x86)}\CocCoc\Browser\Application\browser.exe",
            "$env:LOCALAPPDATA\CocCoc\Browser\Application\browser.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $CocCoc) { Say 'LOI: khong thay Coc Coc tren laptop'; exit 1 }

# 1. Cho host2 boot xong
$end = (Get-Date).AddSeconds($BootWaitSec); $told = $false
while (($code = Get-HostCode) -eq 'SSH') {
  if ((Get-Date) -ge $end) { Say "LOI: sau $BootWaitSec giay van chua ssh duoc vao $HostName (may da bat chua, laptop cung mang chua?)"; exit 1 }
  if (-not $told) { Say "Chua ssh duoc vao $HostName, dang cho may boot..."; $told = $true }
  Start-Sleep -Seconds 5
}
if ($code -eq '204' -and -not $Test) { Say "$HostName da co Internet, khong can dang nhap portal"; exit 0 }
if ($code -ne '204') { Say "$HostName chua co Internet (HTTP $code), mo trang dang nhap" }

$tunnel = $null; $browser = $null; $ok = $false
try {
  # 2. Duong SOCKS qua host2, cong trong bat ky, chi nghe tren laptop
  $port = Get-FreePort
  $tunnel = Start-Process ssh -PassThru -WindowStyle Hidden -ArgumentList `
    "-N -o BatchMode=yes -o ConnectTimeout=5 -o ExitOnForwardFailure=yes -D 127.0.0.1:$port $HostName"
  $end = (Get-Date).AddSeconds(15)
  while (-not (Test-Port $port)) {
    if ($tunnel.HasExited -or (Get-Date) -ge $end) { throw 'khong mo duoc duong SOCKS qua host2' }
    Start-Sleep -Milliseconds 300
  }

  # 3. Coc Coc ho so rieng, moi truy cap di qua host2
  $browser = Start-Process $CocCoc -PassThru -ArgumentList `
    "--proxy-server=socks5://127.0.0.1:$port --user-data-dir=`"$ProfileDir`" --no-first-run --no-default-browser-check --new-window `"$LoginUrl`""
  if ($Test) { Say 'Thu: da mo Coc Coc qua host2, tu dong sau vai giay'; Start-Sleep -Seconds 6 }
  else { Say 'Dang nhap portal trong cua so Coc Coc vua mo. Script tu dong cua so khi host2 co Internet.' }

  # 4. Cho host2 co Internet
  $end = (Get-Date).AddSeconds($LoginWaitSec)
  while ((Get-Date) -lt $end) {
    if ((Get-HostCode) -eq '204') { $ok = $true; break }
    if ($tunnel.HasExited) { throw 'duong ssh toi host2 bi ngat, chay lai script' }
    Start-Sleep -Seconds 3
  }
  if ($ok -and -not $Test) { Start-Sleep -Seconds 5 }   # de kip bam luu mat khau
}
catch { Say "LOI: $($_.Exception.Message)" }
finally {
  # Chi dong dung hai tien trinh do script nay mo
  if ($browser -and -not $browser.HasExited) {
    [void]$browser.CloseMainWindow()
    if (-not $browser.WaitForExit(5000)) { Say 'Coc Coc chua tu dong, dong tay cua so do giup' }
  }
  if ($tunnel -and -not $tunnel.HasExited) { Stop-Process -Id $tunnel.Id -Force }
}

if (-not $ok) { Say "CHUA DUOC: $HostName van chua co Internet. Chay lai, hoac dang nhap tren man hinh host2"; exit 1 }
Say "XONG: $HostName da co Internet (204)"
Say 'Tunnel toi w3 tu noi lai trong khoang 15 giay (talos-net-precheck)'
exit 0
