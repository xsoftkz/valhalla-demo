# valhalla-demo

Локальный сервер маршрутизации [Valhalla](https://valhalla.github.io/valhalla/) по городам из базы logist (РФ) в Docker + простой веб-интерфейс и документация API.

## Карта

Карта собирается только из окрестностей городов, где работает logist (таблица `ya_city`, 108 городов):

### Добавить новые города

Город заводится в logist как обычно (с координатами центра), затем по свежему дампу:

```bash
./scripts/update_cities.sh ../logist-db/app_courier_<дата>.sql.gz           # данные OSM из кэша
./scripts/update_cities.sh ../logist-db/app_courier_<дата>.sql.gz --fresh   # + перекачать свежий OSM (~4 ГБ)
```

Скрипт делает три шага (их можно запускать и по отдельности):

1. `scripts/export_cities.py <дамп>` → `maps/cities.json`;
2. `scripts/build_cities_pbf.sh` → `custom_files/cities-<дата>.osm.pbf`;
3. `docker compose restart valhalla` — видит новый файл и пересобирает тайлы (на время сборки API недоступен).

Проверка, что во всех городах строятся маршруты: `python3 scripts/check_cities.py`.

### Город в новой стране (например, Турция)

1. Добавьте ссылку на страну в `maps/sources.txt` (для Турции там уже есть закомментированная строка):
   `https://download.geofabrik.de/europe/turkey-latest.osm.pbf`
2. Заведите город в logist и запустите `./scripts/update_cities.sh <свежий дамп>` — файл страны скачается один раз
   (Турция ~650 МБ), дальше берётся из кэша.

Ссылки: страны — https://download.geofabrik.de, отдельные области — https://download.openstreetmap.fr/extracts/.

- `maps/cities.json` — id, название, центр и `radius_km` (половина стороны квадрата; по умолчанию 30 км, Москва 60, СПб 50). Радиус можно править руками — при повторном экспорте он сохранится.
- Источники OSM перечислены в `maps/sources.txt`, кэшируются в `custom_files/sources/`, режутся `osmium` в Docker и склеиваются в один файл.
- Valhalla берёт все `*.pbf` из корня `custom_files/` и пересобирает тайлы, только когда меняется **имя** файла — поэтому в имени `cities-<дата>.osm.pbf` стоит дата.
- Маршруты **между** городами не строятся — в карте нет трасс между ними.
- Казахстан отключён и лежит в `custom_files/disabled/kazakhstan/` (pbf + готовые тайлы). Вернуть — переложить `kazakhstan-latest.osm.pbf` в корень `custom_files/` и перезапустить контейнер.

## Запуск

```bash
docker compose up -d
docker logs -f valhalla   # сборка тайлов по cities-*.osm.pbf, ~3 мин
```

Готовность: `curl localhost:8012/status`

| Что | Адрес |
|---|---|
| API (Postman, curl, backend) | http://localhost:8012 |
| Карта: маршруты и изохроны | http://localhost:8013 |
| Документация API, примеры, коллекция Postman | http://localhost:8013/docs.html |

Данные (карта OSM, тайлы) сохраняются в `custom_files/` и в git не попадают.

## Настройки (`docker-compose.yml`)

- `build_elevation=True` — включить высоты (эндпоинт `/height`).
- `force_rebuild=True` — пересобрать тайлы (например, после обновления карты).
- `server_threads` — уменьшить, если сборке не хватает памяти.

## Структура

- `docker-compose.yml` — сервисы `valhalla` (API) и `ui` (nginx: страница + прокси `/api` → valhalla).
- `ui/index.html` — карта на Leaflet.
- `ui/docs.html` + `ui/examples.json` — документация; примеры берутся из `examples.json`.

## Прод

UI на проде — `http://<IP>/ui/` (по паролю). Код — в GitHub, тайлы собираются локально и выкладываются по SSH (`./scripts/deploy_tiles.sh`, откат — `rollback`).
Полная инструкция: настройка сервера, обновление карты, выкладка, откат, проблемы — **[docs/DEPLOY.md](docs/DEPLOY.md)**.
