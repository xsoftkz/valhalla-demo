#!/usr/bin/env bash
# Собирает custom_files/cities-YYYYMMDD.osm.pbf — только окрестности городов из maps/cities.json.
#
# Источники OSM перечислены в maps/sources.txt; скачиваются один раз
# в custom_files/sources/ (подпапка — Valhalla её не видит).
#
# Запуск:  ./scripts/build_cities_pbf.sh   затем   docker compose up -d (тайлы пересоберутся)
set -euo pipefail
cd "$(dirname "$0")/.."

SRC=custom_files/sources
WORK=custom_files/sources/extracts
# Valhalla решает «пересобрать тайлы или нет» по ИМЕНИ pbf (хэш пути), поэтому в имени дата:
# новый файл = новое имя = автоматическая пересборка при старте контейнера.
OUT=custom_files/cities-$(date +%Y%m%d-%H%M).osm.pbf

mkdir -p "$SRC"
SOURCES=$(grep -vE '^\s*(#|$)' maps/sources.txt)

# Geofabrik режет скорость на одно соединение (~0.4 МБ/с), поэтому качаем 8 кусками параллельно.
download() {
  local url=$1 out=$2 n=8 size chunk i s e
  url=$(curl -sIL -o /dev/null -w '%{url_effective}' "$url")
  size=$(curl -sIL "$url" | awk 'tolower($1)=="content-length:"{v=$2} END{gsub(/\r/,"",v); print v}')
  if [[ -z $size || $size -lt 100000000 ]]; then curl -fL -o "$out" "$url"; return; fi
  chunk=$(( (size + n - 1) / n ))
  for ((i = 0; i < n; i++)); do
    s=$((i * chunk)); e=$((s + chunk - 1)); ((e >= size)) && e=$((size - 1))
    curl -sfL --retry 5 -r $s-$e -o "$out.$i" "$url" &
  done
  wait
  cat $(for ((i = 0; i < n; i++)); do echo "$out.$i"; done) > "$out"
  rm -f "$out".[0-9]
  [[ $(wc -c < "$out" | tr -d ' ') == "$size" ]] || { echo "Ошибка загрузки $url"; rm -f "$out"; exit 1; }
}

for url in $SOURCES; do
  f="$SRC/$(basename "$url")"
  [[ -s $f ]] || { echo "Скачиваю $url"; download "$url" "$f.part"; mv "$f.part" "$f"; }
done

docker build -q -t valhalla-osmium -f scripts/osmium.Dockerfile scripts >/dev/null
osmium() { docker run --rm -u "$(id -u):$(id -g)" -v "$PWD:/data" -w /data valhalla-osmium "$@"; }

rm -rf "$WORK"; mkdir -p "$WORK"

# Одна фигура (MultiPolygon) из квадратов radius_km вокруг каждого города.
# Пересекающиеся квадраты (СПб+Мурино+Кудрово, Крым, ...) склеиваются в общий
# прямоугольник: osmium считает точку в пересечении двух колец «снаружи».
python3 - "$WORK/cities.geojson" <<'PY'
import json, math, sys
cities = json.load(open("maps/cities.json", encoding="utf8"))
boxes = []
for c in cities:
    dlat = c["radius_km"] / 111.0
    dlng = c["radius_km"] / (111.0 * math.cos(math.radians(c["lat"])))
    boxes.append([c["lng"] - dlng, c["lat"] - dlat, c["lng"] + dlng, c["lat"] + dlat])
merged = True
while merged:
    merged = False
    for i in range(len(boxes)):
        for j in range(i + 1, len(boxes)):
            a, b = boxes[i], boxes[j]
            if a[0] <= b[2] and b[0] <= a[2] and a[1] <= b[3] and b[1] <= a[3]:
                boxes[i] = [min(a[0], b[0]), min(a[1], b[1]), max(a[2], b[2]), max(a[3], b[3])]
                del boxes[j]; merged = True; break
        if merged: break
polys = [[[[round(x, 5), round(y, 5)] for x, y in
           [(b[0], b[1]), (b[2], b[1]), (b[2], b[3]), (b[0], b[3]), (b[0], b[1])]]] for b in boxes]
json.dump({"type": "Feature", "properties": {},
           "geometry": {"type": "MultiPolygon", "coordinates": polys}}, open(sys.argv[1], "w"))
print(f"{len(cities)} городов -> {len(boxes)} областей")
PY

# По одному проходу на источник (~20 с и ~3.5 ГБ RAM на всю Россию).
for url in $SOURCES; do
  src=$(basename "$url" -latest.osm.pbf)
  echo "osmium extract: $src"
  osmium extract --overwrite -p "$WORK/cities.geojson" -o "$WORK/$src.osm.pbf" "$SRC/$src-latest.osm.pbf"
done

# Склеиваем источники. merge убирает точные дубли на стыках;
# если у объекта в разных источниках разные версии, time-filter оставит последнюю.
osmium merge --overwrite -o "$WORK/merged.osm.pbf" "$WORK"/*.osm.pbf
osmium time-filter --overwrite -f pbf -o "$OUT.tmp" "$WORK/merged.osm.pbf"
rm -f custom_files/cities*.osm.pbf
mv "$OUT.tmp" "$OUT"
osmium fileinfo -e "$OUT" | grep -E "Multiple versions|Number of (nodes|ways|relations)"
rm -rf "$WORK"
ls -lh "$OUT"
