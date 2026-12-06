#Requires -Version 5.1
<#
  自宅ネットワーク診断（Windows / 読み取り専用）
  - 設定は一切変更しない（読む・測るだけ）
  - 結果はデスクトップの netdiag_YYYYMMDD_HHMM.txt に保存
  - 所要時間の目安：5〜10分（pathping が一番長い）

  実行方法（できれば「管理者として実行」したPowerShellで）:
    cd <このファイルを置いたフォルダ>
    powershell -NoProfile -ExecutionPolicy Bypass -File .\netdiag_windows.ps1

  ※ -ExecutionPolicy Bypass はこの1回の実行だけに効く指定で、PCの設定は変えない。
  ※ 外部への通信：speed.cloudflare.com（速度測定）、api.ipify.org / api6.ipify.org / ipinfo.io（グローバルIP・ISP確認）、
     8.8.8.8 / 1.1.1.1（ping・DNS）。
#>
param(
  [int]$PingCount  = 30,
  [int]$SpeedBytes = 50000000,   # 1回あたり50MB
  [int]$SpeedRuns  = 3,
  [switch]$SkipPathping
)

$ErrorActionPreference = 'Continue'
$ProgressPreference    = 'SilentlyContinue'
$inv   = [Globalization.CultureInfo]::InvariantCulture
$stamp = Get-Date -Format 'yyyyMMdd_HHmm'
$desk  = [Environment]::GetFolderPath('Desktop')
$out   = Join-Path $desk "netdiag_$stamp.txt"
$curl  = Join-Path $env:SystemRoot 'System32\curl.exe'
$S     = [ordered]@{}   # 最後にまとめて出す要約

function W([string]$s = '') { Write-Host $s; Add-Content -Path $out -Value $s -Encoding UTF8 }
function Sec([string]$t)     { W ''; W ('=' * 72); W "■ $t"; W ('=' * 72) }
function Dump($obj)          { if ($null -ne $obj) { W (($obj | Out-String -Width 250).TrimEnd()) } }
function Sub([string]$t)     { W ''; W "--- $t ---" }

function Ping-Stats([string]$target, [int]$n = $PingCount, [int]$size = 32) {
  $p = New-Object System.Net.NetworkInformation.Ping
  $buf = New-Object byte[] $size
  $rtts = New-Object System.Collections.Generic.List[double]; $lost = 0
  for ($i = 0; $i -lt $n; $i++) {
    $r = $null
    try { $r = $p.Send($target, 2000, $buf) } catch {}
    if ($r -and $r.Status -eq 'Success') { $rtts.Add([double]$r.RoundtripTime) } else { $lost++ }
    Start-Sleep -Milliseconds 200
  }
  $o = [ordered]@{ Target = $target; Sent = $n; Recv = $rtts.Count; LossPct = [math]::Round($lost * 100.0 / $n, 1) }
  if ($rtts.Count -gt 0) {
    $avg = ($rtts | Measure-Object -Average).Average
    $sd  = [math]::Sqrt((($rtts | ForEach-Object { ($_ - $avg) * ($_ - $avg) }) | Measure-Object -Sum).Sum / $rtts.Count)
    $jit = 0
    if ($rtts.Count -gt 1) { $d = for ($k = 1; $k -lt $rtts.Count; $k++) { [math]::Abs($rtts[$k] - $rtts[$k - 1]) }; $jit = ($d | Measure-Object -Average).Average }
    $sorted = @($rtts | Sort-Object)
    $o.MinMs = $sorted[0]; $o.AvgMs = [math]::Round($avg, 1); $o.MaxMs = $sorted[-1]
    $o.P95Ms = $sorted[[math]::Min($sorted.Count - 1, [math]::Floor($sorted.Count * 0.95))]
    $o.StdevMs = [math]::Round($sd, 1); $o.JitterMs = [math]::Round($jit, 1)
  }
  [pscustomobject]$o
}

function Test-DF([string]$t, [int]$payload) {
  $p = New-Object System.Net.NetworkInformation.Ping
  $o = New-Object System.Net.NetworkInformation.PingOptions(64, $true)
  $b = New-Object byte[] $payload
  for ($k = 0; $k -lt 3; $k++) {
    try {
      $r = $p.Send($t, 2000, $b, $o)
      if ($r.Status -eq 'Success') { return $true }
      if ($r.Status -eq 'PacketTooBig') { return $false }
    } catch {}
  }
  return $false
}

function Find-PathMtu([string]$t, [int]$overhead = 28, [int]$maxPayload = 1472) {
  $lo = 1000; $hi = $maxPayload
  if (Test-DF $t $hi) { return $hi + $overhead }
  if (-not (Test-DF $t $lo)) { return $null }
  while ($hi - $lo -gt 1) {
    $mid = [int][math]::Floor(($lo + $hi) / 2)
    if (Test-DF $t $mid) { $lo = $mid } else { $hi = $mid }
  }
  return $lo + $overhead
}

function Parse-TcpStats([string[]]$lines) {
  # netstat -s -p tcp の並び順は言語に依らず固定
  $nums = @($lines | ForEach-Object { if ($_ -match '=\s*(\d+)\s*$') { [int64]$matches[1] } })
  if ($nums.Count -lt 8) { return $null }
  [pscustomobject]@{ ActiveOpens = $nums[0]; PassiveOpens = $nums[1]; FailedConnAttempts = $nums[2]; Resets = $nums[3]
                     Current = $nums[4]; SegRecv = $nums[5]; SegSent = $nums[6]; SegRetrans = $nums[7] }
}

# ---------------------------------------------------------------------------
W "自宅ネットワーク診断  $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
W "OS: $((Get-CimInstance Win32_OperatingSystem).Caption) $((Get-CimInstance Win32_OperatingSystem).Version)   管理者: $isAdmin"
W "PC: $((Get-CimInstance Win32_ComputerSystem).Manufacturer) $((Get-CimInstance Win32_ComputerSystem).Model)"

# ===========================================================================
Sec '1. ネットワークアダプタ一覧（リンク速度・ドライバ版/日付）'
$adapters = Get-NetAdapter -ErrorAction SilentlyContinue
Dump ($adapters | Sort-Object Status, Name | Select-Object Name, InterfaceDescription, Status, LinkSpeed, MediaType, PhysicalMediaType,
       DriverProvider, DriverVersionString, @{n = 'DriverDate'; e = { $_.DriverDate } }, MacAddress, ifIndex | Format-Table -AutoSize)

# ===========================================================================
Sec '2. 実際の通信経路（有線/無線の同時有効・どちらを通っているか）'
$route = Find-NetRoute -RemoteIPAddress 8.8.8.8 -ErrorAction SilentlyContinue | Where-Object { $_.NextHop } | Select-Object -First 1
$gw = $route.NextHop; $ifIdx = $route.ifIndex
$activeAd = $adapters | Where-Object ifIndex -eq $ifIdx
W "8.8.8.8 宛の実経路: インターフェース=$($activeAd.Name) [$($activeAd.InterfaceDescription)]  ゲートウェイ=$gw"
$S['実経路'] = "$($activeAd.Name) / $($activeAd.PhysicalMediaType) / $($activeAd.LinkSpeed) / GW=$gw"

$up = $adapters | Where-Object { $_.Status -eq 'Up' -and $_.HardwareInterface }
W "Up の物理アダプタ数: $(@($up).Count)  → $((@($up) | ForEach-Object { "$($_.Name)($($_.PhysicalMediaType))" }) -join ', ')"
$S['Upの物理アダプタ'] = ((@($up) | ForEach-Object { "$($_.Name)($($_.PhysicalMediaType), $($_.LinkSpeed))" }) -join ', ')

Sub 'デフォルトルートとメトリック（IPv4）'
$defs = Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue | ForEach-Object {
  $ifm = (Get-NetIPInterface -InterfaceIndex $_.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue).InterfaceMetric
  [pscustomobject]@{ Interface = $_.InterfaceAlias; NextHop = $_.NextHop; RouteMetric = $_.RouteMetric; IfMetric = $ifm; Total = $_.RouteMetric + $ifm }
}
Dump ($defs | Sort-Object Total | Format-Table -AutoSize)
Sub 'デフォルトルート（IPv6）'
Dump (Get-NetRoute -DestinationPrefix '::/0' -ErrorAction SilentlyContinue | Select-Object InterfaceAlias, NextHop, RouteMetric | Format-Table -AutoSize)

Sub 'プロキシ / VPN（遅さの原因になりがちなので確認だけ）'
Dump (netsh winhttp show proxy)
$ie = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings' -ErrorAction SilentlyContinue
W "ユーザープロキシ: ProxyEnable=$($ie.ProxyEnable) ProxyServer=$($ie.ProxyServer) AutoConfigURL=$($ie.AutoConfigURL)"
Dump ($adapters | Where-Object { $_.Status -eq 'Up' -and -not $_.HardwareInterface } | Select-Object Name, InterfaceDescription | Format-Table -AutoSize)

# ===========================================================================
Sec '3. Wi-Fi 接続状態（SSID・周波数帯・チャネル・リンク速度・電波強度）'
$wlanIf = @(netsh wlan show interfaces 2>&1)
Dump $wlanIf
$myCh = $null
foreach ($l in $wlanIf) { if ($l -match '^\s*(Channel|チャネル)\s*:\s*(\d+)') { $myCh = [int]$matches[2] } }
foreach ($l in $wlanIf) {
  if ($l -match '^\s*(Signal|シグナル)\s*:\s*(\d+)\s*%') { $S['Wi-Fi電波'] = "$($matches[2])%" }
  if ($l -match '^\s*(Receive rate|受信速度).*:\s*([\d\.]+)') { $S['Wi-Fi受信リンク速度'] = "$($matches[2]) Mbps" }
  if ($l -match '^\s*(Transmit rate|送信速度).*:\s*([\d\.]+)') { $S['Wi-Fi送信リンク速度'] = "$($matches[2]) Mbps" }
  if ($l -match '^\s*(Band|帯域)\s*:\s*(.+)$') { $S['Wi-Fi帯域'] = $matches[2].Trim() }
  if ($l -match '^\s*(Radio type|無線の種類)\s*:\s*(.+)$') { $S['Wi-Fi規格'] = $matches[2].Trim() }
}
if ($myCh) { $S['Wi-Fiチャネル'] = $myCh }

Sec '4. 周囲のWi-Fi（チャネル混雑度）'
$nets = @(netsh wlan show networks mode=bssid 2>&1)
$aps = New-Object System.Collections.Generic.List[object]; $ssid = ''; $sig = $null
foreach ($l in $nets) {
  if ($l -match '^SSID\s+\d+\s*:\s*(.*)$') { $ssid = $matches[1] }
  elseif ($l -match '^\s*(Signal|シグナル)\s*:\s*(\d+)\s*%') { $sig = [int]$matches[2] }
  elseif ($l -match '^\s*(Channel|チャネル)\s*:\s*(\d+)') { $aps.Add([pscustomobject]@{ SSID = $ssid; Signal = $sig; Channel = [int]$matches[2] }) }
}
if ($aps.Count -eq 0) {
  W '周囲のAP一覧が取れなかった（Windows 11 は「設定 > プライバシー > 位置情報」がオフだと取れない）。生出力:'
  Dump $nets
} else {
  W "見えているBSSID数: $($aps.Count)"
  Dump ($aps | Group-Object Channel | Sort-Object { [int]$_.Name } | ForEach-Object {
    [pscustomobject]@{ Channel = [int]$_.Name; Band = $(if ([int]$_.Name -le 14) { '2.4GHz' } else { '5/6GHz' }); APs = $_.Count
                       MaxSignal = ($_.Group | Measure-Object Signal -Maximum).Maximum; Mine = $(if ([int]$_.Name -eq $myCh) { '★' } else { '' }) } } | Format-Table -AutoSize)
  if ($myCh) {
    $same = @($aps | Where-Object Channel -eq $myCh).Count
    $ovl  = if ($myCh -le 14) { @($aps | Where-Object { $_.Channel -le 14 -and [math]::Abs($_.Channel - $myCh) -le 4 }).Count } else { $same }
    W "自分のチャネル $myCh : 同一チャネルのBSSID=$same / 干渉範囲(2.4GHzは±4ch)のBSSID=$ovl （自分のAP含む）"
    $S['チャネル混雑'] = "ch$myCh 同一=$same 干渉範囲=$ovl / 全体$($aps.Count)"
  }
  Sub 'BSSID一覧（電波強い順・上位30）'
  Dump ($aps | Sort-Object Signal -Descending | Select-Object -First 30 | Format-Table -AutoSize)
}

# ===========================================================================
Sec '5. TCP統計（測定前スナップショット）'
$tcp4a = @(netstat -s -p tcp); $tcp6a = @(netstat -s -p tcpv6)
$t4a = Parse-TcpStats $tcp4a; $t6a = Parse-TcpStats $tcp6a
Dump $tcp4a

# ===========================================================================
Sec "6. 実効ダウンロード速度（$SpeedRuns 回 × $([math]::Round($SpeedBytes/1e6))MB, speed.cloudflare.com, 単一TCP）"
$speeds = @()
for ($i = 1; $i -le $SpeedRuns; $i++) {
  $r = & $curl -s -o NUL -w "%{speed_download} %{time_total} %{size_download} %{http_code} %{time_connect} %{time_starttransfer}" --max-time 90 "https://speed.cloudflare.com/__down?bytes=$SpeedBytes" 2>&1
  $p = "$r" -split '\s+'
  if ($p.Count -ge 4 -and $p[3] -eq '200') {
    $mbps = [math]::Round([double]::Parse($p[0], $inv) * 8 / 1e6, 1)
    $speeds += $mbps
    W ("  {0}回目: {1,7} Mbps  （{2:N1} MB / {3} 秒, 接続 {4}s, 最初の1バイト {5}s）" -f $i, $mbps, ([double]::Parse($p[2], $inv) / 1e6), $p[1], $p[4], $p[5])
  } else { W "  ${i}回目: 失敗 ($r)" }
  Start-Sleep -Seconds 2
}
if ($speeds.Count) {
  $avg = ($speeds | Measure-Object -Average).Average
  $sd  = [math]::Sqrt((($speeds | ForEach-Object { ($_ - $avg) * ($_ - $avg) }) | Measure-Object -Sum).Sum / $speeds.Count)
  $line = "平均 {0:N1} / 最小 {1} / 最大 {2} / 標準偏差 {3:N1} Mbps（ばらつき {4:N0}%）" -f $avg, ($speeds | Measure-Object -Minimum).Minimum, ($speeds | Measure-Object -Maximum).Maximum, $sd, ($(if ($avg) { $sd / $avg * 100 } else { 0 }))
  W $line; $S['下り速度'] = $line
}

Sec '7. TCP統計（測定後・差分）'
$t4b = Parse-TcpStats @(netstat -s -p tcp); $t6b = Parse-TcpStats @(netstat -s -p tcpv6)
foreach ($pair in @(@('IPv4', $t4a, $t4b), @('IPv6', $t6a, $t6b))) {
  $n, $a, $b = $pair
  if ($a -and $b) {
    $dSent = $b.SegSent - $a.SegSent; $dRe = $b.SegRetrans - $a.SegRetrans
    $rate = if ($dSent -gt 0) { [math]::Round($dRe * 100.0 / $dSent, 2) } else { 0 }
    $cum  = if ($b.SegSent -gt 0) { [math]::Round($b.SegRetrans * 100.0 / $b.SegSent, 2) } else { 0 }
    $msg = "$n 起動以来: 再送 $($b.SegRetrans) / 送信 $($b.SegSent) = $cum%、接続失敗 $($b.FailedConnAttempts)、リセット $($b.Resets)  |  測定中の差分: 再送 $dRe / 送信 $dSent = $rate%、接続失敗 +$($b.FailedConnAttempts - $a.FailedConnAttempts)"
    W $msg; $S["TCP $n"] = $msg
  }
}

# ===========================================================================
Sec "8. ping $PingCount 回（宅内=ゲートウェイ / 宅外=8.8.8.8, 1.1.1.1）"
$pings = @()
foreach ($t in @($gw, '8.8.8.8', '1.1.1.1')) { if ($t) { W "  → $t を測定中..."; $pings += Ping-Stats $t } }
Dump ($pings | Format-Table -AutoSize)
foreach ($p in $pings) { $S["ping $($p.Target)"] = "loss $($p.LossPct)% / avg $($p.AvgMs) / min $($p.MinMs) / max $($p.MaxMs) / p95 $($p.P95Ms) / jitter $($p.JitterMs) ms" }

# ===========================================================================
Sec '9. pathping（どのホップからロスが始まるか）'
if ($SkipPathping) { W '（スキップ）' } else {
  W '  pathping -n -q 50 8.8.8.8 を実行中（数分かかる）...'
  Dump (pathping -n -q 50 -w 1000 8.8.8.8 2>&1)
}

# ===========================================================================
Sec '10. 経路MTU（二分探索, DFビット付きping）'
$ifMtu = (Get-NetIPInterface -InterfaceIndex $ifIdx -AddressFamily IPv4 -ErrorAction SilentlyContinue).NlMtu
W "インターフェースのMTU設定: $ifMtu"
foreach ($t in @('8.8.8.8', '1.1.1.1')) {
  $m = Find-PathMtu $t
  W "  IPv4 経路MTU → $t : $m"
  $S["経路MTU v4 ($t)"] = $m
}
try {
  $m6 = Find-PathMtu '2001:4860:4860::8888' 48 1452
  W "  IPv6 経路MTU → 2001:4860:4860::8888 : $m6"; $S['経路MTU v6'] = $m6
} catch { W "  IPv6 経路MTU: 測定不可 ($_)" }
W '  目安: 1454=PPPoE(フレッツ系) / 1460=IPoE(MAP-E/DS-Lite等のIPv4 over IPv6) / 1500=直結・ケーブル等'

# ===========================================================================
Sec '11. IPv6（グローバルアドレス・外部到達性）'
$v6 = Get-NetIPAddress -AddressFamily IPv6 -ErrorAction SilentlyContinue | Where-Object { $_.IPAddress -match '^[23]' }
Dump ($v6 | Select-Object InterfaceAlias, IPAddress, PrefixLength, PrefixOrigin, SuffixOrigin, AddressState | Format-Table -AutoSize)
$S['IPv6グローバル'] = if ($v6) { ($v6 | Select-Object -ExpandProperty IPAddress -First 1) + " 他$(@($v6).Count)件" } else { 'なし' }
$p6 = Ping-Stats '2001:4860:4860::8888' 10
Dump $p6
$S['IPv6 ping'] = "loss $($p6.LossPct)% avg $($p6.AvgMs) ms"
$ip6 = (& $curl -6 -s --max-time 10 https://api6.ipify.org 2>$null)
$pref = (& $curl -s --max-time 10 https://api64.ipify.org 2>$null)
W "IPv6で外部HTTPS到達: $(if ($ip6) { "OK ($ip6)" } else { 'NG' })"
W "デュアルスタックで優先される側: $pref"
$S['IPv6 HTTPS到達'] = if ($ip6) { 'OK' } else { 'NG' }

# ===========================================================================
Sec '12. グローバルIP・逆引き・ISP'
$ip4 = (& $curl -4 -s --max-time 10 https://api.ipify.org 2>$null)
$ptr = try { [System.Net.Dns]::GetHostEntry($ip4).HostName } catch { '(逆引きなし)' }
W "IPv4グローバル: $ip4"
W "逆引き        : $ptr"
$info4 = (& $curl -s --max-time 10 "https://ipinfo.io/$ip4/json" 2>$null) -join "`n"
W "ipinfo(v4)    : $(($info4 -replace '\s+', ' '))"
if ($ip6) {
  $info6 = (& $curl -s --max-time 10 "https://ipinfo.io/$ip6/json" 2>$null) -join "`n"
  W "ipinfo(v6)    : $(($info6 -replace '\s+', ' '))"
}
$S['グローバルIP/逆引き'] = "$ip4 / $ptr"

# ===========================================================================
Sec '13. DNS解決時間（ルーター/設定DNS vs 1.1.1.1 vs 8.8.8.8）'
$sysDns = @((Get-DnsClientServerAddress -InterfaceIndex $ifIdx -AddressFamily IPv4 -ErrorAction SilentlyContinue).ServerAddresses)
W "PCに設定されているDNS: $($sysDns -join ', ')"
$servers = @($sysDns + @($gw, '1.1.1.1', '8.8.8.8')) | Where-Object { $_ } | Select-Object -Unique
$domains = 'www.google.com', 'www.yahoo.co.jp', 'www.amazon.co.jp', 'www.youtube.com', 'ja.wikipedia.org', 'www.nhk.or.jp', 'www.rakuten.co.jp', 'www.apple.com'
$dnsRes = foreach ($srv in $servers) {
  foreach ($round in 1, 2) {
    $ms = foreach ($d in $domains) {
      try { (Measure-Command { Resolve-DnsName -Name $d -Server $srv -Type A -DnsOnly -NoHostsFile -QuickTimeout -ErrorAction Stop | Out-Null }).TotalMilliseconds }
      catch { -1 }
    }
    $ok = @($ms | Where-Object { $_ -ge 0 } | Sort-Object)
    [pscustomobject]@{ Server = $srv; Round = $(if ($round -eq 1) { '1回目(未キャッシュ寄り)' } else { '2回目(キャッシュ)' })
                       OK = "$($ok.Count)/$($domains.Count)"
                       MedianMs = $(if ($ok.Count) { [math]::Round($ok[[math]::Floor($ok.Count / 2)], 0) } else { '-' })
                       MaxMs = $(if ($ok.Count) { [math]::Round($ok[-1], 0) } else { '-' }) }
  }
}
Dump ($dnsRes | Format-Table -AutoSize)
W '（Resolve-DnsName 自体のオーバーヘッド数ms〜十数msを含む。サーバー間の比較用）'
foreach ($r in $dnsRes | Where-Object Round -like '1*') { $S["DNS $($r.Server)"] = "中央値 $($r.MedianMs) ms / 最大 $($r.MaxMs) ms / 成功 $($r.OK)" }

# ===========================================================================
Sec '14. 直近7日のシステムログ（アダプタのエラー・リンク断・Wi-Fi切断）'
$since = (Get-Date).AddDays(-7)
$sys = Get-WinEvent -FilterHashtable @{ LogName = 'System'; StartTime = $since } -ErrorAction SilentlyContinue |
  Where-Object { $_.ProviderName -match 'NDIS|Tcpip|Dhcp|DNS-Client|WLAN|Netwtw|Netwbw|Netwsw|e1.express|e1[a-z]\d|e2f|rt\d+x64|rtwlan|Realtek|Intel.*(LAN|Ethernet|Wireless)|mrvl|athw|Qualcomm|Killer|bcmw|mtkwl|MediaTek|NetAdapterCx|NetworkProfile|Kernel-Power' }
Sub 'プロバイダ/ID別件数'
Dump ($sys | Group-Object ProviderName, Id | Sort-Object Count -Descending | Select-Object -First 30 | ForEach-Object {
  $f = $_.Group[0]
  [pscustomobject]@{ Count = $_.Count; Provider = $f.ProviderName; Id = $f.Id; Level = $f.LevelDisplayName; Last = ($_.Group | Sort-Object TimeCreated -Descending)[0].TimeCreated
                     Sample = (($f.Message -replace '\s+', ' ') -replace '^(.{0,120}).*$', '$1') } } | Format-Table -AutoSize -Wrap)

$wl = Get-WinEvent -FilterHashtable @{ LogName = 'Microsoft-Windows-WLAN-AutoConfig/Operational'; StartTime = $since } -ErrorAction SilentlyContinue
if ($wl) {
  Sub 'WLAN-AutoConfig（8001=接続 / 8002=接続失敗 / 8003=切断 / 11006等=セキュリティ失敗）'
  Dump ($wl | Group-Object Id | Sort-Object Count -Descending | Select-Object Count, Name | Format-Table -AutoSize)
  Sub '直近の切断(8003) 最大15件'
  Dump ($wl | Where-Object Id -eq 8003 | Select-Object -First 15 | ForEach-Object {
    $reason = (($_.Message -split "`n") | Where-Object { $_ -match 'Reason|理由' } | Select-Object -First 1)
    [pscustomobject]@{ Time = $_.TimeCreated; Reason = "$reason".Trim() } } | Format-Table -AutoSize -Wrap)
  $S['Wi-Fi切断(7日)'] = "$(@($wl | Where-Object Id -eq 8003).Count) 回 / 接続失敗 $(@($wl | Where-Object Id -eq 8002).Count) 回"
}
$S['NW関連ログ(7日)'] = "$(@($sys).Count) 件（うちエラー/警告 $(@($sys | Where-Object { $_.Level -in 1,2,3 }).Count) 件）"

# ===========================================================================
Sec '15. ルーター機種の特定（HTTP GET のみ・ログインはしない）'
if ($gw) {
  $nb = Get-NetNeighbor -IPAddress $gw -ErrorAction SilentlyContinue | Select-Object -First 1
  W "ゲートウェイ $gw のMAC: $($nb.LinkLayerAddress)（先頭6桁=メーカーのOUI）"
  foreach ($url in @("http://$gw/")) {
    Sub "GET $url"
    try {
      $req = [System.Net.HttpWebRequest]::Create($url); $req.Method = 'GET'; $req.Timeout = 6000; $req.AllowAutoRedirect = $false; $req.UserAgent = 'Mozilla/5.0'
      $resp = $null
      try { $resp = $req.GetResponse() } catch [System.Net.WebException] { $resp = $_.Exception.Response }
      if ($resp) {
        W "Status: $([int]$resp.StatusCode) $($resp.StatusDescription)"
        foreach ($h in 'Server', 'WWW-Authenticate', 'Location', 'X-Powered-By') { if ($resp.Headers[$h]) { W "${h}: $($resp.Headers[$h])" } }
        $sr = New-Object System.IO.StreamReader($resp.GetResponseStream()); $body = $sr.ReadToEnd(); $sr.Close(); $resp.Close()
        if ($body -match '(?is)<title[^>]*>(.*?)</title>') { W "Title: $($matches[1].Trim())" }
        $hits = [regex]::Matches($body, '(?i)[^<>"\r\n]{0,40}(model|product|型番|機種|WSR-|WXR-|WN-|Aterm|WG\d|WX\d|Archer|RT-|NVR|PR-|RV-|GE-ONU|RS-|RX-|HGW|Deco|ASUS|NETGEAR|BUFFALO|ELECOM|IO-DATA|TP-Link|YAMAHA|NEC)[^<>"\r\n]{0,40}') |
          ForEach-Object { $_.Value.Trim() } | Select-Object -Unique -First 12
        if ($hits) { W '機種らしき文字列:'; $hits | ForEach-Object { W "  $_" } }
      } else { W '応答なし' }
    } catch { W "エラー: $_" }
  }
  Sub 'UPnP(SSDP)で機器情報を問い合わせ（読み取りのみ）'
  try {
    $udp = New-Object System.Net.Sockets.UdpClient; $udp.Client.ReceiveTimeout = 2500
    $msg = "M-SEARCH * HTTP/1.1`r`nHOST: 239.255.255.250:1900`r`nMAN: `"ssdp:discover`"`r`nMX: 2`r`nST: upnp:rootdevice`r`n`r`n"
    $bytes = [Text.Encoding]::ASCII.GetBytes($msg); [void]$udp.Send($bytes, $bytes.Length, '239.255.255.250', 1900)
    $ep = New-Object System.Net.IPEndPoint([Net.IPAddress]::Any, 0); $locs = @()
    while ($true) { try { $d = $udp.Receive([ref]$ep); $txt = [Text.Encoding]::ASCII.GetString($d); if ($txt -match '(?im)^LOCATION:\s*(\S+)') { $locs += $matches[1] } } catch { break } }
    $udp.Close()
    $locs = $locs | Select-Object -Unique
    if (-not $locs) { W 'UPnP応答なし（UPnPが無効なら正常）' }
    foreach ($l in $locs) {
      try {
        $x = (Invoke-WebRequest -Uri $l -UseBasicParsing -TimeoutSec 5).Content
        $f = foreach ($tag in 'friendlyName', 'manufacturer', 'modelName', 'modelNumber', 'modelDescription') { if ($x -match "<$tag>(.*?)</$tag>") { "$tag=$($matches[1])" } }
        W "  $l → $($f -join ' | ')"
      } catch { W "  $l → 取得失敗" }
    }
  } catch { W "SSDP失敗: $_" }
}

# ===========================================================================
Sec '16. 電源プラン・アダプタ省電力設定'
Dump (powercfg /getactivescheme)
Sub '無線アダプタの省電力モード（現在のプラン, AC/DC）'
$q = powercfg /query SCHEME_CURRENT 19cbb8fa-5279-450e-9fac-8a3d5fedd0c1 12bbebe6-58d6-4636-95bb-3217ef867c1a 2>&1
Dump ($q | Select-String -Pattern 'AC|DC|0x0000000' | ForEach-Object { $_.Line })
W '（0=最大パフォーマンス / 1=低省電力 / 2=中省電力 / 3=最大省電力）'
Sub 'デバイスの電源管理'
Dump (Get-NetAdapterPowerManagement -ErrorAction SilentlyContinue | Where-Object { $_.Name -in $adapters.Name } |
      Select-Object Name, AllowComputerToTurnOffDevice, SelectiveSuspend, DeviceSleepOnDisconnect, WakeOnMagicPacket | Format-Table -AutoSize)
Sub 'アダプタ詳細設定（省電力・速度・帯域・ローミング関連のみ）'
foreach ($a in ($adapters | Where-Object HardwareInterface)) {
  Dump (Get-NetAdapterAdvancedProperty -Name $a.Name -ErrorAction SilentlyContinue |
        Where-Object { $_.DisplayName -match 'Energy|Green|Power|Sav|省電力|節電|Speed|Duplex|速度|Roam|ローミング|Band|帯域|802\.11|MIMO|Throughput|スループット|Wake|ウェイク|Interrupt|Offload|オフロード|Flow|フロー' } |
        Select-Object Name, DisplayName, DisplayValue | Format-Table -AutoSize)
}

# ===========================================================================
Sec '要約（この部分だけでも共有してくれたら分析できる）'
foreach ($k in $S.Keys) { W ("{0,-22}: {1}" -f $k, $S[$k]) }
W ''
W "結果ファイル: $out"
W '※ ファイルにはグローバルIP・MACアドレス・SSIDが含まれるので、共有先に注意。'
