"""Интерактивный анализатор параметров МСУ-Т (Python 3, только стандартная библиотека).

Запуск:
  python msut_analyzer.py
  python msut_analyzer.py путь/к/файлу.csv
  python msut_analyzer.py --no-menu
"""
import csv
import os
import sys
from pathlib import Path

PRESETS = {
    "1": {"name": "Стандартный (учебный)", "slip_kmh": 2.5, "imbalance_pct": 10.0, "oil_warn_c": 90.0, "water_warn_c": 92.0, "trend_steps": 3},
    "2": {"name": "Строгий (раннее предупрежд.)", "slip_kmh": 1.8, "imbalance_pct": 7.0, "oil_warn_c": 86.0, "water_warn_c": 88.0, "trend_steps": 2},
    "3": {"name": "Критический (только сильные)", "slip_kmh": 5.0, "imbalance_pct": 15.0, "oil_warn_c": 93.0, "water_warn_c": 94.0, "trend_steps": 3},
}


def clear_screen() -> None:
    if sys.stdout.isatty():
        os.system("cls" if os.name == "nt" else "clear")
    else:
        print("\n" + "=" * 52)


def show_header(source_name: str, row_count: int) -> None:
    print("=" * 52)
    print("  Анализатор параметров МСУ-Т")
    print(f"  Файл: {source_name} ({row_count} отсчётов)")
    print("=" * 52 + "\n")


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
    return [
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
        for r in raw
    ]


def analyze(rows: list[dict], cfg: dict) -> dict:
    slip, imb, heat, oil_temps = [], [], [], []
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
            oil_temps[k] > oil_temps[k - 1] for k in range(len(oil_temps) - ts, len(oil_temps))
        )
        if r["oil_temp_c"] >= cfg["oil_warn_c"] or r["water_temp_c"] >= cfg["water_warn_c"]:
            tag = "порог + рост" if rising else "порог (без роста / снижение)"
            heat.append((t, f"Масло {r['oil_temp_c']:.1f} C, вода {r['water_temp_c']:.1f} C ({tag})"))

    def window(ev):
        return f"{ev[0][0]}–{ev[-1][0]} с ({len(ev)} отсч.)" if ev else "не зафиксировано"

    lines = [
        f"Режим: {cfg['name']}",
        f"Пороги: Δv >= {cfg['slip_kmh']} км/ч | ΔI/Iср >= {cfg['imbalance_pct']}% | "
        f"T масла >= {cfg['oil_warn_c']} C | T воды >= {cfg['water_warn_c']} C | тренд {cfg['trend_steps']} шага",
        "",
        f"1. БОКСОВАНИЕ: {window(slip)}",
        *[f"   - t = {t} с: {d}" for t, d in slip],
        *(["   Рекомендация: проверить противобоксовочную защиту и подачу песка."] if slip else []),
        "",
        f"2. ПЕРЕКОС ТОКОВ ТЭД: {window(imb)}",
        *[f"   - t = {t} с: {d}" for t, d in imb],
        *(["   Рекомендация: проверить контакты, шунты и щёточно-коллекторный узел ТЭД."] if imb else []),
        "",
        f"3. ПЕРЕГРЕВ (МАСЛО / ВОДА): {window(heat)}",
        *[f"   - t = {t} с: {d}" for t, d in heat],
        *(["   Рекомендация: проверить охлаждение дизеля и ограничение мощности."] if heat else []),
        "",
        f"ИТОГО ВЫЯВЛЕНО ТИПОВ СОБЫТИЙ: {sum(1 for ev in (slip, imb, heat) if ev)} из 3.",
    ]
    return {"text": "\n".join(lines), "slip": len(slip), "imb": len(imb), "heat": len(heat), "rows": len(rows)}


def prompt_preset() -> dict | None:
    print("Выберите пресет порогов:")
    print("  1 - Стандартный  (Δv>=2.5, ΔI>=10%, масло>=90, вода>=92, тренд 3)")
    print("  2 - Строгий      (Δv>=1.8, ΔI>=7%,  масло>=86, вода>=88, тренд 2)")
    print("  3 - Критический  (Δv>=5.0, ΔI>=15%, масло>=93, вода>=94, тренд 3)")
    k = input("Пресет (1-3): ").strip()
    return dict(PRESETS[k]) if k in PRESETS else None


def prompt_custom(base_cfg: dict) -> dict:
    c = dict(base_cfg)
    c["name"] = "Свои параметры"
    print("Введите свои пороги (Enter — оставить указанное значение):")
    c["slip_kmh"] = parse_num(input(f"  Δv боксования, км/ч [{c['slip_kmh']}]: "), c["slip_kmh"])
    c["imbalance_pct"] = parse_num(input(f"  Перекос токов ТЭД, % [{c['imbalance_pct']}]: "), c["imbalance_pct"])
    c["oil_warn_c"] = parse_num(input(f"  Порог T масла, C [{c['oil_warn_c']}]: "), c["oil_warn_c"])
    c["water_warn_c"] = parse_num(input(f"  Порог T воды, C [{c['water_warn_c']}]: "), c["water_warn_c"])
    c["trend_steps"] = int(parse_num(input(f"  Шагов роста для тренда [{c['trend_steps']}]: "), c["trend_steps"]))
    return c


def main() -> None:
    args = [a for a in sys.argv[1:] if a != "--no-menu"]
    no_menu = "--no-menu" in sys.argv[1:]
    base = Path(__file__).parent
    current_csv = Path(args[0]) if args and Path(args[0]).exists() else base / "sample_msut_log.csv"
    report_path = base / "msut_report.txt"
    source_name = current_csv.name
    rows = load_rows(current_csv)
    cfg = dict(PRESETS["1"])

    if no_menu:
        res = analyze(rows, cfg)
        print(res["text"])
        hdr = f"ОТЧЁТ АНАЛИЗАТОРА ПАРАМЕТРОВ МСУ-Т\nИсточник данных: {source_name} ({len(rows)} отсчётов)\n\n"
        report_path.write_text(hdr + res["text"], encoding="utf-8")
        return

    result = None
    while result is None:
        clear_screen()
        show_header(source_name, len(rows))
        print("Задайте параметры анализа перед расчётом:")
        print("  1 - Выбрать готовый пресет порогов")
        print("  2 - Ввести свои пороги вручную")
        print("  3 - Загрузить другой CSV-файл")
        print("  0 - Выход")
        ch = input("Выберите пункт (0-3): ").strip()
        if ch == "1":
            clear_screen()
            show_header(source_name, len(rows))
            chosen = prompt_preset()
            if chosen:
                cfg = chosen
                result = analyze(rows, cfg)
        elif ch == "2":
            clear_screen()
            show_header(source_name, len(rows))
            cfg = prompt_custom(cfg)
            result = analyze(rows, cfg)
        elif ch == "3":
            new_p = Path(input("Путь к CSV: ").strip().strip('"'))
            if new_p.exists():
                loaded = load_rows(new_p)
                if loaded:
                    current_csv, source_name, rows = new_p, new_p.name, loaded
        elif ch == "0":
            return

    prev = None
    status = ""
    while True:
        clear_screen()
        show_header(source_name, len(rows))
        print(result["text"])
        if prev is not None:
            print(
                f"\nБЫЛО -> СТАЛО:  отсч. {prev['rows']}->{result['rows']} | "
                f"боксов. {prev['slip']}->{result['slip']} | "
                f"перекос {prev['imb']}->{result['imb']} | "
                f"перегрев {prev['heat']}->{result['heat']}"
            )
        if status:
            print(f"\n{status}")
            status = ""

        print("\n" + "-" * 52)
        print("  1 - Сменить пресет   2 - Свои пороги   3 - Добавить отсчёт")
        print("  4 - Другой CSV       5 - Сохранить     0 - Выход")
        ch = input("Действие (0-5): ").strip()
        if ch == "1":
            clear_screen()
            show_header(source_name, len(rows))
            chosen = prompt_preset()
            if chosen:
                prev, cfg = result, chosen
                result = analyze(rows, cfg)
        elif ch == "2":
            clear_screen()
            show_header(source_name, len(rows))
            prev, cfg = result, prompt_custom(cfg)
            result = analyze(rows, cfg)
        elif ch == "3":
            clear_screen()
            show_header(source_name, len(rows))
            next_t = rows[-1]["time_s"] + 5 if rows else 0
            t_in = int(parse_num(input(f"  Время, с [{next_t}]: "), next_t))
            v_ref = parse_num(input("  Эталон скорости, км/ч [45]: "), 45)
            v1 = parse_num(input(f"  Скорость оси 1, км/ч [{v_ref}]: "), v_ref)
            v2 = parse_num(input(f"  Скорость оси 2, км/ч [{v_ref}]: "), v_ref)
            i1 = parse_num(input("  Ток ТЭД1, А [500]: "), 500)
            i2 = parse_num(input("  Ток ТЭД2, А [500]: "), 500)
            t_oil = parse_num(input("  Температура масла, C [82]: "), 82)
            t_wat = parse_num(input("  Температура воды, C [84]: "), 84)
            prev = result
            rows.append({
                "time_s": t_in, "speed_ref_kmh": v_ref, "speed_axle1_kmh": v1, "speed_axle2_kmh": v2,
                "diesel_rpm": 700, "gen_voltage_v": 520, "ted1_current_a": i1, "ted2_current_a": i2,
                "oil_temp_c": t_oil, "water_temp_c": t_wat,
            })
            source_name = f"{current_csv.name} + ручной ввод"
            result = analyze(rows, cfg)
        elif ch == "4":
            new_p = Path(input("Путь к CSV: ").strip().strip('"'))
            if new_p.exists():
                loaded = load_rows(new_p)
                if loaded:
                    prev, current_csv, source_name, rows = result, new_p, new_p.name, loaded
                    result = analyze(rows, cfg)
                else:
                    status = "Ошибка: файл пуст."
            else:
                status = "Файл не найден."
        elif ch == "5":
            hdr = f"ОТЧЁТ АНАЛИЗАТОРА ПАРАМЕТРОВ МСУ-Т\nИсточник данных: {source_name} ({len(rows)} отсчётов)\n\n"
            report_path.write_text(hdr + result["text"], encoding="utf-8")
            status = f"Отчёт сохранён: {report_path}"
        elif ch == "0":
            break


if __name__ == "__main__":
    main()
