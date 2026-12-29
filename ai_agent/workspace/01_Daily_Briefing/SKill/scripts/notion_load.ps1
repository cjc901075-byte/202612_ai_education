# Load collected mail + summaries into the Notion database "메일 요약".
# Properties (from the database): 제목[title], 발신자[rich_text], 날짜[date], 요약[rich_text]
# - Skips a row if a page with the same 제목 and 날짜 already exists (safe to re-run).
# - Token / database id come from email.env and are never printed.
param(
    [Parameter(Mandatory = $true)][string]$InboxPath,
    [Parameter(Mandatory = $true)][string]$SummaryPath,
    [string]$EnvPath = 'C:\ai_web\ai_agent\config\email.env',
    [switch]$DryRun
)
$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# ---------- env ----------
$envVars = @{}
foreach ($line in Get-Content -Path $EnvPath -Encoding UTF8) {
    if ($line -match '^\s*([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*?)\s*$') { $envVars[$Matches[1]] = $Matches[2].Trim('"').Trim("'") }
}
$token = $envVars['NOTION_TOKEN']; $db = $envVars['NOTION_DATABASE_ID']
if ($db -match '([0-9a-fA-F]{32})') { $db = $Matches[1] }
$headers = @{ 'Authorization' = "Bearer $token"; 'Notion-Version' = '2022-06-28' }

function Invoke-Notion([string]$method, [string]$path, $bodyObj) {
    $json = $bodyObj | ConvertTo-Json -Depth 20 -Compress
    $bytes = [Text.Encoding]::UTF8.GetBytes($json)
    for ($try = 1; $try -le 3; $try++) {
        try {
            $resp = Invoke-WebRequest -UseBasicParsing -Uri "https://api.notion.com/v1/$path" -Headers $headers -Method $method -ContentType 'application/json; charset=utf-8' -Body $bytes
            return ([Text.Encoding]::UTF8.GetString($resp.RawContentStream.ToArray()) | ConvertFrom-Json)
        } catch {
            $code = 0; try { $code = [int]$_.Exception.Response.StatusCode } catch {}
            if ($code -eq 429 -and $try -lt 3) { Start-Sleep -Seconds 2; continue }
            $msg = $_.Exception.Message
            try { $sr = New-Object IO.StreamReader($_.Exception.Response.GetResponseStream()); $msg += ' ' + $sr.ReadToEnd() } catch {}
            throw ($msg -replace [regex]::Escape($token), '***')
        }
    }
}

# ---------- 수집 결과 파싱 ----------
$text = [IO.File]::ReadAllText($InboxPath, [Text.Encoding]::UTF8)
$mails = @()
foreach ($block in ($text -split "(?m)^=== ")) {
    if ($block -notmatch '^\[\d+\] UID (\d+)') { continue }
    $uid = $Matches[1]
    $date = if ($block -match '(?m)^Date: (.*)$') { $Matches[1].Trim() } else { '' }
    $from = if ($block -match '(?m)^From: (.*)$') { $Matches[1].Trim() } else { '' }
    $subj = if ($block -match '(?m)^Subject: (.*)$') { $Matches[1].Trim() } else { '' }
    $mails += [pscustomobject]@{ Uid = $uid; Date = $date; From = $from; Subject = $subj }
}

$summaries = [IO.File]::ReadAllText($SummaryPath, [Text.Encoding]::UTF8) | ConvertFrom-Json
$missing = @($mails | Where-Object { -not $summaries.($_.Uid) } | ForEach-Object { $_.Uid })
if ($missing.Count) { Write-Output ("ABORT: no summary for UID " + ($missing -join ', ')); exit 3 }

function Format-Sender([string]$f) {
    $f = $f -replace '"', ''
    if ($f -match '^\s*(.*?)\s*<([^>]+)>\s*$') {
        $name = $Matches[1].Trim(); $addr = $Matches[2].Trim()
        if (-not $name -or $name -eq $addr) { return $addr }
        return "$name <$addr>"
    }
    return $f.Trim()
}
function Format-Date([string]$d) {
    $clean = ($d -replace '\s*\([A-Za-z]+\)\s*$', '').Trim()
    $dto = [DateTimeOffset]::Parse($clean, [Globalization.CultureInfo]::InvariantCulture)
    return $dto.ToOffset([TimeSpan]::FromHours(9)).ToString("yyyy-MM-dd'T'HH:mm:ss'+09:00'")
}
function Rt([string]$s) {   # rich_text array, split into 2000-char chunks
    $out = @(); for ($i = 0; $i -lt $s.Length; $i += 2000) { $out += @{ text = @{ content = $s.Substring($i, [Math]::Min(2000, $s.Length - $i)) } } }
    return , $out
}

# ---------- 기록 ----------
$created = 0; $skipped = 0; $failed = 0; $n = 0
foreach ($m in ($mails | Sort-Object { [int64]$_.Uid })) {
    $n++
    $title = $m.Subject; $sender = Format-Sender $m.From; $iso = Format-Date $m.Date; $sum = [string]$summaries.($m.Uid)
    if ($DryRun) { Write-Output ("[{0}] {1} | {2} | {3}" -f $n, $iso, $sender, $title); continue }
    try {
        # 같은 제목을 찾은 뒤, 날짜는 분 단위로 비교 (Notion은 초를 저장하지 않음)
        $exists = Invoke-Notion 'POST' "databases/$db/query" @{
            filter    = @{ property = '제목'; title = @{ equals = $title } }
            page_size = 100
        }
        $want = ([DateTimeOffset]::Parse($iso, [Globalization.CultureInfo]::InvariantCulture)).UtcDateTime.ToString('yyyyMMddHHmm')
        $dup = $false
        foreach ($pg in $exists.results) {
            $ds = $pg.properties.'날짜'.date.start
            if ($ds -and ([DateTimeOffset]::Parse($ds, [Globalization.CultureInfo]::InvariantCulture)).UtcDateTime.ToString('yyyyMMddHHmm') -eq $want) { $dup = $true; break }
        }
        if ($dup) { $skipped++; Write-Output ("[{0}] SKIP (exists) UID {1}" -f $n, $m.Uid); continue }
        $null = Invoke-Notion 'POST' 'pages' @{
            parent     = @{ database_id = $db }
            properties = @{
                '제목'   = @{ title = (Rt $title) }
                '발신자' = @{ rich_text = (Rt $sender) }
                '날짜'   = @{ date = @{ start = $iso } }
                '요약'   = @{ rich_text = (Rt $sum) }
            }
        }
        $created++; Write-Output ("[{0}] OK   UID {1}" -f $n, $m.Uid)
    } catch {
        $failed++; Write-Output ("[{0}] FAIL UID {1} : {2}" -f $n, $m.Uid, $_)
    }
    Start-Sleep -Milliseconds 350   # Notion rate limit (~3 req/s)
}
Write-Output ("DONE total={0} created={1} skipped={2} failed={3}" -f $mails.Count, $created, $skipped, $failed)
