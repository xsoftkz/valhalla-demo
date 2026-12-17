#!/usr/bin/env bash
# Обновить карту под актуальный список городов logist одной командой:
#   ./scripts/update_cities.sh ../logist-db/app_courier_2026-12-17_01-00.sql.gz
#   ./scripts/update_cities.sh <дамп> --fresh   # заодно перекачать свежие данные OSM
set -euo pipefail
cd "$(dirname "$0")/.."
[[ $# -ge 1 ]] || { echo "usage: $0 <dump.sql.gz> [--fresh]"; exit 1; }

python3 scripts/export_cities.py "$1"
if [[ ${2:-} == --fresh ]]; then rm -f custom_files/sources/*.osm.pbf; fi
./scripts/build_cities_pbf.sh

# Старые тайлы удаляем явно: valhalla-scripted не пересоздаёт valhalla_tiles.tar,
# если он уже есть, а сервис читает именно его. admins.sqlite — тоже только «если нет».
echo "Пересобираю тайлы (локальный сервис недоступен до конца сборки)..."
docker compose stop valhalla
rm -rf custom_files/valhalla_tiles custom_files/valhalla_tiles.tar custom_files/admins.sqlite
docker compose up -d valhalla

until curl -sf localhost:8012/status >/dev/null; do
  docker ps --format '{{.Names}}' | grep -qx valhalla || { echo "Контейнер упал: docker logs valhalla"; exit 1; }
  sleep 10
done
python3 scripts/check_cities.py | tail -1
echo "Готово. Выложить на прод: ./scripts/deploy_tiles.sh"
