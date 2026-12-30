#requires -Version 5.1
<#
.SYNOPSIS
  抓取台灣政府開放資料（警政署全國測速＋各縣市科技執法／區間測速／闖紅燈），
  自動清洗座標、解析拍攝方向角、去除重複點位，產出統一格式的 data/cameras.json。
#>

param(
    [switch]$SkipDownload
)

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir   = Split-Path -Parent $ScriptDir
$RawDir    = Join-Path $RootDir 'data\raw'
$OutDir    = Join-Path $RootDir 'data'
New-Item -ItemType Directory -Force -Path $RawDir | Out-Null

# ---------- Helper: Read text with UTF-8 / Big5 auto-detect ----------
function Read-TextSmart([string]$Path) {
    $bytes = [System.IO.File]::ReadAllBytes($Path)
    if ($bytes.Length -eq 0) { return "" }
    # UTF-8 BOM
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
        return [System.Text.Encoding]::UTF8.GetString($bytes, 3, $bytes.Length - 3)
    }
    $utf8Strict = New-Object System.Text.UTF8Encoding($false, $true)
    try {
        return $utf8Strict.GetString($bytes)
    } catch {
        return [System.Text.Encoding]::GetEncoding(950).GetString($bytes)
    }
}

# ---------- Helper: Parse Lat/Lng from separate or combined fields ----------
function Parse-CoordNumber([string]$Val) {
    if ([string]::IsNullOrWhiteSpace($Val)) { return $null }
    $v = $Val.Trim()
    # DMS format e.g. 24°55'12.3"N
    if ($v -match '(\d+)[°度]\s*(\d+)[\''′分]\s*([\d\.]+)') {
        $deg = [double]$Matches[1]
        $min = [double]$Matches[2]
        $sec = [double]$Matches[3]
        return [math]::Round($deg + $min/60.0 + $sec/3600.0, 6)
    }
    if ($v -match '(\d{2,3}\.\d+)') {
        return [math]::Round([double]$Matches[1], 6)
    }
    return $null
}

function Normalize-TaiwanLatLng($a, $b) {
    if ($null -eq $a -or $null -eq $b) { return $null }
    $x = [double]$a; $y = [double]$b
    # Normal: lat ~ 21..26.5, lng ~ 118..122.5
    if ($x -ge 21.0 -and $x -le 26.8 -and $y -ge 118.0 -and $y -le 122.5) {
        return @{ lat = [math]::Round($x, 6); lng = [math]::Round($y, 6) }
    }
    # Swapped!
    if ($y -ge 21.0 -and $y -le 26.8 -and $x -ge 118.0 -and $x -le 122.5) {
        return @{ lat = [math]::Round($y, 6); lng = [math]::Round($x, 6) }
    }
    return $null
}

function Parse-CombinedCoord([string]$Val) {
    if ([string]::IsNullOrWhiteSpace($Val)) { return $null }
    $nums = @([regex]::Matches($Val, '\d{2,3}\.\d+') | ForEach-Object { [double]$_.Value })
    if ($nums.Count -ge 4) {
        $start = Normalize-TaiwanLatLng $nums[0] $nums[1]
        $end   = Normalize-TaiwanLatLng $nums[2] $nums[3]
        if ($start) {
            return @{ lat = $start.lat; lng = $start.lng; endLat = $(if ($end) { $end.lat } else { $null }); endLng = $(if ($end) { $end.lng } else { $null }) }
        }
    }
    if ($nums.Count -ge 2) {
        $start = Normalize-TaiwanLatLng $nums[0] $nums[1]
        if ($start) {
            return @{ lat = $start.lat; lng = $start.lng; endLat = $null; endLng = $null }
        }
    }
    return $null
}

# ---------- Helper: Direction text -> Bearings (degrees 0=N, 90=E, 180=S, 270=W) ----------
function Parse-Bearings([string]$Dir) {
    if ([string]::IsNullOrWhiteSpace($Dir)) { return @() }
    $d = $Dir.Trim()
    # 1. 雙向／全向／多方向組合（含「往南北」「往東西向」「南向北 北向南」「北向南、東向北」等）一律不限制方向角
    if ($d -match '雙向|全向|各向|四向|兩向|不限|雙方向|往南北|往東西|南北向|東西向|北南向|西東向') {
        return @()
    }
    if ($d -match '[、，,/；;]' -and $d -match '([東南西北][向往到至][東南西北]).*([東南西北][向往到至][東南西北])') {
        return @()
    }
    if (($d -match '南[向往到至]北' -and $d -match '北[向往到至]南') -or ($d -match '東[向往到至]西' -and $d -match '西[向往到至]東')) {
        return @()
    }
    # 2. 對角線方向優先
    if ($d -match '西南[向往到至]東北|往東北(?=$|[\s(（、，,向行上下車道側]|方向)|東北向$') { return @(45) }
    if ($d -match '西北[向往到至]東南|往東南(?=$|[\s(（、，,向行上下車道側]|方向)|東南向$') { return @(135) }
    if ($d -match '東北[向往到至]西南|往西南(?=$|[\s(（、，,向行上下車道側]|方向)|西南向$') { return @(225) }
    if ($d -match '東南[向往到至]西北|往西北(?=$|[\s(（、，,向行上下車道側]|方向)|西北向$') { return @(315) }
    # 3. 單一基本方向（嚴格比對結尾或方向詞，防止「往南崁／往北投／往東勢／往西螺」等地名誤判為方位！）
    if ($d -match '南[向往到至]北|往北(?=$|[\s(（、，,向行上下車道側]|方向)|北上|北行|^北向$|^北$') { return @(0) }
    if ($d -match '西[向往到至]東|往東(?=$|[\s(（、，,向行上下車道側]|方向)|東行|^東向$|^東$') { return @(90) }
    if ($d -match '北[向往到至]南|往南(?=$|[\s(（、，,向行上下車道側]|方向)|南下|南行|^南向$|^南$') { return @(180) }
    if ($d -match '東[向往到至]西|往西(?=$|[\s(（、，,向行上下車道側]|方向)|西行|^西向$|^西$') { return @(270) }
    return @()
}

# ---------- Helper: Parse speed limit integer ----------
function Parse-SpeedLimit([string]$Val) {
    if ([string]::IsNullOrWhiteSpace($Val)) { return $null }
    if ($Val -match '(?<!\d)(25|30|40|50|60|70|80|90|100|110|120)(?!\d)') {
        return [int]$Matches[1]
    }
    return $null
}

# ---------- Helper: Parse enforcement items ----------
function Parse-Items([string]$Val) {
    if ([string]::IsNullOrWhiteSpace($Val)) { return @() }
    $parts = $Val -split '[、，,;/／\n]+' | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' -and $_ -notmatch '^(無|NA|-)$' }
    return @($parts | Select-Object -Unique)
}

# ---------- Helper: Haversine distance (meters) ----------
function Get-DistanceMeters([double]$lat1, [double]$lng1, [double]$lat2, [double]$lng2) {
    $R = 6371000.0
    $dLat = ($lat2 - $lat1) * [Math]::PI / 180.0
    $dLng = ($lng2 - $lng1) * [Math]::PI / 180.0
    $a = [Math]::Sin($dLat/2) * [Math]::Sin($dLat/2) +
         [Math]::Cos($lat1 * [Math]::PI / 180.0) * [Math]::Cos($lat2 * [Math]::PI / 180.0) *
         [Math]::Sin($dLng/2) * [Math]::Sin($dLng/2)
    return $R * 2.0 * [Math]::Atan2([Math]::Sqrt($a), [Math]::Sqrt(1.0 - $a))
}

# ---------- Helper: Pick property from CSV row by regex ----------
function Get-FieldValue($Row, [string[]]$Patterns) {
    foreach ($p in $Patterns) {
        foreach ($prop in $Row.PSObject.Properties) {
            $name = ($prop.Name -replace '^[\uFEFF\s]+', '' -replace '\s+$', '')
            if ($name -match $p) {
                $val = [string]$prop.Value
                if (-not [string]::IsNullOrWhiteSpace($val)) { return $val.Trim() }
            }
        }
    }
    return ""
}

# ---------- Helper: Classify camera type ----------
function Resolve-CameraType([string]$DefaultType, [string]$Address, [string]$Kind, [string[]]$Items, $SpeedLimit = $null) {
    if ($DefaultType -eq 'mobile_laser') { return 'mobile_laser' }
    $itemsStr = ($Items -join ' ')
    $all = "$Address $Kind $itemsStr"
    if ($all -match '移動式|雷射測速|三腳架|紅斑馬') { return 'mobile_laser' }
    if ($all -match '區間測速|區間平均速率') { return 'section_speed' }
    if ($DefaultType -eq 'section_speed') { return 'section_speed' }
    if ($DefaultType -eq 'parking_tech' -or ($all -match '違規停車|違停' -and $all -notmatch '闖紅燈|測速|超速|行人|標線|轉彎')) {
        return 'parking_tech'
    }
    # 來自科技執法資料集的點位，除非純粹只有闖紅燈，否則維持 tech_enforcement
    if ($DefaultType -eq 'tech_enforcement') {
        if ($itemsStr -match '闖紅燈' -and $itemsStr -notmatch '行人|違停|禁行|輕軌|標線|標誌|轉彎|左轉|右轉|逆向|車道|跨線') {
            return 'red_light'
        }
        return 'tech_enforcement'
    }
    # 固定式照相資料集：依實際「取締項目」判斷（避免「型式=測速暨闖紅燈照相執法」把純超速點誤歸類為闖紅燈）
    if (-not [string]::IsNullOrWhiteSpace($itemsStr)) {
        if ($itemsStr -match '不停讓行人|未禮讓行人|違規停車|違停|禁行|輕軌|違規轉彎|違規左轉') {
            return 'tech_enforcement'
        }
        if ($itemsStr -match '闖紅燈') {
            return 'red_light'
        }
        if ($itemsStr -match '超速|測速') {
            return 'speed'
        }
    }
    if ($all -match '科技執法|不停讓行人|未禮讓行人|未依標線|跨越雙白線|違規轉彎|違規左轉|禁行|輕軌') {
        return 'tech_enforcement'
    }
    if ($Address -match '闖紅燈' -or ($Kind -match '闖紅燈' -and $Kind -notmatch '測速暨闖紅燈|闖紅燈及測速|測速及闖紅燈')) {
        return 'red_light'
    }
    return $DefaultType
}

# ---------- Helper: Classify road level (elevated / surface / tunnel / bridge / ramp) ----------
function Resolve-RoadLevel([string]$City, [string]$Address, [string]$Type, $SpeedLimit) {
    $text = "$City $Address"
    if ($text -match '隧道|地下道') { return 'tunnel' }
    # 明確平面／高架橋下／慢車道／橋頭 → 一律歸類為平面，絕不因地址提到「台66線下方」「基隆高架道下」誤判高架！
    if ($Address -match '平面|下方|高架下|高架道下|橋下|下橋墩|慢車道|橋頭|高架橋前|下橋處') { return 'surface' }
    if ($text -match '匝道|連絡道|聯絡道|左轉上國道|右轉上國道|上國道|下國道|入口處|交流道口' -or ($City -match '國道' -and $Type -eq 'red_light')) { return 'ramp' }
    # 非國道的「闖紅燈照相」或一般平面十字路口（非高架上方主線），不應誤判為高架
    if ($City -notmatch '國道' -and $Type -eq 'red_light') { return 'surface' }
    if ($City -notmatch '國道' -and $Address -match '路口|巷口|街口' -and $Address -notmatch '上方|高架道|高架橋上|主線') { return 'surface' }
    # 排除屬於平面支線的 台74甲（彰化東外環）、台61乙（美港公路）、堤頂大道、地方環東路
    if ($text -match '國道|高架|快速道路|快速公路|台61(?!乙)|台64|台65|台66|台68|台72|台74(?!甲)|台76|台78|台82|台84|台86|台88|臺61(?!乙)|臺64|臺65|臺66|臺68|臺72|臺74(?!甲)|臺76|臺78|臺82|臺84|臺86|臺88|市民大道高架|市民高架|建國高架|新生高架|環東大道|環東高架|洲美快速|水源快|環河快|中彰快|五楊|汐五') {
        return 'elevated'
    }
    if ($null -ne $SpeedLimit -and [int]$SpeedLimit -ge 80) { return 'elevated' }
    if ($Address -match '大橋|陸橋|橋上|橋段|高架橋' -and $Address -notmatch '橋下|橋頭') { return 'bridge' }
    return 'surface'
}

# ---------- Helper: Batch fetch ground elevations via Open-Meteo with local cache ----------
function Enrich-Elevations($Cameras, [string]$CachePath) {
    $cache = @{}
    if (Test-Path $CachePath) {
        try {
            $rawCache = Get-Content -Path $CachePath -Encoding UTF8 -Raw | ConvertFrom-Json
            foreach ($p in $rawCache.PSObject.Properties) {
                $cache[$p.Name] = [double]$p.Value
            }
        } catch {}
    }

    # Find coordinates not yet cached
    $missingKeys = New-Object System.Collections.Generic.List[string]
    $missingSeen = @{}
    foreach ($c in $Cameras) {
        $k = ("{0:F4},{1:F4}" -f [double]$c.lat, [double]$c.lng)
        if (-not $cache.ContainsKey($k) -and -not $missingSeen.ContainsKey($k)) {
            $missingSeen[$k] = $true
            [void]$missingKeys.Add($k)
        }
    }

    if ($missingKeys.Count -gt 0) {
        Write-Host "透過 OpenTopoData (SRTM30m) 批次補齊 $($missingKeys.Count) 組座標的地表海拔高度..." -ForegroundColor Cyan
        $batchSize = 100
        $fetched = 0
        $utf8NoBom = New-Object System.Text.UTF8Encoding($false)

        for ($i = 0; $i -lt $missingKeys.Count; $i += $batchSize) {
            $end = [Math]::Min($i + $batchSize - 1, $missingKeys.Count - 1)
            $batch = $missingKeys.GetRange($i, $end - $i + 1)
            $locParam = ($batch -join '|')
            $url = "https://api.opentopodata.org/v1/srtm30m?locations=$locParam"
            $ok = $false
            for ($attempt = 1; $attempt -le 3 -and -not $ok; $attempt++) {
                try {
                    $resp = Invoke-RestMethod -Uri $url -TimeoutSec 20
                    if ($resp.results -and $resp.results.Count -eq $batch.Count) {
                        for ($j = 0; $j -lt $batch.Count; $j++) {
                            $val = $resp.results[$j].elevation
                            if ($null -ne $val) {
                                $cache[$batch[$j]] = [math]::Round([double]$val, 1)
                                $fetched++
                            }
                        }
                        $ok = $true
                    }
                } catch {
                    if ($attempt -lt 3) {
                        Start-Sleep -Seconds (2 * $attempt)
                    } else {
                        Write-Host "  [WARN] 海拔批次 $($i+1)-$($end+1) 查詢失敗：$($_.Exception.Message)" -ForegroundColor Yellow
                    }
                }
            }
            if (($i / $batchSize) % 5 -eq 4) {
                [System.IO.File]::WriteAllText($CachePath, ($cache | ConvertTo-Json -Compress), $utf8NoBom)
            }
            Start-Sleep -Milliseconds 1150
        }
        Write-Host "  完成查詢並快取 $fetched 組地表海拔高度（累計快取 $($cache.Count) 組）。" -ForegroundColor Green
        [System.IO.File]::WriteAllText($CachePath, ($cache | ConvertTo-Json -Compress), $utf8NoBom)
    } else {
        Write-Host "地表海拔高度已全部命中本地快取（$($cache.Count) 組），無須重複連線查詢。" -ForegroundColor Green
    }

    foreach ($c in $Cameras) {
        $k = ("{0:F4},{1:F4}" -f [double]$c.lat, [double]$c.lng)
        $gElev = if ($cache.ContainsKey($k)) { $cache[$k] } else { $null }
        $offset = 0.0
        if ($c.roadLevel -eq 'elevated') {
            $offset = if ("$($c.city) $($c.address)" -match '五楊|汐五') { 15.0 } else { 9.0 }
        } elseif ($c.roadLevel -eq 'bridge') {
            $offset = 6.0
        }
        $estAlt = if ($null -ne $gElev) { [math]::Round($gElev + $offset, 1) } else { $null }
        $c | Add-Member -NotePropertyName 'groundElevation' -NotePropertyValue $gElev -Force
        $c | Add-Member -NotePropertyName 'altitude'        -NotePropertyValue $estAlt -Force
    }
}

# ---------- Helper: Clean City Name ----------
function Normalize-City([string]$City, [string]$Fallback) {
    $c = if (-not [string]::IsNullOrWhiteSpace($City)) { $City.Trim() } else { $Fallback }
    $c = $c -replace '^台', '臺'
    $c = $c -replace '^福建省', ''
    return $c
}

# ---------- Main Execution ----------
$sources = Get-Content -Path (Join-Path $ScriptDir 'sources.json') -Encoding UTF8 -Raw | ConvertFrom-Json
$allRawRecords = New-Object System.Collections.ArrayList
$sourceStats   = New-Object System.Collections.ArrayList

Write-Host "==========================================" -ForegroundColor Cyan
Write-Host " 台灣測速與科技執法開放資料抓取器" -ForegroundColor Cyan
Write-Host " 共 $($sources.Count) 個官方資料來源" -ForegroundColor Cyan
Write-Host "==========================================" -ForegroundColor Cyan

foreach ($src in $sources) {
    $rawPath = Join-Path $RawDir "$($src.id).csv"
    $status = "OK"
    $parsedCount = 0
    $errorMsg = ""

    try {
        if (-not $SkipDownload -or -not (Test-Path $rawPath)) {
            $wc = New-Object System.Net.WebClient
            $wc.Headers.Add('User-Agent', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64)')
            $wc.DownloadFile($src.url, $rawPath)
        }

        $text = Read-TextSmart $rawPath
        # Guard against HTML error pages
        if ($text.TrimStart() -match '^<(!DOCTYPE|html|HTML)') {
            throw "Server returned HTML instead of CSV"
        }

        # Clean leading BOMs or title lines before actual CSV header
        $lines = $text -split "`r?`n" | Where-Object { $_.Trim() -ne '' }
        if ($lines.Count -lt 2) { throw "CSV has fewer than 2 lines" }

        # Find header line (contains comma and coordinate-header keywords)
        $headerIdx = 0
        for ($i = 0; $i -lt [Math]::Min(6, $lines.Count); $i++) {
            if ($lines[$i] -match ',' -and $lines[$i] -match '經度|緯度|經緯度|座標|坐標|Latitude|Longitude') {
                $headerIdx = $i
                break
            }
        }
        $csvText = ($lines[$headerIdx..($lines.Count - 1)] -join "`r`n")
        $rows = $csvText | ConvertFrom-Csv

        foreach ($row in $rows) {
            # Parse coordinates
            $latRaw = Get-FieldValue $row @('^(start\s*latitude|起點緯度)$', '^(Latitude|緯度|座標緯度|座標緯N度|WGS84_北_緯度)$', '緯度|latitude')
            $lngRaw = Get-FieldValue $row @('^(start\s*longitude|起點經度)$', '^(Longitude|經度|座標經度|座標經E度|WGS84_東_經度)$', '經度|longitude')

            $coord = $null
            if ($latRaw -and $lngRaw) {
                $coord = Normalize-TaiwanLatLng (Parse-CoordNumber $latRaw) (Parse-CoordNumber $lngRaw)
            }
            if ($null -eq $coord) {
                $comb = Get-FieldValue $row @('經緯度|座標|坐標|備註-座標')
                if ($comb) { $coord = Parse-CombinedCoord $comb }
            }
            if ($null -eq $coord) { continue } # Skip Chinese sub-header rows or missing coords

            # End coords for section speed (e.g., NTPC 126156 or Taitung combined)
            $endLatRaw = Get-FieldValue $row @('^(end\s*latitude|終點緯度)$', '終點.*緯度')
            $endLngRaw = Get-FieldValue $row @('^(end\s*longitude|終點經度)$', '終點.*經度')
            $endCoord = $null
            if ($endLatRaw -and $endLngRaw) {
                $endCoord = Normalize-TaiwanLatLng (Parse-CoordNumber $endLatRaw) (Parse-CoordNumber $endLngRaw)
            } elseif ($coord.ContainsKey('endLat') -and $null -ne $coord.endLat) {
                $endCoord = @{ lat = $coord.endLat; lng = $coord.endLng }
            }

            $city     = Normalize-City (Get-FieldValue $row @('^(CityName|設置縣市|縣市|行政區-縣市)$')) $src.city
            $district = Get-FieldValue $row @('^(RegionName|設置市區鄉鎮|行政區|鄉鎮市|行政區-鄉鎮市)$')
            $address  = Get-FieldValue $row @('^(Address|設置地址|設置地點|設置位置|地點|測照地點|location)$', '設置地點|設置位置|取締路段|路段')
            $roadNo   = Get-FieldValue $row @('^(道路編號)$')
            $mileage  = Get-FieldValue $row @('^(里程數_公里)$')
            if ($roadNo -and -not $address) {
                $address = "$roadNo $mileage".Trim()
            } elseif ($roadNo -and $address -notmatch [regex]::Escape($roadNo)) {
                $address = "$roadNo $address".Trim()
            }

            $dirRaw   = Get-FieldValue $row @('^(direct|拍攝方向|測照方向|測照行向|方向|道路方向)$', '方向|行向')
            $limitRaw = Get-FieldValue $row @('^(limit|速限|限速|speed)$', '速限|限速')
            $kindRaw  = Get-FieldValue $row @('科技執法種類|設備型式|測照型式|型式|種類|project')
            $itemsRaw = Get-FieldValue $row @('取締項目|違規取締項目|功能|item|ban|說明')
            $remark   = Get-FieldValue $row @('備註|Remark|設置區域描述')

            $items = Parse-Items $itemsRaw
            $speedLimit = Parse-SpeedLimit $limitRaw
            $type = Resolve-CameraType $src.defaultType $address $kindRaw $items $speedLimit
            if ($address -match '雙向|全向|往[^、，,（）\(\)]+或[^、，,（）\(\)]+') {
                $bearings = @()
            } else {
                $bearings = Parse-Bearings $dirRaw
            }

            if ($type -eq 'speed' -and $items.Count -eq 0) { $items = @('固定測速') }
            elseif ($type -eq 'mobile_laser' -and $items.Count -eq 0) { $items = @('移動／雷射測速熱點') }
            elseif ($type -eq 'red_light' -and $items.Count -eq 0) { $items = @('闖紅燈') }
            elseif ($type -eq 'section_speed' -and $items.Count -eq 0) { $items = @('區間測速') }

            $rec = [PSCustomObject]@{
                id         = "$($src.id)_$($parsedCount + 1)"
                type       = $type
                city       = $city
                district   = $district
                address    = $address
                lat        = $coord.lat
                lng        = $coord.lng
                endLat     = if ($endCoord) { $endCoord.lat } else { $null }
                endLng     = if ($endCoord) { $endCoord.lng } else { $null }
                direction  = $dirRaw
                bearings   = @($bearings)
                speedLimit = $speedLimit
                items      = @($items)
                remark     = $remark
                sources    = @($src.id)
            }
            [void]$allRawRecords.Add($rec)
            $parsedCount++
        }
        Write-Host ("[OK]   {0,-32} => {1,4} 筆" -f $src.name, $parsedCount) -ForegroundColor Green
    } catch {
        $status = "FAILED"
        $errorMsg = $_.Exception.Message
        Write-Host ("[FAIL] {0,-32} => {1}" -f $src.name, $errorMsg) -ForegroundColor Yellow
    }

    [void]$sourceStats.Add([PSCustomObject]@{
        id        = $src.id
        datasetId = $src.datasetId
        name      = $src.name
        status    = $status
        count     = $parsedCount
        error     = $errorMsg
    })
}

# ---------- Optional: Import user-maintained mobile/laser traps CSV (data/custom_mobile_traps.csv) ----------
$customMobileCsv = Join-Path $OutDir 'custom_mobile_traps.csv'
if (Test-Path $customMobileCsv) {
    try {
        $mobText = Read-TextSmart $customMobileCsv
        $mobRows = $mobText | ConvertFrom-Csv
        $mobAdded = 0
        foreach ($mr in $mobRows) {
            if ($mr.enabled -and $mr.enabled.Trim().ToLower() -eq 'false') { continue }
            $coord = Normalize-TaiwanLatLng (Parse-CoordNumber $mr.lat) (Parse-CoordNumber $mr.lng)
            if ($null -eq $coord) { continue }
            $bearings = Parse-Bearings $mr.direction
            $rec = [PSCustomObject]@{
                id         = "custom_mobile_$($mobAdded + 1)"
                type       = 'mobile_laser'
                city       = Normalize-City $mr.city '國道／快速道路'
                district   = ''
                address    = [string]$mr.name
                lat        = $coord.lat
                lng        = $coord.lng
                endLat     = $null
                endLng     = $null
                direction  = [string]$mr.direction
                bearings   = @($bearings)
                speedLimit = Parse-SpeedLimit $mr.speedLimit
                items      = @(if ($mr.note) { $mr.note } else { '移動／雷射測速熱點' })
                remark     = [string]$mr.note
                sources    = @('custom_mobile_csv')
            }
            [void]$allRawRecords.Add($rec)
            $mobAdded++
        }
        if ($mobAdded -gt 0) {
            Write-Host ("[OK]   自訂國道／快速道路移動雷射清單        => {0,4} 筆" -f $mobAdded) -ForegroundColor Cyan
        }
    } catch {
        Write-Host "[WARN] 讀取 custom_mobile_traps.csv 失敗：$($_.Exception.Message)" -ForegroundColor Yellow
    }
}

# ---------- Spatial Deduplication / Enrichment (within 25m) ----------
Write-Host "`n進行空間去重與資料合併（25 公尺內重疊點位自動整合）..." -ForegroundColor Cyan

# Grid bucket index (~500m cells: 0.005 deg) for fast lookup
$grid = @{}
$mergedList = New-Object System.Collections.ArrayList

$typePriority = @{
    'section_speed'    = 6
    'tech_enforcement' = 5
    'red_light'        = 4
    'speed'            = 3
    'mobile_laser'     = 2
    'parking_tech'     = 1
}

foreach ($rec in $allRawRecords) {
    $gx = [int][Math]::Floor($rec.lat / 0.005)
    $gy = [int][Math]::Floor($rec.lng / 0.005)
    $found = $null

    for ($dx = -1; $dx -le 1 -and $null -eq $found; $dx++) {
        for ($dy = -1; $dy -le 1 -and $null -eq $found; $dy++) {
            $key = "$($gx + $dx)_$($gy + $dy)"
            if ($grid.ContainsKey($key)) {
                foreach ($existing in $grid[$key]) {
                    $dist = Get-DistanceMeters $rec.lat $rec.lng $existing.lat $existing.lng
                    if ($dist -le 25.0) {
                        # Don't merge different section_speed endpoints
                        if ($existing.type -eq 'section_speed' -and $rec.type -eq 'section_speed' -and $existing.address -ne $rec.address) {
                            continue
                        }
                        $found = $existing
                        break
                    }
                }
            }
        }
    }

    if ($null -ne $found) {
        # Merge richer metadata into $found
        $combinedItems = @($found.items) + @($rec.items) | Select-Object -Unique
        $found.items = @($combinedItems)
        if ($null -eq $found.speedLimit -and $null -ne $rec.speedLimit) { $found.speedLimit = $rec.speedLimit }
        if ([string]::IsNullOrWhiteSpace($found.direction) -and -not [string]::IsNullOrWhiteSpace($rec.direction)) {
            $found.direction = $rec.direction
            $found.bearings  = $rec.bearings
        }
        if ($null -eq $found.endLat -and $null -ne $rec.endLat) {
            $found.endLat = $rec.endLat
            $found.endLng = $rec.endLng
        }
        if ([string]::IsNullOrWhiteSpace($found.district) -and -not [string]::IsNullOrWhiteSpace($rec.district)) {
            $found.district = $rec.district
        }
        if ($typePriority[$rec.type] -gt $typePriority[$found.type]) {
            $found.type = $rec.type
        }
        $found.sources = @((@($found.sources) + @($rec.sources)) | Select-Object -Unique)
    } else {
        $key = "${gx}_${gy}"
        if (-not $grid.ContainsKey($key)) { $grid[$key] = New-Object System.Collections.ArrayList }
        [void]$grid[$key].Add($rec)
        [void]$mergedList.Add($rec)
    }
}

# Re-assign clean sequential IDs & resolve roadLevel
$finalCameras = @(for ($i = 0; $i -lt $mergedList.Count; $i++) {
    $c = $mergedList[$i]
    $rLevel = Resolve-RoadLevel $c.city $c.address $c.type $c.speedLimit
    [PSCustomObject]@{
        id         = "tw_{0:D5}" -f ($i + 1)
        type       = $c.type
        roadLevel  = $rLevel
        city       = $c.city
        district   = $c.district
        address    = $c.address
        lat        = $c.lat
        lng        = $c.lng
        endLat     = $c.endLat
        endLng     = $c.endLng
        direction  = $c.direction
        bearings   = @($c.bearings)
        speedLimit = $c.speedLimit
        items      = @($c.items)
        sources    = @($c.sources)
    }
})

# Enrich groundElevation & estimated altitude (cached locally)
$elevCachePath = Join-Path $OutDir 'elevation_cache.json'
Enrich-Elevations $finalCameras $elevCachePath

# Apply personal overrides (ignoredIds, cameraPatches & customCameras) if present
$overridesPath = Join-Path $OutDir 'my_overrides.json'
if (Test-Path $overridesPath) {
    $ov = Get-Content -Path $overridesPath -Encoding UTF8 -Raw | ConvertFrom-Json
    $ignored = @($ov.ignoredIds)
    if ($ignored.Count -gt 0) {
        $finalCameras = @($finalCameras | Where-Object { $ignored -notcontains $_.id })
    }
    if ($ov.cameraPatches) {
        $patchMap = @{}
        $addrPatches = @()
        foreach ($p in $ov.cameraPatches.PSObject.Properties) {
            if ($p.Name -like '_*') { continue }
            $patchMap[$p.Name] = $p.Value
            if ($p.Value.addressContains) { $addrPatches += $p.Value }
        }
        foreach ($c in $finalCameras) {
            $patch = $null
            if ($patchMap.ContainsKey($c.id)) {
                $patch = $patchMap[$c.id]
            } else {
                foreach ($ap in $addrPatches) {
                    if ($c.address -like "*$($ap.addressContains)*") { $patch = $ap; break }
                }
            }
            if ($null -ne $patch) {
                if ($null -ne $patch.roadLevel)  { $c.roadLevel  = $patch.roadLevel }
                if ($null -ne $patch.altitude)   { $c.altitude   = [double]$patch.altitude }
                if ($null -ne $patch.speedLimit) { $c.speedLimit = [int]$patch.speedLimit }
                if ($null -ne $patch.direction)  { $c.direction  = [string]$patch.direction }
                if ($null -ne $patch.bearings)   { $c.bearings   = @($patch.bearings) }
            }
        }
    }
    foreach ($cc in @($ov.customCameras)) {
        if ($cc.enabled -eq $true) {
            $finalCameras += [PSCustomObject]@{
                id              = $cc.id
                type            = $cc.type
                roadLevel       = if ($cc.roadLevel) { $cc.roadLevel } else { 'surface' }
                city            = $cc.city
                district        = $cc.district
                address         = $cc.address
                lat             = $cc.lat
                lng             = $cc.lng
                endLat          = $cc.endLat
                endLng          = $cc.endLng
                direction       = $cc.direction
                bearings        = @($cc.bearings)
                speedLimit      = $cc.speedLimit
                items           = @($cc.items)
                sources         = @('personal_override')
                groundElevation = $cc.groundElevation
                altitude        = $cc.altitude
            }
        }
    }
}

$nowIso = (Get-Date).ToString('yyyy-MM-ddTHH:mm:ssK')

# Write cameras.json and cameras.js (UTF-8 without BOM)
$payload = [PSCustomObject]@{
    version     = (Get-Date).ToString('yyyy.MM.dd')
    generatedAt = $nowIso
    totalCount  = $finalCameras.Count
    cameras     = $finalCameras
}

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$jsonCompact = $payload | ConvertTo-Json -Depth 6 -Compress
$camerasPath = Join-Path $OutDir 'cameras.json'
$camerasJsPath = Join-Path $OutDir 'cameras.js'
$versionPath = Join-Path $OutDir 'version.json'
[System.IO.File]::WriteAllText($camerasPath, $jsonCompact, $utf8NoBom)
[System.IO.File]::WriteAllText($camerasJsPath, "window.CAMERAS_DATA = $jsonCompact;", $utf8NoBom)

# 產出極輕量 version.json (~120 bytes)，供 iPhone App 每日自動檢查版本不浪費流量
$versionMeta = [PSCustomObject]@{
    version     = $payload.version
    generatedAt = $payload.generatedAt
    totalCount  = $payload.totalCount
}
[System.IO.File]::WriteAllText($versionPath, ($versionMeta | ConvertTo-Json -Compress), $utf8NoBom)

# 同步寫入 iOS 原生 App 資源目錄（若存在）
$iosResDir = Join-Path $RootDir 'ios\TWSpeedCam\Resources'
if (Test-Path (Join-Path $RootDir 'ios\TWSpeedCam')) {
    New-Item -ItemType Directory -Force -Path $iosResDir | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $iosResDir 'cameras.json'), $jsonCompact, $utf8NoBom)
}

# Write summary.json
$byType = @{}
$finalCameras | Group-Object type | ForEach-Object { $byType[$_.Name] = $_.Count }
$byRoadLevel = @{}
$finalCameras | Group-Object roadLevel | ForEach-Object { $byRoadLevel[$_.Name] = $_.Count }
$byCity = @{}
$finalCameras | Group-Object city | Sort-Object Count -Descending | ForEach-Object { $byCity[$_.Name] = $_.Count }

$summary = [PSCustomObject]@{
    generatedAt      = $nowIso
    rawTotal         = $allRawRecords.Count
    dedupedTotal     = $finalCameras.Count
    mergedDuplicates = $allRawRecords.Count - $finalCameras.Count
    byType           = $byType
    byRoadLevel      = $byRoadLevel
    byCity           = $byCity
    sources          = $sourceStats
}
$summaryPath = Join-Path $OutDir 'summary.json'
[System.IO.File]::WriteAllText($summaryPath, ($summary | ConvertTo-Json -Depth 6), $utf8NoBom)

$fileSizeKB = [math]::Round((Get-Item $camerasPath).Length / 1KB, 1)
Write-Host "`n==========================================" -ForegroundColor Cyan
Write-Host " 建置完成！" -ForegroundColor Green
Write-Host " 原始抓取總筆數：$($allRawRecords.Count)"
Write-Host " 合併去重後總數：$($finalCameras.Count)（整合了 $($allRawRecords.Count - $finalCameras.Count) 筆重疊點位）"
Write-Host " 輸出檔案：$camerasPath ($fileSizeKB KB)"
Write-Host "`n 依執法類型分類：" -ForegroundColor Cyan
$finalCameras | Group-Object type | Sort-Object Count -Descending | Format-Table Name, Count -AutoSize
Write-Host " 依路層分類 (roadLevel)：" -ForegroundColor Cyan
$finalCameras | Group-Object roadLevel | Sort-Object Count -Descending | Format-Table Name, Count -AutoSize
Write-Host " 依縣市／國道分類（前 15 名）：" -ForegroundColor Cyan
$finalCameras | Group-Object city | Sort-Object Count -Descending | Select-Object -First 15 | Format-Table Name, Count -AutoSize
