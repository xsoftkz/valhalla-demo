#!/usr/bin/env python3
"""Достаёт список городов из MySQL-дампа logist (таблицы ya_city + ya_city_lang)
и пишет maps/cities.json — по нему режется карта (scripts/build_cities_pbf.sh).

  python3 scripts/export_cities.py ../logist-db/app_courier_*.sql.gz

radius_km — половина стороны квадрата вокруг центра города, который попадёт в карту.
Ручные правки радиуса сохраняются при повторном экспорте.
"""
import gzip, json, os, re, sys

DEFAULT_RADIUS_KM = 30
RADIUS_OVERRIDES = {"Москва": 60, "Санкт-Петербург": 50}
OUT = os.path.join(os.path.dirname(__file__), "..", "maps", "cities.json")


def parse_values(s):
    rows, row, i = [], None, 0
    while i < len(s):
        c = s[i]
        if c == "(" and row is None:
            row = []; i += 1
        elif c == ")" and row is not None:
            rows.append(row); row = None; i += 1
        elif c == ",":
            i += 1
        elif c == "'":
            j, buf = i + 1, []
            while s[j] != "'":
                if s[j] == "\\":
                    buf.append(s[j + 1]); j += 2
                else:
                    buf.append(s[j]); j += 1
            row.append("".join(buf)); i = j + 1
        else:
            m = re.match(r"NULL|-?[\d.eE+]+", s[i:])
            row.append(None if m.group(0) == "NULL" else m.group(0)); i += len(m.group(0))
    return rows


def main(dump):
    inserts = {}
    with gzip.open(dump, "rt", encoding="utf8", errors="replace") as f:
        for line in f:
            m = re.match(r"INSERT INTO `(ya_city|ya_city_lang)` VALUES (.*);$", line.rstrip("\n"))
            if m:
                inserts.setdefault(m.group(1), []).extend(parse_values(m.group(2)))
    names = {r[1]: r[3] for r in inserts["ya_city_lang"] if r[2] == "ru"}

    old = {}
    if os.path.exists(OUT):
        old = {c["id"]: c for c in json.load(open(OUT, encoding="utf8"))}

    cities = []
    # ya_city: id, time_zone, lat, lng, order, status, config, deleted_at, created_at, updated_at
    for r in inserts["ya_city"]:
        cid, status, deleted = int(r[0]), int(r[5]), r[7]
        if deleted is not None or status != 10:
            continue
        name = names.get(r[0], f"city_{cid}")
        radius = old.get(cid, {}).get("radius_km", RADIUS_OVERRIDES.get(name, DEFAULT_RADIUS_KM))
        cities.append({"id": cid, "name": name, "lat": round(float(r[2]), 6),
                       "lng": round(float(r[3]), 6), "radius_km": radius})

    with open(OUT, "w", encoding="utf8") as f:
        f.write("[\n" + ",\n".join("  " + json.dumps(c, ensure_ascii=False) for c in cities) + "\n]\n")
    print(f"{len(cities)} городов -> {os.path.normpath(OUT)}")


if __name__ == "__main__":
    main(sys.argv[1])
