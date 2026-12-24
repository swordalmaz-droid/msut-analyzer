"""Интерактивный анализатор параметров МСУ-Т (Python 3, только стандартная библиотека).

Запуск:
  python msut_analyzer.py
  python msut_analyzer.py путь/к/файлу.csv
  python msut_analyzer.py --no-menu
"""
import csv
import sys
from pathlib import Path

DEFAULT_CFG = {
    "slip_kmh": 2.5,
    "imbalance_pct": 10.0,
    "oil_warn_c": 90.0,
    "water_warn_c": 92.0,
    "trend_steps": 3,
}


def parse_num(text: str, fallback: float) -> float:
    s = (text or "").strip().replace(",", ".")
    if not s:
        return fallback
    try:
        return float(s)
    except ValueError:
        return fallback


def load_rows(csv_path: Path) -> list[dict]:
    with csv_path.open("r", encoding="utf-8") as fh:
        raw = list(csv.DictReader(fh, delimiter=";"))
    rows = []
    for r in raw:
        rows.append(
            {
                "time_s": int(parse_num(r.get("time_s", "0"), 0)),
                "speed_ref_kmh": parse_num(r.get("speed_ref_kmh", "0"), 0),
                "speed_axle1_kmh": parse_num(r.get("speed_axle1_kmh", "0"), 0),
                "speed_axle2_kmh": parse_num(r.get("speed_axle2_kmh", "0"), 0),
                "diesel_rpm": parse_num(r.get("diesel_rpm", "0"), 0),
                "gen_voltage_v": parse_num(r.get("gen_voltage_v", "0"), 0),
                "ted1_current_a": parse_num(r.get("ted1_current_a", "0"), 0),
                "ted2_current_a": parse_num(r.get("ted2_current_a", "0"), 0),
                "oil_temp_c": parse_num(r.get("oil_temp_c", "0"), 0),
                "water_temp_c": parse_num(r.get("water_temp_c", "0"), 0),
            }
        )
    return rows


def analyze(rows: list[dict], cfg: dict, source_name: str) -> dict:
    slip, imb, heat = [], [], []
    oil_temps = []

    for r in rows:
        t = r["time_s"]
        oil_temps.append(r["oil_temp_c"])

        d1 = abs(r["speed_axle1_kmh"] - r["speed_ref_kmh"])
        d2 = abs(r["speed_axle2_kmh"] - r["speed_ref_kmh"])
        if max(d1, d2) >= cfg["slip_kmh"]:
            axle = "Ось 1" if d1 >= d2 else "Ось 2"
            slip.append((t, f"{axle}: +{max(d1, d2):.1f} км/ч к эталону"))

        i_avg = (r["ted1_current_a"] + r["ted2_current_a"]) / 2.0
        if i_avg > 0:
            pct = abs(r["ted1_current_a"] - r["ted2_current_a"]) / i_avg * 100.0
            if pct >= cfg["imbalance_pct"]:
                imb.append((t, f"ТЭД1={r['ted1_current_a']:.0f} А, ТЭД2={r['ted2_current_a']:.0f} А (перекос {pct:.1f}%)"))

        ts = int(cfg["trend_steps"])
        rising = ts > 0 and len(oil_temps) >= ts + 1 and all(
            oil_temps[k] > oil_temps[k - 1]
            for k in range(len(oil_temps) - ts, len(oil_temps))
        )
        if r["oil_temp_c"] >= cfg["oil_warn_c"] or r["water_temp_c"] >= cfg["water_warn_c"]:
            tag = "порог + рост" if rising else "порог (без роста / снижение)"
            heat.append((t, f"Масло {r['oil_temp_c']:.1f} C, вода {r['water_temp_c']:.1f} C ({tag})"))

    def window(ev):
        return f"{ev[0][0]}–{ev[-1][0]} с ({len(ev)} отсч.)" if ev else "не зафиксировано"

    lines = [
        "ОТЧЁТ АНАЛИЗАТОРА ПАРАМЕТРОВ МСУ-Т",
        "==================================",
        f"Источник данных: {source_name} ({len(rows)} отсчётов)",
        f"Пороги: Δv >= {cfg['slip_kmh']} км/ч | ΔI/Iср >= {cfg['imbalance_pct']}% | "
        f"T масла >= {cfg['oil_warn_c']} C | T воды >= {cfg['water_warn_c']} C | тренд {cfg['trend_steps']} шага",
        "",
        f"1. БОКСОВАНИЕ КОЛЁСНЫХ ПАР: {window(slip)}",
        *[f"   - t = {t} с: {d}" for t, d in slip],
        *(["   Рекомендация: проверить противобоксовочную защиту и подачу песка."] if slip else []),
        "",
        f"2. ПЕРЕКОС ТОКОВ ТЭД: {window(imb)}",
        *[f"   - t = {t} с: {d}" for t, d in imb],
        *(["   Рекомендация: проверить контакты, шунты и щёточно-коллекторный узел ТЭД."] if imb else []),
        "",
        f"3. РОСТ ТЕМПЕРАТУРЫ (МАСЛО / ВОДА): {window(heat)}",
        *[f"   - t = {t} с: {d}" for t, d in heat],
        *(["   Рекомендация: проверить охлаждение дизеля и ограничение мощности."] if heat else []),
        "",
        f"ИТОГО ВЫЯВЛЕНО ТИПОВ СОБЫТИЙ: {sum(1 for ev in (slip, imb, heat) if ev)} из 3.",
    ]
    return {
        "text": "\n".join(lines),
        "slip": len(slip),
        "imb": len(imb),
        "heat": len(heat),
        "rows": len(rows),
    }


def show_diff(prev: dict, curr: dict) -> None:
    print("\nИЗМЕНЕНИЯ (БЫЛО -> СТАЛО):")
    print(f"  Отсчётов:    {prev['rows']} -> {curr['rows']}")
    print(f"  Боксование:  {prev['slip']} -> {curr['slip']} отсч.")
    print(f"  Перекос ТЭД: {prev['imb']} -> {curr['imb']} отсч.")
    print(f"  Перегрев:    {prev['heat']} -> {curr['heat']} отсч.")


def main() -> None:
    args = [a for a in sys.argv[1:] if a != "--no-menu"]
    no_menu = "--no-menu" in sys.argv[1:]
    base = Path(__file__).parent
    default_csv = Path(args[0]) if args and Path(args[0]).exists() else base / "sample_msut_log.csv"
    report_path = base / "msut_report.txt"

    cfg = dict(DEFAULT_CFG)
    current_csv = default_csv
    source_name = current_csv.name
    rows = load_rows(current_csv)
    result = analyze(rows, cfg, source_name)
    print(result["text"])
    report_path.write_text(result["text"], encoding="utf-8")

    if no_menu:
        return

    while True:
        print("\n----------------------------------------------------")
        print("ЧТО СДЕЛАТЬ ДАЛЬШЕ?")
        print("  1 - Изменить пороги диагностики (пересчитать и сравнить)")
        print("  2 - Добавить свой отсчёт (проверить реакцию на новые параметры)")
        print("  3 - Загрузить другой CSV-файл")
        print("  4 - Сбросить пороги и данные к исходным")
        print("  5 - Сохранить текущий отчёт в msut_report.txt")
        print("  0 - Выход")
        choice = input("Выберите пункт (0-5): ").strip()

        if choice == "1":
            prev = result
            cfg["slip_kmh"] = parse_num(input(f"  Δv боксования, км/ч [{cfg['slip_kmh']}]: "), cfg["slip_kmh"])
            cfg["imbalance_pct"] = parse_num(input(f"  Перекос токов ТЭД, % [{cfg['imbalance_pct']}]: "), cfg["imbalance_pct"])
            cfg["oil_warn_c"] = parse_num(input(f"  Порог T масла, C [{cfg['oil_warn_c']}]: "), cfg["oil_warn_c"])
            cfg["water_warn_c"] = parse_num(input(f"  Порог T воды, C [{cfg['water_warn_c']}]: "), cfg["water_warn_c"])
            cfg["trend_steps"] = int(parse_num(input(f"  Шагов роста для тренда [{cfg['trend_steps']}]: "), cfg["trend_steps"]))
            result = analyze(rows, cfg, source_name)
            print("\n" + result["text"])
            show_diff(prev, result)
        elif choice == "2":
            prev = result
            next_t = rows[-1]["time_s"] + 5 if rows else 0
            t_in = int(parse_num(input(f"  Время, с [{next_t}]: "), next_t))
            v_ref = parse_num(input("  Эталонная скорость, км/ч [45]: "), 45)
            v1 = parse_num(input(f"  Скорость оси 1, км/ч [{v_ref}]: "), v_ref)
            v2 = parse_num(input(f"  Скорость оси 2, км/ч [{v_ref}]: "), v_ref)
            i1 = parse_num(input("  Ток ТЭД1, А [500]: "), 500)
            i2 = parse_num(input("  Ток ТЭД2, А [500]: "), 500)
            t_oil = parse_num(input("  Температура масла, C [82]: "), 82)
            t_wat = parse_num(input("  Температура воды, C [84]: "), 84)
            rows.append({
                "time_s": t_in, "speed_ref_kmh": v_ref, "speed_axle1_kmh": v1, "speed_axle2_kmh": v2,
                "diesel_rpm": 700, "gen_voltage_v": 520, "ted1_current_a": i1, "ted2_current_a": i2,
                "oil_temp_c": t_oil, "water_temp_c": t_wat,
            })
            source_name = f"{current_csv.name} + ручной ввод"
            result = analyze(rows, cfg, source_name)
            print("\n" + result["text"])
            show_diff(prev, result)
        elif choice == "3":
            new_p = Path(input("Введите путь к CSV: ").strip().strip('"'))
            if new_p.exists():
                prev = result
                loaded = load_rows(new_p)
                if loaded:
                    current_csv, source_name, rows = new_p, new_p.name, loaded
                    result = analyze(rows, cfg, source_name)
                    print("\n" + result["text"])
                    show_diff(prev, result)
                else:
                    print("Файл пустой.")
            else:
                print(f"Файл не найден: {new_p}")
        elif choice == "4":
            prev = result
            cfg = dict(DEFAULT_CFG)
            current_csv, source_name = default_csv, default_csv.name
            rows = load_rows(current_csv)
            result = analyze(rows, cfg, source_name)
            print("\nПараметры и исходный файл сброшены.\n" + result["text"])
            show_diff(prev, result)
        elif choice == "5":
            report_path.write_text(result["text"], encoding="utf-8")
            print(f"Отчёт сохранён: {report_path}")
        elif choice == "0":
            break
        else:
            print("Введите цифру от 0 до 5.")


if __name__ == "__main__":
    main()
