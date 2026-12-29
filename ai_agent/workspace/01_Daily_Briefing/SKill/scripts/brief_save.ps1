param([string]$Day, [string]$BodyPath, [string]$OneLine)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$m = @{}; foreach ($l in Get-Content 'C:\ai_web\ai_agent\config\briefing.env' -Encoding UTF8) { if ($l -match '^\s*([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*?)\s*$') { $m[$Matches[1]] = $Matches[2].Trim('"', "'") } }
$h = @{ Authorization = "Bearer $($m['NOTION_TOKEN'])"; 'Notion-Version' = '2022-06-28' }
function Invoke-Notion($method, $url, $bodyObj) {
  [byte[]]$b = [Text.Encoding]::UTF8.GetBytes(($bodyObj | ConvertTo-Json -Depth 20 -Compress))
  $r = Invoke-WebRequest -Method $method -Uri $url -Headers $h -ContentType 'application/json; charset=utf-8' -Body $b -UseBasicParsing
  (New-Object IO.StreamReader($r.RawContentStream, [Text.Encoding]::UTF8)).ReadToEnd() | ConvertFrom-Json
}
$db = $m['NOTION_DATABASE_ID']
# 같은 날짜 페이지가 있으면 중단 (중복 생성·덮어쓰기 금지)
$ex = (Invoke-Notion 'POST' "https://api.notion.com/v1/databases/$db/query" @{ filter = @{ property = '날짜'; date = @{ equals = $Day } } }).results
if (@($ex).Count -gt 0) { "SKIP | same-day page exists ($(@($ex).Count))"; exit 0 }

$lines = [IO.File]::ReadAllText($BodyPath, [Text.Encoding]::UTF8).TrimStart([char]0xFEFF) -split "`r?`n" | Select-Object -Skip 1
$blocks = foreach ($ln in $lines) {
  if (-not $ln.Trim()) { continue }
  if ($ln -match '^\d\. ') { @{ object = 'block'; type = 'heading_3'; heading_3 = @{ rich_text = @(@{ type = 'text'; text = @{ content = $ln } }) } } }
  else { @{ object = 'block'; type = 'paragraph'; paragraph = @{ rich_text = @(@{ type = 'text'; text = @{ content = $ln } }) } } }
}
$body = @{
  parent = @{ database_id = $db }
  properties = @{
    '제목' = @{ title = @(@{ text = @{ content = "데일리브리핑 $Day" } }) }
    '날짜' = @{ date = @{ start = $Day } }
    '내용' = @{ rich_text = @(@{ text = @{ content = $OneLine } }) }
  }
  children = @($blocks)
}
$pg = Invoke-Notion 'POST' 'https://api.notion.com/v1/pages' $body
"CREATED | blocks=$(@($blocks).Count)"
$chk = (Invoke-Notion 'POST' "https://api.notion.com/v1/databases/$db/query" @{ filter = @{ property = '날짜'; date = @{ equals = $Day } } }).results
"VERIFY_SAME_DAY_PAGES | $(@($chk).Count)"
