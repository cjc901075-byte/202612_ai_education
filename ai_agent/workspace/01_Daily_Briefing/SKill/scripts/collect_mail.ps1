# [1단계 수집] 최근 N시간(기본 72시간) 동안 받은 네이버 메일 중
#             Notion 「메일 요약」에 아직 기록되지 않은 메일만 모아 파일로 저장합니다.
# - 읽기 전용: EXAMINE(메일함 읽기 전용) + BODY.PEEK(읽음 표시 안 바뀜)
# - 기록 여부 판단: Notion의 제목 + 날짜(수신 일시, 초 단위)가 같으면 "이미 기록됨"
# - email.env의 계정·토큰 값은 출력하지 않습니다.
param(
    [string]$OutPath = (Join-Path $env:TEMP ('ai_agent_mail\collect_' + (Get-Date -Format 'yyyyMMdd_HHmmss') + '.txt')),
    [string]$EnvPath = 'C:\ai_web\ai_agent\config\email.env',
    [int]$Hours = 72,
    [int]$Max = 300
)
$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$latin = [Text.Encoding]::GetEncoding(28591)
$now = [DateTimeOffset]::Now
$from = $now.AddHours(-$Hours)

# ---------- env ----------
$envVars = @{}
foreach ($line in Get-Content -Path $EnvPath -Encoding UTF8) {
    if ($line -match '^\s*([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*?)\s*$') { $envVars[$Matches[1]] = $Matches[2].Trim('"').Trim("'") }
}
$user = $envVars['NAVER_EMAIL']; $pass = $envVars['NAVER_PASSWORD']
if (-not $user -or -not $pass) { throw 'NAVER_EMAIL or NAVER_PASSWORD missing in email.env' }
$idOnly = if ($user -match '^([^@]+)@') { $Matches[1] } else { $user }
$server = $envVars['NAVER_IMAP_SERVER']; if (-not $server) { $server = 'imap.naver.com' }
$port = 993; if ($server -match '^(.*):(\d+)$') { $server = $Matches[1]; $port = [int]$Matches[2] }
$token = $envVars['NOTION_TOKEN']; $db = $envVars['NOTION_DATABASE_ID']
if ($db -match '([0-9a-fA-F]{32})') { $db = $Matches[1] }
function Mask([string]$s) { $s = $s -replace '"[^"]*"', '"***"'; if ($idOnly) { $s = $s -replace [regex]::Escape($idOnly), '***' }; if ($token) { $s = $s -replace [regex]::Escape($token), '***' }; $s }

# ---------- 날짜 정규화 (메일 Date 헤더 / Notion 날짜 공통) ----------
function Parse-MailDate([string]$d) {
    if (-not $d) { return $null }
    $clean = ($d -replace '\s*\([A-Za-z]+\)\s*$', '').Trim()
    try { return [DateTimeOffset]::Parse($clean, [Globalization.CultureInfo]::InvariantCulture) } catch { return $null }
}
# Notion은 시각을 분 단위로만 저장하므로(초 버림) 분 단위로 비교합니다.
function Key([string]$title, $dto) { $title.Trim() + '|' + $dto.UtcDateTime.ToString('yyyyMMddHHmm') }

# ---------- Notion: 이미 기록된 항목 (최근 N시간 + 여유 1일) ----------
$recorded = New-Object 'System.Collections.Generic.HashSet[string]'
$nh = @{ 'Authorization' = "Bearer $token"; 'Notion-Version' = '2022-06-28' }
$cursor = $null
do {
    $body = @{ page_size = 100; filter = @{ property = '날짜'; date = @{ on_or_after = $from.AddDays(-1).ToString('yyyy-MM-dd') } } }
    if ($cursor) { $body.start_cursor = $cursor }
    $bytes = [Text.Encoding]::UTF8.GetBytes(($body | ConvertTo-Json -Depth 10 -Compress))
    try {
        $resp = Invoke-WebRequest -UseBasicParsing -Uri "https://api.notion.com/v1/databases/$db/query" -Headers $nh -Method Post -ContentType 'application/json; charset=utf-8' -Body $bytes
    } catch { Write-Output ('NOTION ERROR: ' + (Mask $_.Exception.Message)); exit 2 }
    $q = [Text.Encoding]::UTF8.GetString($resp.RawContentStream.ToArray()) | ConvertFrom-Json
    foreach ($pg in $q.results) {
        $t = ($pg.properties.'제목'.title | ForEach-Object { $_.plain_text }) -join ''
        $ds = $pg.properties.'날짜'.date.start
        if ($t -and $ds) { [void]$recorded.Add((Key $t ([DateTimeOffset]::Parse($ds, [Globalization.CultureInfo]::InvariantCulture)))) }
    }
    $cursor = if ($q.has_more) { $q.next_cursor } else { $null }
} while ($cursor)

# ---------- IMAP 연결 ----------
$tcp = New-Object Net.Sockets.TcpClient($server, $port)
$ssl = New-Object Net.Security.SslStream($tcp.GetStream(), $false)
$ssl.AuthenticateAsClient($server); $ssl.ReadTimeout = 60000
$script:buf = New-Object byte[] 65536; $script:bufLen = 0; $script:bufPos = 0; $script:tagN = 0
function Fill-Buf { $script:bufLen = $ssl.Read($script:buf, 0, $script:buf.Length); $script:bufPos = 0; if ($script:bufLen -le 0) { throw 'connection closed by server' } }
function Read-LineBytes {
    $out = New-Object IO.MemoryStream
    while ($true) {
        if ($script:bufPos -ge $script:bufLen) { Fill-Buf }
        $idx = [Array]::IndexOf($script:buf, [byte]10, $script:bufPos, $script:bufLen - $script:bufPos)
        if ($idx -ge 0) { $out.Write($script:buf, $script:bufPos, $idx - $script:bufPos + 1); $script:bufPos = $idx + 1; break }
        $out.Write($script:buf, $script:bufPos, $script:bufLen - $script:bufPos); $script:bufPos = $script:bufLen
    }
    return , $out.ToArray()
}
function Read-Exact([int]$n) {
    $out = New-Object IO.MemoryStream
    while ($n -gt 0) {
        if ($script:bufPos -ge $script:bufLen) { Fill-Buf }
        $take = [Math]::Min($n, $script:bufLen - $script:bufPos)
        $out.Write($script:buf, $script:bufPos, $take); $script:bufPos += $take; $n -= $take
    }
    return , $out.ToArray()
}
function Send-Cmd([string]$cmd) {
    $script:tagN++; $tag = "A$($script:tagN)"
    $bytes = [Text.Encoding]::UTF8.GetBytes("$tag $cmd`r`n"); $ssl.Write($bytes, 0, $bytes.Length); $ssl.Flush()
    $lines = New-Object Collections.ArrayList; $lits = New-Object Collections.ArrayList
    while ($true) {
        $line = $latin.GetString((Read-LineBytes)).TrimEnd("`r", "`n")
        [void]$lines.Add($line)
        if ($line -match '\{(\d+)\}$') { [void]$lits.Add((Read-Exact ([int]$Matches[1]))); continue }
        if ($line.StartsWith("$tag ")) { break }
    }
    return @{ Lines = $lines; Literals = $lits; Status = $line.Substring($tag.Length + 1) }
}
function Quote([string]$s) { '"' + ($s -replace '\\', '\\' -replace '"', '\"') + '"' }

# ---------- MIME ----------
function Get-Enc([string]$cs) {
    if (-not $cs) { return [Text.Encoding]::UTF8 }
    $c = $cs.Trim().ToLower()
    if ($c -in @('ks_c_5601-1987', 'euc-kr', 'cp949', 'ks_c_5601', 'x-windows-949')) { return [Text.Encoding]::GetEncoding(949) }
    try { return [Text.Encoding]::GetEncoding($c) } catch { return [Text.Encoding]::UTF8 }
}
function Get-Param([string]$v, [string]$name) {
    if (-not $v) { return $null }
    $m = [regex]::Match($v, "(?i)(?:^|;)\s*$name(\*)?\s*=\s*(""([^""]*)""|([^;\s]+))")
    if (-not $m.Success) { return $null }
    $val = if ($m.Groups[3].Success) { $m.Groups[3].Value } else { $m.Groups[4].Value }
    if ($m.Groups[1].Success -and $val -match "^([^']*)'[^']*'(.*)$") { try { return [Uri]::UnescapeDataString($Matches[2]) } catch { return $Matches[2] } }
    return $val
}
function Decode-Words([string]$v) {
    if (-not $v) { return '' }
    $v = [regex]::Replace($v, '(\?=)\s+(=\?)', '$1$2')
    $sb = New-Object Text.StringBuilder; $last = 0
    foreach ($m in [regex]::Matches($v, '=\?([^?]+)\?([BbQq])\?([^?]*)\?=')) {
        [void]$sb.Append([Text.Encoding]::UTF8.GetString($latin.GetBytes($v.Substring($last, $m.Index - $last))))
        $enc = Get-Enc $m.Groups[1].Value
        try {
            if ($m.Groups[2].Value -match '[Bb]') { $bytes = [Convert]::FromBase64String($m.Groups[3].Value) }
            else {
                $q = $m.Groups[3].Value -replace '_', ' '
                $q = [regex]::Replace($q, '=([0-9A-Fa-f]{2})', { param($x) [string][char][Convert]::ToInt32($x.Groups[1].Value, 16) })
                $bytes = $latin.GetBytes($q)
            }
            [void]$sb.Append($enc.GetString($bytes))
        } catch { [void]$sb.Append($m.Value) }
        $last = $m.Index + $m.Length
    }
    [void]$sb.Append([Text.Encoding]::UTF8.GetString($latin.GetBytes($v.Substring($last))))
    return $sb.ToString()
}
function Decode-Body([string]$body, [string]$cte, [string]$cs) {
    $c = if ($cte) { $cte.Trim().ToLower() } else { '' }
    if ($c -eq 'base64') { try { $bytes = [Convert]::FromBase64String(($body -replace '[^A-Za-z0-9+/=]', '')) } catch { $bytes = $latin.GetBytes($body) } }
    elseif ($c -eq 'quoted-printable') {
        $s = $body -replace "=\r?\n", ''
        $s = [regex]::Replace($s, '=([0-9A-Fa-f]{2})', { param($x) [string][char][Convert]::ToInt32($x.Groups[1].Value, 16) })
        $bytes = $latin.GetBytes($s)
    } else { $bytes = $latin.GetBytes($body) }
    return (Get-Enc $cs).GetString($bytes)
}
function Strip-Html([string]$h) {
    $h = [regex]::Replace($h, '(?is)<(style|script|head)[^>]*>.*?</\1>', '')
    $h = [regex]::Replace($h, '(?s)<!--.*?-->', '')
    $h = [regex]::Replace($h, '(?i)<br\s*/?>|</(p|div|tr|li|h\d|table)>', "`n")
    $h = [regex]::Replace($h, '(?s)<[^>]+>', '')
    return [Net.WebUtility]::HtmlDecode($h)
}
function Split-Entity([string]$raw) {
    $m = [regex]::Match($raw, "\r?\n\r?\n")
    if (-not $m.Success) { return @($raw, '') }
    return @($raw.Substring(0, $m.Index), $raw.Substring($m.Index + $m.Length))
}
function Parse-Headers([string]$h) {
    $h = [regex]::Replace($h, "\r?\n[ \t]+", ' ')
    $t = @{}
    foreach ($l in ($h -split "\r?\n")) {
        $i = $l.IndexOf(':')
        if ($i -gt 0) { $k = $l.Substring(0, $i).Trim().ToLower(); if (-not $t.ContainsKey($k)) { $t[$k] = $l.Substring($i + 1).Trim() } }
    }
    return $t
}
function Walk([string]$raw, $state) {
    $hb = Split-Entity $raw; $hd = Parse-Headers $hb[0]; $body = $hb[1]
    $ct = if ($hd['content-type']) { $hd['content-type'] } else { 'text/plain' }
    $type = ($ct -split ';')[0].Trim().ToLower()
    $disp = $hd['content-disposition']
    if ($type.StartsWith('multipart/')) {
        $b = Get-Param $ct 'boundary'
        if ($b) {
            $segs = $body -split [regex]::Escape("--$b")
            for ($i = 1; $i -lt $segs.Count; $i++) { if ($segs[$i].StartsWith('--')) { break }; Walk ($segs[$i] -replace '^\r?\n', '') $state }
        }
        return
    }
    $fname = Get-Param $disp 'filename'; if (-not $fname) { $fname = Get-Param $ct 'name' }
    if ($fname -or ($disp -and $disp.Trim().ToLower().StartsWith('attachment'))) { [void]$state.Att.Add((Decode-Words $fname)); return }
    if ($type -eq 'text/plain' -and -not $state.Plain) { $state.Plain = Decode-Body $body $hd['content-transfer-encoding'] (Get-Param $ct 'charset') }
    elseif ($type -eq 'text/html' -and -not $state.Html) { $state.Html = Strip-Html (Decode-Body $body $hd['content-transfer-encoding'] (Get-Param $ct 'charset')) }
}

# ---------- 로그인 ----------
$null = Read-LineBytes
$r = Send-Cmd ('LOGIN ' + (Quote $user) + ' ' + (Quote $pass))
if (-not $r.Status.StartsWith('OK') -and $idOnly -ne $user) { $r = Send-Cmd ('LOGIN ' + (Quote $idOnly) + ' ' + (Quote $pass)) }
if (-not $r.Status.StartsWith('OK')) { Write-Output ('LOGIN FAIL: ' + (Mask $r.Status)); exit 2 }
$r = Send-Cmd 'EXAMINE INBOX'
if (-not $r.Status.StartsWith('OK')) { Write-Output ('EXAMINE FAIL: ' + (Mask $r.Status)); exit 3 }

# ---------- 대상 메일 검색 (기간 전날부터 넉넉히 검색 후 시각으로 거름) ----------
$sinceStr = $from.AddDays(-1).ToString('dd-MMM-yyyy', [Globalization.CultureInfo]::InvariantCulture)
$r = Send-Cmd "UID SEARCH SINCE $sinceStr"
$uids = @()
foreach ($l in $r.Lines) { if ($l -match '^\* SEARCH\s*(.*)$') { $uids += ($Matches[1].Trim() -split '\s+' | Where-Object { $_ }) } }
$uids = @($uids | ForEach-Object { [int64]$_ } | Sort-Object)

# ---------- 헤더만 먼저 읽어 기간·기록 여부 판단 ----------
$inWindow = 0; $already = 0; $targets = @()
foreach ($uid in $uids) {
    $r = Send-Cmd "UID FETCH $uid (BODY.PEEK[HEADER.FIELDS (DATE SUBJECT)])"
    if ($r.Literals.Count -eq 0) { continue }
    $hd = Parse-Headers ($latin.GetString($r.Literals[0]))
    $dto = Parse-MailDate $hd['date']
    if ($dto -and ($dto -lt $from -or $dto -gt $now)) { continue }
    $inWindow++
    $subj = Decode-Words $hd['subject']
    if ($dto -and $recorded.Contains((Key $subj $dto))) { $already++; continue }
    $targets += $uid
}
if ($targets.Count -gt $Max) { $targets = $targets[($targets.Count - $Max)..($targets.Count - 1)] }

# ---------- 미기록 메일 본문 수집 ----------
$sb = New-Object Text.StringBuilder
[void]$sb.AppendLine(("# 수집 기간 {0} ~ {1} (최근 {2}시간) : 기간 내 {3}건, 이미 기록 {4}건, 신규 {5}건" -f $from.ToString('yyyy-MM-dd HH:mm'), $now.ToString('yyyy-MM-dd HH:mm'), $Hours, $inWindow, $already, $targets.Count))
$n = 0
foreach ($uid in $targets) {
    $n++
    try {
        $r = Send-Cmd "UID FETCH $uid (BODY.PEEK[]<0.400000>)"
        if ($r.Literals.Count -eq 0) { [void]$sb.AppendLine("=== [$n] UID $uid : (no data)"); continue }
        $raw = $latin.GetString($r.Literals[0])
        $hd = Parse-Headers (Split-Entity $raw)[0]
        $state = @{ Plain = $null; Html = $null; Att = (New-Object Collections.ArrayList) }
        Walk $raw $state
        $text = if ($state.Plain) { $state.Plain } elseif ($state.Html) { $state.Html } else { '' }
        $text = [regex]::Replace($text, "[ \t\u00A0]+", ' ')
        $text = [regex]::Replace($text, "(\r?\n\s*){3,}", "`n`n").Trim()
        if ($text.Length -gt 3000) { $text = $text.Substring(0, 3000) + ' ...(truncated)' }
        [void]$sb.AppendLine("=== [$n] UID $uid")
        [void]$sb.AppendLine('Date: ' + $hd['date'])
        [void]$sb.AppendLine('From: ' + (Decode-Words $hd['from']))
        [void]$sb.AppendLine('Subject: ' + (Decode-Words $hd['subject']))
        if ($state.Att.Count) { [void]$sb.AppendLine('Attachments: ' + ($state.Att -join ' | ')) }
        [void]$sb.AppendLine('---'); [void]$sb.AppendLine($text); [void]$sb.AppendLine()
    } catch { [void]$sb.AppendLine("=== [$n] UID $uid : parse error " + $_.Exception.Message) }
}
try { $null = Send-Cmd 'LOGOUT' } catch {}
$ssl.Dispose(); $tcp.Close()

$dir = Split-Path -Parent $OutPath; if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force $dir | Out-Null }
[IO.File]::WriteAllText($OutPath, $sb.ToString(), (New-Object Text.UTF8Encoding($true)))
Write-Output ("WINDOW {0} ~ {1}" -f $from.ToString('yyyy-MM-dd HH:mm'), $now.ToString('yyyy-MM-dd HH:mm'))
Write-Output ("IN_WINDOW={0} ALREADY_RECORDED={1} NEW={2}" -f $inWindow, $already, $targets.Count)
Write-Output ("NEW_UIDS=" + ($targets -join ','))
Write-Output ("OUT=" + $OutPath)
