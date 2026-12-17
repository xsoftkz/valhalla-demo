#!/usr/bin/env bash
# Выкладывает локально собранные тайлы на прод по SSH.
#
#   ./scripts/deploy_tiles.sh            # выложить текущие custom_files/
#   ./scripts/deploy_tiles.sh rollback   # вернуть предыдущую версию
#
# На сервере: $PROD_DIR/data/releases/<версия>/ + симлинк data/current.
# Переключение = смена симлинка и пересоздание контейнера (простой ~секунды).
# Если после переключения сервис не отвечает или не строит маршрут — автоматический откат.
# Настройки в .env (см. .env.example).
set -euo pipefail
cd "$(dirname "$0")/.."
[[ -f .env ]] && { set -a; . ./.env; set +a; }
: "${PROD_HOST:?задайте PROD_HOST в .env}"
PROD_DIR=${PROD_DIR:-/opt/valhalla}
KEEP=${PROD_KEEP:-3}
FILES="valhalla_tiles.tar admins.sqlite timezones.sqlite valhalla.json"

# Тестовая точка для проверки после выкладки — первый город из списка
ROUTE_TEST=$(python3 -c 'import json;c=json.load(open("maps/cities.json"))[0]
print(json.dumps({"locations":[{"lat":c["lat"],"lon":c["lng"]},{"lat":c["lat"]+0.02,"lon":c["lng"]+0.03}],"costing":"auto"}))')

remote_switch() {  # $1 = имя релиза; переключает, проверяет, при неудаче возвращает предыдущий
  ssh "$PROD_HOST" bash -s -- "$PROD_DIR" "$1" "'$ROUTE_TEST'" <<'SH'
set -euo pipefail
cd "$1"; new=$2; route_test=$3
prev=$(readlink data/current 2>/dev/null || true)
switch() {
  ln -sfn "$1" data/current
  docker compose -f docker-compose.prod.yml up -d --force-recreate valhalla >/dev/null
  for _ in $(seq 60); do curl -sf localhost:8012/status >/dev/null && break; sleep 2; done
  curl -sf localhost:8012/route -H 'Content-Type: application/json' -d "$route_test" >/dev/null
}
if switch "releases/$new"; then
  echo "OK: активна $new (была ${prev:-нет})"
else
  echo "ОШИБКА: $new не работает"
  if [[ -n $prev ]]; then switch "$prev" && echo "Откатились на $prev"; fi
  exit 1
fi
SH
}

if [[ ${1:-} == rollback ]]; then
  prev=$(ssh "$PROD_HOST" "cd $PROD_DIR/data && cur=\$(basename \$(readlink current)) && ls -1 releases | sort | grep -B1 -x \"\$cur\" | head -1")
  cur=$(ssh "$PROD_HOST" "basename \$(readlink $PROD_DIR/data/current)")
  [[ -n $prev && $prev != "$cur" ]] || { echo "Нет предыдущей версии"; exit 1; }
  echo "Откат на $prev"; remote_switch "$prev"; exit
fi

# Защита от выкладки устаревшего архива
for f in $FILES; do [[ -f custom_files/$f ]] || { echo "Нет custom_files/$f — сначала соберите тайлы"; exit 1; }; done
pbf=$(ls -t custom_files/cities-*.osm.pbf 2>/dev/null | head -1)
if [[ -n $pbf && $pbf -nt custom_files/valhalla_tiles.tar ]]; then
  echo "valhalla_tiles.tar старше $pbf — тайлы не пересобраны (запустите ./scripts/update_cities.sh)"; exit 1
fi

REL=$(date +%Y%m%d-%H%M%S)
echo "Загружаю тайлы в $PROD_HOST:$PROD_DIR/data/releases/$REL"
ssh "$PROD_HOST" "mkdir -p $PROD_DIR/data/releases/$REL"
# --copy-dest: неизменённые файлы (timezones.sqlite) копируются на сервере, а изменённые
# передаются дельтой относительно текущей версии
copy_dest=$(ssh "$PROD_HOST" "test -e $PROD_DIR/data/current && readlink -f $PROD_DIR/data/current || true")
rsync -azP ${copy_dest:+--copy-dest="$copy_dest/"} \
  $(for f in $FILES; do echo "custom_files/$f"; done) "$PROD_HOST:$PROD_DIR/data/releases/$REL/"

remote_switch "$REL"

# Чистим старые версии, кроме KEEP последних и активной
ssh "$PROD_HOST" "cd $PROD_DIR/data/releases && cur=\$(basename \$(readlink ../current)) && ls -1 | sort -r | tail -n +$((KEEP + 1)) | grep -vx \"\$cur\" | xargs rm -rf"
