# Read-only IMAP reader for the daily mail briefing.
# - Uses EXAMINE (read-only mailbox) and BODY.PEEK (does not mark mail as read).
# - Credentials come from email.env at runtime and are never printed.
param(
    [Parameter(Mandatory = $true)][string]$OutPath,
    [string]$EnvPath = 'C:\ai_web\ai_agent\config\email.env',
    [string]$Since = ((Get-Date).ToString('dd-MMM-yyyy', [Globalization.CultureInfo]::InvariantCulture)),
    [int]$Max = 50
)
$ErrorActionPreference = 'Stop'
$latin = [Text.Encoding]::GetEncoding(28591)

# ---------- env ----------
$envVars = @{}
foreach ($line in Get-Content -Path $EnvPath -Encoding UTF8) {
    if ($line -match '^\s*([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*?)\s*$') {
        $envVars[$Matches[1]] = $Matches[2].Trim('"').Trim("'")
    }
}
$user = $envVars['NAVER_EMAIL']; $pass = $envVars['NAVER_PASSWORD']
if (-not $user -or -not $pass) { throw 'NAVER_EMAIL or NAVER_PASSWORD missing in email.env' }
$server = $envVars['NAVER_IMAP_SERVER']; if (-not $server) { $server = 'imap.naver.com' }
$port = 993
if ($server -match '^(.*):(\d+)$') { $server = $Matches[1]; $port = [int]$Matches[2] }

# ---------- connection ----------
$tcp = New-Object Net.Sockets.TcpClient($server, $port)
$ssl = New-Object Net.Security.SslStream($tcp.GetStream(), $false)
$ssl.AuthenticateAsClient($server)
$ssl.ReadTimeout = 60000
$script:buf = New-Object byte[] 65536; $script:bufLen = 0; $script:bufPos = 0; $script:tagN = 0

function Fill-Buf {
    $script:bufLen = $ssl.Read($script:buf, 0, $script:buf.Length); $script:bufPos = 0
    if ($script:bufLen -le 0) { throw 'connection closed by server' }
}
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

# ---------- MIME helpers ----------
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
    if ($m.Groups[1].Success -and $val -match "^([^']*)'[^']*'(.*)$") {
        try { return [Uri]::UnescapeDataString($Matches[2]) } catch { return $Matches[2] }
    }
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
    $bytes = $null
    if ($c -eq 'base64') {
        try { $bytes = [Convert]::FromBase64String(($body -replace '[^A-Za-z0-9+/=]', '')) } catch { $bytes = $latin.GetBytes($body) }
    } elseif ($c -eq 'quoted-printable') {
        $s = $body -replace "=\r?\n", ''
        $s = [regex]::Replace($s, '=([0-9A-Fa-f]{2})', { param($x) [string][char][Convert]::ToInt32($x.Groups[1].Value, 16) })
        $bytes = $latin.GetBytes($s)
    } else { $bytes = $latin.GetBytes($body) }
    return (Get-Enc $cs).GetString($bytes)
}
function Strip-Html([string]$h) {
    $h = [regex]::Replace($h, '(?is)<(style|script|head)[^>]*>.*?</\1>', '')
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
            for ($i = 1; $i -lt $segs.Count; $i++) {
                if ($segs[$i].StartsWith('--')) { break }
                Walk ($segs[$i] -replace '^\r?\n', '') $state
            }
        }
        return
    }
    $fname = Get-Param $disp 'filename'; if (-not $fname) { $fname = Get-Param $ct 'name' }
    if ($fname -or ($disp -and $disp.Trim().ToLower().StartsWith('attachment'))) {
        [void]$state.Att.Add((Decode-Words $fname)); return
    }
    if ($type -eq 'text/plain' -and -not $state.Plain) { $state.Plain = Decode-Body $body $hd['content-transfer-encoding'] (Get-Param $ct 'charset') }
    elseif ($type -eq 'text/html' -and -not $state.Html) { $state.Html = Strip-Html (Decode-Body $body $hd['content-transfer-encoding'] (Get-Param $ct 'charset')) }
}

# ---------- main ----------
$null = Read-LineBytes   # server greeting
$r = Send-Cmd ('LOGIN ' + (Quote $user) + ' ' + (Quote $pass))
$idOnly = if ($user -match '^([^@]+)@') { $Matches[1] } else { $user }
if (-not $r.Status.StartsWith('OK') -and $idOnly -ne $user) {
    $r = Send-Cmd ('LOGIN ' + (Quote $idOnly) + ' ' + (Quote $pass))
}
# Fallback: SASL PLAIN (some servers treat it differently from LOGIN)
foreach ($u in @($idOnly, $user) | Select-Object -Unique) {
    if ($r.Status.StartsWith('OK')) { break }
    $plain = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("`0$u`0$pass"))
    $r = Send-Cmd "AUTHENTICATE PLAIN $plain"
}
Write-Output ("server=" + $server + ":" + $port)
if (-not $r.Status.StartsWith('OK')) {
    # The server echoes the account ID in its reply: mask it before printing.
    Write-Output ("LOGIN FAIL: " + ($r.Status -replace '"[^"]*"', '"***"')); exit 2
}
Write-Output 'LOGIN OK'

$r = Send-Cmd 'EXAMINE INBOX'
if (-not $r.Status.StartsWith('OK')) { Write-Output ("EXAMINE FAIL: " + $r.Status); exit 3 }

$r = Send-Cmd "UID SEARCH SINCE $Since"
$uids = @()
foreach ($l in $r.Lines) { if ($l -match '^\* SEARCH\s*(.*)$') { $uids += ($Matches[1].Trim() -split '\s+' | Where-Object { $_ }) } }
$uids = @($uids | ForEach-Object { [int64]$_ } | Sort-Object)
$total = $uids.Count
if ($total -gt $Max) { $uids = $uids[($total - $Max)..($total - 1)] }
Write-Output ("FOUND {0} (since {1}), reading {2}" -f $total, $Since, $uids.Count)

$sb = New-Object Text.StringBuilder
[void]$sb.AppendLine("# INBOX since $Since : total $total, shown $($uids.Count)")
$n = 0
foreach ($uid in ($uids | Sort-Object -Descending)) {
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
        [void]$sb.AppendLine("Date: " + $hd['date'])
        [void]$sb.AppendLine("From: " + (Decode-Words $hd['from']))
        [void]$sb.AppendLine("Subject: " + (Decode-Words $hd['subject']))
        if ($state.Att.Count) { [void]$sb.AppendLine("Attachments: " + ($state.Att -join ' | ')) }
        [void]$sb.AppendLine('---')
        [void]$sb.AppendLine($text)
        [void]$sb.AppendLine()
    } catch {
        [void]$sb.AppendLine("=== [$n] UID $uid : parse error " + $_.Exception.Message)
    }
}
try { $null = Send-Cmd 'LOGOUT' } catch {}
$ssl.Dispose(); $tcp.Close()
[IO.File]::WriteAllText($OutPath, $sb.ToString(), (New-Object Text.UTF8Encoding($true)))
Write-Output "WROTE $OutPath"
