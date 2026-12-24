# Интерактивный анализатор параметров МСУ-Т (запуск из коробки на Windows)
# Запуск: двойной клик по run_analyzer.bat или:
#   powershell -ExecutionPolicy Bypass -File msut_analyzer\msut_analyzer.ps1 [-CsvPath файл.csv] [-NoMenu]
param(
    [string]$CsvPath = "",
    [switch]$NoMenu
)
$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
[Console]::InputEncoding  = [System.Text.Encoding]::UTF8

$inv = [System.Globalization.CultureInfo]::InvariantCulture
$defaultCsv = if ($CsvPath -and (Test-Path $CsvPath)) { (Resolve-Path $CsvPath).Path } else { Join-Path $PSScriptRoot "sample_msut_log.csv" }
$reportPath = Join-Path $PSScriptRoot "msut_report.txt"

function Get-DefaultConfig {
    return @{
        SlipThresholdKmh = 2.5
        ImbalancePct     = 10.0
        OilWarnC         = 90.0
        WaterWarnC       = 92.0
        TrendSteps       = 3
    }
}

function Parse-Num([string]$s, [double]$fallback) {
    if ([string]::IsNullOrWhiteSpace($s)) { return $fallback }
    $norm = $s.Trim().Replace(',', '.')
    $val = 0.0
    if ([double]::TryParse($norm, [System.Globalization.NumberStyles]::Float, $inv, [ref]$val)) {
        return $val
    }
    return $fallback
}

function Load-LogRows([string]$path) {
    $raw = Import-Csv -Path $path -Delimiter ';'
    $list = New-Object 'System.Collections.Generic.List[object]'
    foreach ($r in $raw) {
        $list.Add([PSCustomObject]@{
            time_s          = [int](Parse-Num $r.time_s 0)
            speed_ref_kmh   = Parse-Num $r.speed_ref_kmh 0
            speed_axle1_kmh = Parse-Num $r.speed_axle1_kmh 0
            speed_axle2_kmh = Parse-Num $r.speed_axle2_kmh 0
            diesel_rpm      = Parse-Num $r.diesel_rpm 0
            gen_voltage_v   = Parse-Num $r.gen_voltage_v 0
            ted1_current_a  = Parse-Num $r.ted1_current_a 0
            ted2_current_a  = Parse-Num $r.ted2_current_a 0
            oil_temp_c      = Parse-Num $r.oil_temp_c 0
            water_temp_c    = Parse-Num $r.water_temp_c 0
        })
    }
    return ,$list
}

function Format-Window($events) {
    if ($events.Count -eq 0) { return "не зафиксировано" }
    $tStart = $events[0].Time
    $tEnd   = $events[$events.Count - 1].Time
    return "$tStart–$tEnd с ($($events.Count) отсч.)"
}

function Run-Analysis($rows, $cfg, [string]$sourceName) {
    $slipEvents = New-Object 'System.Collections.Generic.List[object]'
    $imbEvents  = New-Object 'System.Collections.Generic.List[object]'
    $heatEvents = New-Object 'System.Collections.Generic.List[object]'
    $oilTemps   = New-Object 'System.Collections.Generic.List[double]'

    foreach ($r in $rows) {
        $t = $r.time_s
        $oilTemps.Add($r.oil_temp_c)

        # 1. Контроль боксования
        $d1 = [Math]::Abs($r.speed_axle1_kmh - $r.speed_ref_kmh)
        $d2 = [Math]::Abs($r.speed_axle2_kmh - $r.speed_ref_kmh)
        $dMax = [Math]::Max($d1, $d2)
        if ($dMax -ge $cfg.SlipThresholdKmh) {
            $axle = if ($d1 -ge $d2) { "Ось 1" } else { "Ось 2" }
            $slipEvents.Add([PSCustomObject]@{ Time = $t; Detail = "${axle}: +$([Math]::Round($dMax,1)) км/ч к эталону" })
        }

        # 2. Контроль перекоса токов ТЭД
        $iAvg = ($r.ted1_current_a + $r.ted2_current_a) / 2.0
        if ($iAvg -gt 0) {
            $imbPct = ([Math]::Abs($r.ted1_current_a - $r.ted2_current_a) / $iAvg) * 100.0
            if ($imbPct -ge $cfg.ImbalancePct) {
                $imbEvents.Add([PSCustomObject]@{ Time = $t; Detail = "ТЭД1=$($r.ted1_current_a) А, ТЭД2=$($r.ted2_current_a) А (перекос $([Math]::Round($imbPct,1))%)" })
            }
        }

        # 3. Контроль перегрева (порог + тренд)
        $isRising = $false
        $n = $oilTemps.Count
        $ts = [int]$cfg.TrendSteps
        if ($ts -gt 0 -and $n -ge ($ts + 1)) {
            $isRising = $true
            for ($k = $n - $ts; $k -lt $n; $k++) {
                if ($oilTemps[$k] -le $oilTemps[$k - 1]) { $isRising = $false; break }
            }
        }
        if ($r.oil_temp_c -ge $cfg.OilWarnC -or $r.water_temp_c -ge $cfg.WaterWarnC) {
            $tag = if ($isRising) { "порог + рост" } else { "порог (без роста / снижение)" }
            $heatEvents.Add([PSCustomObject]@{ Time = $t; Detail = "Масло $($r.oil_temp_c) C, вода $($r.water_temp_c) C ($tag)" })
        }
    }

    $sb = New-Object System.Text.StringBuilder
    $null = $sb.AppendLine("ОТЧЁТ АНАЛИЗАТОРА ПАРАМЕТРОВ МСУ-Т")
    $null = $sb.AppendLine("==================================")
    $null = $sb.AppendLine("Источник данных: $sourceName ($($rows.Count) отсчётов)")
    $null = $sb.AppendLine("Пороги: Δv >= $($cfg.SlipThresholdKmh) км/ч | ΔI/Iср >= $($cfg.ImbalancePct)% | T масла >= $($cfg.OilWarnC) C | T воды >= $($cfg.WaterWarnC) C | тренд $($cfg.TrendSteps) шага")
    $null = $sb.AppendLine("")
    $null = $sb.AppendLine("1. БОКСОВАНИЕ КОЛЁСНЫХ ПАР: $(Format-Window $slipEvents)")
    foreach ($e in $slipEvents) { $null = $sb.AppendLine("   - t = $($e.Time) с: $($e.Detail)") }
    if ($slipEvents.Count -gt 0) { $null = $sb.AppendLine("   Рекомендация: проверить противобоксовочную защиту и подачу песка.") }
    $null = $sb.AppendLine("")
    $null = $sb.AppendLine("2. ПЕРЕКОС ТОКОВ ТЭД: $(Format-Window $imbEvents)")
    foreach ($e in $imbEvents) { $null = $sb.AppendLine("   - t = $($e.Time) с: $($e.Detail)") }
    if ($imbEvents.Count -gt 0) { $null = $sb.AppendLine("   Рекомендация: проверить контакты, шунты и щёточно-коллекторный узел ТЭД.") }
    $null = $sb.AppendLine("")
    $null = $sb.AppendLine("3. РОСТ ТЕМПЕРАТУРЫ (МАСЛО / ВОДА): $(Format-Window $heatEvents)")
    foreach ($e in $heatEvents) { $null = $sb.AppendLine("   - t = $($e.Time) с: $($e.Detail)") }
    if ($heatEvents.Count -gt 0) { $null = $sb.AppendLine("   Рекомендация: проверить охлаждение дизеля и ограничение мощности.") }
    $null = $sb.AppendLine("")
    $typesCount = 0
    if ($slipEvents.Count -gt 0) { $typesCount++ }
    if ($imbEvents.Count -gt 0)  { $typesCount++ }
    if ($heatEvents.Count -gt 0) { $typesCount++ }
    $null = $sb.AppendLine("ИТОГО ВЫЯВЛЕНО ТИПОВ СОБЫТИЙ: $typesCount из 3.")

    return @{
        Text      = $sb.ToString()
        SlipCount = $slipEvents.Count
        ImbCount  = $imbEvents.Count
        HeatCount = $heatEvents.Count
        TotalRows = $rows.Count
    }
}

function Show-Diff($prev, $curr) {
    if ($null -eq $prev) { return }
    Write-Host ""
    Write-Host "ИЗМЕНЕНИЯ (БЫЛО -> СТАЛО):" -ForegroundColor Cyan
    Write-Host ("  Отсчётов:   {0} -> {1}" -f $prev.TotalRows, $curr.TotalRows)
    Write-Host ("  Боксование: {0} -> {1} отсч." -f $prev.SlipCount, $curr.SlipCount)
    Write-Host ("  Перекос ТЭД: {0} -> {1} отсч." -f $prev.ImbCount,  $curr.ImbCount)
    Write-Host ("  Перегрев:   {0} -> {1} отсч." -f $prev.HeatCount, $curr.HeatCount)
}

function Save-Report([string]$text) {
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($reportPath, $text, $utf8)
    Write-Host "Отчёт сохранён: $reportPath" -ForegroundColor Green
}

# Инициализация
$cfg = Get-DefaultConfig
$currentCsv = $defaultCsv
$sourceName = [System.IO.Path]::GetFileName($currentCsv)
$rows = Load-LogRows $currentCsv
$result = Run-Analysis $rows $cfg $sourceName
Write-Host $result.Text
Save-Report $result.Text

if ($NoMenu) { exit 0 }

# Интерактивный цикл
while ($true) {
    Write-Host ""
    Write-Host "----------------------------------------------------" -ForegroundColor DarkGray
    Write-Host "ЧТО СДЕЛАТЬ ДАЛЬШЕ?" -ForegroundColor Yellow
    Write-Host "  1 - Изменить пороги диагностики (пересчитать и сравнить)"
    Write-Host "  2 - Добавить свой отсчёт (проверить реакцию на новые параметры)"
    Write-Host "  3 - Загрузить другой CSV-файл"
    Write-Host "  4 - Сбросить пороги и данные к исходным"
    Write-Host "  5 - Сохранить текущий отчёт в msut_report.txt"
    Write-Host "  0 - Выход"
    $choice = Read-Host "Выберите пункт (0-5)"

    switch ($choice.Trim()) {
        "1" {
            $prev = $result
            Write-Host ""
            Write-Host "Введите новые пороги (Enter — оставить текущее значение):" -ForegroundColor Cyan
            $cfg.SlipThresholdKmh = Parse-Num (Read-Host "  Δv боксования, км/ч [$($cfg.SlipThresholdKmh)]") $cfg.SlipThresholdKmh
            $cfg.ImbalancePct     = Parse-Num (Read-Host "  Перекос токов ТЭД, % [$($cfg.ImbalancePct)]")     $cfg.ImbalancePct
            $cfg.OilWarnC         = Parse-Num (Read-Host "  Порог T масла, C [$($cfg.OilWarnC)]")             $cfg.OilWarnC
            $cfg.WaterWarnC       = Parse-Num (Read-Host "  Порог T воды, C [$($cfg.WaterWarnC)]")            $cfg.WaterWarnC
            $cfg.TrendSteps       = [int](Parse-Num (Read-Host "  Шагов роста для тренда [$($cfg.TrendSteps)]") $cfg.TrendSteps)

            $result = Run-Analysis $rows $cfg $sourceName
            Write-Host ""
            Write-Host $result.Text
            Show-Diff $prev $result
        }
        "2" {
            $prev = $result
            $nextTime = if ($rows.Count -gt 0) { $rows[$rows.Count - 1].time_s + 5 } else { 0 }
            Write-Host ""
            Write-Host "Новый контрольный отсчёт (Enter — подставить значение по умолчанию):" -ForegroundColor Cyan
            $tIn   = [int](Parse-Num (Read-Host "  Время, с [$nextTime]") $nextTime)
            $vRef  = Parse-Num (Read-Host "  Эталонная скорость, км/ч [45]") 45
            $v1    = Parse-Num (Read-Host "  Скорость оси 1, км/ч [$vRef]") $vRef
            $v2    = Parse-Num (Read-Host "  Скорость оси 2, км/ч [$vRef]") $vRef
            $i1    = Parse-Num (Read-Host "  Ток ТЭД1, А [500]") 500
            $i2    = Parse-Num (Read-Host "  Ток ТЭД2, А [500]") 500
            $tOil  = Parse-Num (Read-Host "  Температура масла, C [82]") 82
            $tWat  = Parse-Num (Read-Host "  Температура воды, C [84]") 84

            $rows.Add([PSCustomObject]@{
                time_s          = $tIn
                speed_ref_kmh   = $vRef
                speed_axle1_kmh = $v1
                speed_axle2_kmh = $v2
                diesel_rpm      = 700
                gen_voltage_v   = 520
                ted1_current_a  = $i1
                ted2_current_a  = $i2
                oil_temp_c      = $tOil
                water_temp_c    = $tWat
            })
            $sourceName = "$([System.IO.Path]::GetFileName($currentCsv)) + ручной ввод"
            $result = Run-Analysis $rows $cfg $sourceName
            Write-Host ""
            Write-Host $result.Text
            Show-Diff $prev $result
        }
        "3" {
            $newPath = (Read-Host "Введите путь к CSV или перетащите файл сюда").Trim().Trim('"')
            if ($newPath -and (Test-Path $newPath)) {
                try {
                    $prev = $result
                    $loaded = Load-LogRows $newPath
                    if ($loaded.Count -eq 0) {
                        Write-Host "Файл пустой или не содержит строк." -ForegroundColor Red
                    } else {
                        $currentCsv = (Resolve-Path $newPath).Path
                        $sourceName = [System.IO.Path]::GetFileName($currentCsv)
                        $rows = $loaded
                        $result = Run-Analysis $rows $cfg $sourceName
                        Write-Host ""
                        Write-Host $result.Text
                        Show-Diff $prev $result
                    }
                } catch {
                    Write-Host "Ошибка чтения CSV: $($_.Exception.Message)" -ForegroundColor Red
                }
            } else {
                Write-Host "Файл не найден: $newPath" -ForegroundColor Red
            }
        }
        "4" {
            $prev = $result
            $cfg = Get-DefaultConfig
            $currentCsv = $defaultCsv
            $sourceName = [System.IO.Path]::GetFileName($currentCsv)
            $rows = Load-LogRows $currentCsv
            $result = Run-Analysis $rows $cfg $sourceName
            Write-Host ""
            Write-Host "Параметры и исходный файл сброшены." -ForegroundColor Green
            Write-Host $result.Text
            Show-Diff $prev $result
        }
        "5" {
            Save-Report $result.Text
        }
        "0" {
            Write-Host "Выход."
            exit 0
        }
        default {
            Write-Host "Введите цифру от 0 до 5." -ForegroundColor Red
        }
    }
}
