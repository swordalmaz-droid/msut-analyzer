"""Анализатор параметров МСУ-Т (модельный прототип на Python 3, только stdlib).

Запуск: python msut_analyzer.py
"""
import csv
from pathlib import Path

SLIP_THRESHOLD_KMH = 2.5
IMBALANCE_PCT = 10.0
OIL_WARN_C = 90.0
WATER_WARN_C = 92.0
TREND_STEPS = 3


def analyze(csv_path: Path) -> str:
    slip, imb, heat = [], [], []
    oil_temps = []

    with csv_path.open("r", encoding="utf-8") as fh:
        rows = list(csv.DictReader(fh, delimiter=";"))

    for r in rows:
        t = int(r["time_s"])
        v_ref = float(r["speed_ref_kmh"])
        v1 = float(r["speed_axle1_kmh"])
        v2 = float(r["speed_axle2_kmh"])
        i1 = float(r["ted1_current_a"])
        i2 = float(r["ted2_current_a"])
        t_oil = float(r["oil_temp_c"])
        t_wat = float(r["water_temp_c"])
        oil_temps.append(t_oil)

        d1, d2 = abs(v1 - v_ref), abs(v2 - v_ref)
        if max(d1, d2) >= SLIP_THRESHOLD_KMH:
            axle = "Ось 1" if d1 >= d2 else "Ось 2"
            slip.append((t, f"{axle}: +{max(d1, d2):.1f} км/ч к эталону"))

        i_avg = (i1 + i2) / 2.0
        if i_avg > 0:
            pct = abs(i1 - i2) / i_avg * 100.0
            if pct >= IMBALANCE_PCT:
                imb.append((t, f"ТЭД1={i1:.0f} А, ТЭД2={i2:.0f} А (перекос {pct:.1f}%)"))

        rising = len(oil_temps) >= TREND_STEPS + 1 and all(
            oil_temps[k] > oil_temps[k - 1]
            for k in range(len(oil_temps) - TREND_STEPS, len(oil_temps))
        )
        if t_oil >= OIL_WARN_C or t_wat >= WATER_WARN_C:
            tag = "порог + рост" if rising else "порог (снижение)"
            heat.append((t, f"Масло {t_oil:.1f} C, вода {t_wat:.1f} C ({tag})"))

    def window(ev):
        return f"{ev[0][0]}–{ev[-1][0]} с ({len(ev)} отсч.)" if ev else "не зафиксировано"

    lines = [
        "ОТЧЁТ АНАЛИЗАТОРА ПАРАМЕТРОВ МСУ-Т (МОДЕЛЬНЫЙ ТЕСТ)",
        f"Обработано строк: {len(rows)} (шаг 5 с)",
        f"1. Боксование: {window(slip)}",
        f"2. Перекос токов ТЭД: {window(imb)}",
        f"3. Перегрев масла/воды: {window(heat)}",
    ]
    return "\n".join(lines)


if __name__ == "__main__":
    base = Path(__file__).parent
    report = analyze(base / "sample_msut_log.csv")
    (base / "msut_report_py.txt").write_text(report, encoding="utf-8")
    print(report)
