param([string]$Day = (Get-Date).ToString('yyyy-MM-dd'))
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$cfg = 'C:\ai_web\ai_agent\config'
function Read-Env($f) { $m = @{}; foreach ($l in Get-Content "$cfg\$f" -Encoding UTF8) { if ($l -match '^\s*([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*?)\s*$') { $m[$Matches[1]] = $Matches[2].Trim('"', "'") } }; $m }
function Invoke-Notion($token, $method, $url, $bodyObj) {
  $h = @{ Authorization = "Bearer $token"; 'Notion-Version' = '2022-06-28' }
  if ($bodyObj) { [byte[]]$b = [Text.Encoding]::UTF8.GetBytes(($bodyObj | ConvertTo-Json -Depth 20 -Compress)); $r = Invoke-WebRequest -Method $method -Uri $url -Headers $h -ContentType 'application/json; charset=utf-8' -Body $b -UseBasicParsing }
  else { $r = Invoke-WebRequest -Method $method -Uri $url -Headers $h -UseBasicParsing }
  (New-Object IO.StreamReader($r.RawContentStream, [Text.Encoding]::UTF8)).ReadToEnd() | ConvertFrom-Json
}
function Get-Text($rt) { ($rt | ForEach-Object { $_.plain_text }) -join '' }

$dayStart = [datetimeoffset]::Parse("$($Day)T00:00:00+09:00"); $dayEnd = $dayStart.AddDays(1)

'== NOTION CALENDAR =='
try {
  $c = Read-Env 'calendar.env'; $cdb = $c['NOTION_CALENDAR_DATABASE_ID']; if (-not $cdb) { $cdb = $c['NOTION_DATABASE_ID'] }
  $from = $dayStart.AddDays(-31).ToString('yyyy-MM-dd')
  $q = @{ filter = @{ and = @(@{ property = '날짜'; date = @{ on_or_after = $from } }, @{ property = '날짜'; date = @{ on_or_before = $Day } }) }; page_size = 100 }
  $rows = (Invoke-Notion $c['NOTION_TOKEN'] 'POST' "https://api.notion.com/v1/databases/$cdb/query" $q).results
  foreach ($p in $rows) {
    $d = $p.properties.'날짜'.date
    $s = [datetimeoffset]::Parse($d.start + $(if ($d.start.Length -eq 10) { 'T00:00:00+09:00' } else { '' }))
    $e = if ($d.end) { [datetimeoffset]::Parse($d.end + $(if ($d.end.Length -eq 10) { 'T23:59:59+09:00' } else { '' })) } elseif ($d.start.Length -eq 10) { $s.AddDays(1).AddSeconds(-1) } else { $s.AddHours(1) }
    if ($s -lt $dayEnd -and $e -ge $dayStart) {
      $kids = Invoke-Notion $c['NOTION_TOKEN'] 'GET' "https://api.notion.com/v1/blocks/$($p.id)/children" $null
      $memo = ($kids.results | ForEach-Object { Get-Text $_.paragraph.rich_text }) -join ' / '
      $att = if ($p.properties.'참석자') { Get-Text $p.properties.'참석자'.rich_text } else { '' }
      "EVENT | $(Get-Text $p.properties.'일정'.title) | $($d.start) ~ $($d.end) | done=$($p.properties.'완료'.checkbox) | att=$att | memo=$memo"
    }
  }
  'NOTION_CALENDAR_OK'
} catch { "NOTION_CALENDAR_FAIL | $($_.Exception.Message)" }

'== GOOGLE CALENDAR =='
"TOKEN_FILE_EXISTS | " + (Test-Path "$cfg\token.json")

'== WEATHER =='
$w = Read-Env 'weather.env'; $k = $w['OPENWEATHER_API_KEY']
foreach ($loc in @(@('서울', 37.5665, 126.9780), @('부산', 35.1796, 129.0756))) {
  try {
    $cur = Invoke-RestMethod -Uri "https://api.openweathermap.org/data/2.5/weather?lat=$($loc[1])&lon=$($loc[2])&units=metric&lang=kr&appid=$k" -TimeoutSec 20
    "CUR | $($loc[0]) | $($cur.weather[0].description) | temp=$($cur.main.temp) | feels=$($cur.main.feels_like) | min=$($cur.main.temp_min) | max=$($cur.main.temp_max) | hum=$($cur.main.humidity) | wind=$($cur.wind.speed)"
    $fc = Invoke-RestMethod -Uri "https://api.openweathermap.org/data/2.5/forecast?lat=$($loc[1])&lon=$($loc[2])&units=metric&lang=kr&appid=$k" -TimeoutSec 20
    foreach ($f in $fc.list) {
      $t = [datetimeoffset]::FromUnixTimeSeconds($f.dt).ToOffset([TimeSpan]::FromHours(9))
      if ($t -lt $dayEnd) { "FC | $($loc[0]) | $($t.ToString('HH:mm')) | $($f.weather[0].description) | temp=$($f.main.temp) | feels=$($f.main.feels_like) | pop=$([math]::Round($f.pop*100))% | hum=$($f.main.humidity) | wind=$($f.wind.speed)" }
    }
    $air = Invoke-RestMethod -Uri "https://api.openweathermap.org/data/2.5/air_pollution?lat=$($loc[1])&lon=$($loc[2])&appid=$k" -TimeoutSec 20
    $a = $air.list[0]; "AIR | $($loc[0]) | aqi=$($a.main.aqi) | pm10=$($a.components.pm10) | pm2_5=$($a.components.pm2_5)"
  } catch { "WEATHER_FAIL | $($loc[0]) | $($_.Exception.Message -replace '[0-9a-f]{32}','<key>')" }
}

'== BRIEFING DB =='
try {
  $b = Read-Env 'briefing.env'
  $q = @{ filter = @{ property = '날짜'; date = @{ equals = $Day } } }
  $ex = (Invoke-Notion $b['NOTION_TOKEN'] 'POST' "https://api.notion.com/v1/databases/$($b['NOTION_DATABASE_ID'])/query" $q).results
  "BRIEF_PAGES_SAME_DAY | $(@($ex).Count)"
  foreach ($p in $ex) { "BRIEF_PAGE | $(Get-Text $p.properties.'제목'.title)" }
  $all = (Invoke-Notion $b['NOTION_TOKEN'] 'POST' "https://api.notion.com/v1/databases/$($b['NOTION_DATABASE_ID'])/query" @{ page_size = 3; sorts = @(@{ property = '날짜'; direction = 'descending' }) }).results
  foreach ($p in $all) { "RECENT | $(Get-Text $p.properties.'제목'.title) | $($p.properties.'날짜'.date.start) | content_len=$((Get-Text $p.properties.'내용'.rich_text).Length)" }
} catch { "BRIEF_DB_FAIL | $($_.Exception.Message)" }
