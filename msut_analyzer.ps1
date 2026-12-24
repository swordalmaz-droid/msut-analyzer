# Анализатор параметров МСУ-Т (модельный прототип для проверки алгоритма)
# Запуск: двойной клик по run_analyzer.bat или:
#   powershell -ExecutionPolicy Bypass -File msut_analyzer\msut_analyzer.ps1 [-CsvPath путь\к\файлу.csv]
param(
    [string]$CsvPath = ""
)
$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$csvPath = if ($CsvPath -and (Test-Path $CsvPath)) { (Resolve-Path $CsvPath).Path } else { Join-Path $PSScriptRoot "sample_msut_log.csv" }
$reportPath = Join-Path $PSScriptRoot "msut_report.txt"
$csvName = [System.IO.Path]::GetFileName($csvPath)
$inv = [System.Globalization.CultureInfo]::InvariantCulture

# Пороги диагностики (учебные/модельные значения для демонстрации алгоритма)
$SLIP_THRESHOLD_KMH = 2.5     # Разница скорости оси и расчётной скорости
$IMBALANCE_PCT      = 10.0    # Относительный перекос токов ТЭД1 и ТЭД2, %
$OIL_WARN_C         = 90.0    # Предупредительный порог температуры масла, C
$WATER_WARN_C       = 92.0    # Предупредительный порог температуры воды, C
$TREND_STEPS        = 3       # Число подряд шагов роста для подтверждения тренда

$rows = Import-Csv -Path $csvPath -Delimiter ';'
$slipEvents = New-Object 'System.Collections.Generic.List[object]'
$imbEvents  = New-Object 'System.Collections.Generic.List[object]'
$heatEvents = New-Object 'System.Collections.Generic.List[object]'

$oilTemps = @()
foreach ($r in $rows) {
    $t     = [int]$r.time_s
    $vRef  = [double]::Parse($r.speed_ref_kmh, $inv)
    $vA1   = [double]::Parse($r.speed_axle1_kmh, $inv)
    $vA2   = [double]::Parse($r.speed_axle2_kmh, $inv)
    $i1    = [double]::Parse($r.ted1_current_a, $inv)
    $i2    = [double]::Parse($r.ted2_current_a, $inv)
    $tOil  = [double]::Parse($r.oil_temp_c, $inv)
    $tWat  = [double]::Parse($r.water_temp_c, $inv)
    $oilTemps += $tOil

    # 1. Контроль боксования
    $d1 = [Math]::Abs($vA1 - $vRef)
    $d2 = [Math]::Abs($vA2 - $vRef)
    $dMax = [Math]::Max($d1, $d2)
    if ($dMax -ge $SLIP_THRESHOLD_KMH) {
        $axle = if ($d1 -ge $d2) { "Ось 1" } else { "Ось 2" }
        $slipEvents.Add([PSCustomObject]@{ Time = $t; Detail = "${axle}: +$([Math]::Round($dMax,1)) км/ч к эталону" })
    }

    # 2. Контроль перекоса токов ТЭД
    $iAvg = ($i1 + $i2) / 2.0
    if ($iAvg -gt 0) {
        $imbPct = ([Math]::Abs($i1 - $i2) / $iAvg) * 100.0
        if ($imbPct -ge $IMBALANCE_PCT) {
            $imbEvents.Add([PSCustomObject]@{ Time = $t; Detail = "ТЭД1=$i1 А, ТЭД2=$i2 А (перекос $([Math]::Round($imbPct,1))%)" })
        }
    }

    # 3. Контроль перегрева (порог + устойчивый рост)
    $isRising = $false
    $n = $oilTemps.Count
    if ($n -ge ($TREND_STEPS + 1)) {
        $isRising = $true
        for ($k = $n - $TREND_STEPS; $k -lt $n; $k++) {
            if ($oilTemps[$k] -le $oilTemps[$k - 1]) { $isRising = $false; break }
        }
    }
    if ($tOil -ge $OIL_WARN_C -or $tWat -ge $WATER_WARN_C) {
        $tag = if ($isRising) { "порог + рост" } else { "порог (снижение)" }
        $heatEvents.Add([PSCustomObject]@{ Time = $t; Detail = "Масло $tOil C, вода $tWat C ($tag)" })
    }
}

function Format-Window($events) {
    if ($events.Count -eq 0) { return "не зафиксировано" }
    $tStart = $events[0].Time
    $tEnd   = $events[$events.Count - 1].Time
    return "$tStart–$tEnd с ($($events.Count) отсч.)"
}

$sb = New-Object System.Text.StringBuilder
$null = $sb.AppendLine("ОТЧЁТ АНАЛИЗАТОРА ПАРАМЕТРОВ МСУ-Т (МОДЕЛЬНЫЙ ТЕСТ)")
$null = $sb.AppendLine("=====================================================")
$null = $sb.AppendLine("Источник данных: $csvName (синтетический/входной набор, $($rows.Count) отсчётов)")
$null = $sb.AppendLine("Пороги: Δv >= $SLIP_THRESHOLD_KMH км/ч | ΔI/Iср >= $IMBALANCE_PCT% | T масла >= $OIL_WARN_C C | T воды >= $WATER_WARN_C C")
$null = $sb.AppendLine("")
$null = $sb.AppendLine("1. БОКСОВАНИЕ КОЛЁСНЫХ ПАР: $(Format-Window $slipEvents)")
foreach ($e in $slipEvents) { $null = $sb.AppendLine("   - t = $($e.Time) с: $($e.Detail)") }
if ($slipEvents.Count -gt 0) { $null = $sb.AppendLine("   Рекомендация: проверить работу противобоксовочной защиты и подачу песка.") }
$null = $sb.AppendLine("")
$null = $sb.AppendLine("2. ПЕРЕКОС ТОКОВ ТЭД: $(Format-Window $imbEvents)")
foreach ($e in $imbEvents) { $null = $sb.AppendLine("   - t = $($e.Time) с: $($e.Detail)") }
if ($imbEvents.Count -gt 0) { $null = $sb.AppendLine("   Рекомендация: проверить состояние контактов, шунтов и щёточно-коллекторного узла ТЭД1.") }
$null = $sb.AppendLine("")
$null = $sb.AppendLine("3. РОСТ ТЕМПЕРАТУРЫ (МАСЛО / ВОДА): $(Format-Window $heatEvents)")
foreach ($e in $heatEvents) { $null = $sb.AppendLine("   - t = $($e.Time) с: $($e.Detail)") }
if ($heatEvents.Count -gt 0) { $null = $sb.AppendLine("   Рекомендация: проверить охлаждение дизеля (вентилятор, жалюзи, радиатор) и ограничение мощности.") }
$null = $sb.AppendLine("")
$total = 0
if ($slipEvents.Count -gt 0) { $total++ }
if ($imbEvents.Count -gt 0)  { $total++ }
if ($heatEvents.Count -gt 0) { $total++ }
$null = $sb.AppendLine("ИТОГО ВЫЯВЛЕНО ЭПИЗОДОВ: $total из 3 контролируемых типов.")

$utf8 = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText($reportPath, $sb.ToString(), $utf8)
Write-Output $sb.ToString()
Write-Output "Report saved: $reportPath"
