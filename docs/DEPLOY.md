# Деплой и обновление карты

## Как это устроено

```
 локальная машина                                   прод-сервер (/opt/valhalla)
 ─────────────────────────────────────────          ─────────────────────────────────────
 дамп logist ──► maps/cities.json                    git clone этого репозитория
 maps/sources.txt ──► OSM (кэш в custom_files/sources)
        │                                            data/releases/20261217-1305/  ◄─┐
        ▼                                            data/releases/20261220-0930/  ◄─┤ rsync
 custom_files/cities-<дата>.osm.pbf                  data/current ──► (симлинк на активную)
        │  docker compose (valhalla-scripted)                │
        ▼                                                    ▼
 custom_files/valhalla_tiles.tar ── deploy_tiles.sh ──►  valhalla (docker-compose.prod.yml)
```

- **Код, конфиги, список городов** — в GitHub. На сервер попадают через `git pull`.
- **Тайлы** (~1.7 ГБ) собираются **только локально** и загружаются по SSH (`scripts/deploy_tiles.sh`).
  Сервер ничего не собирает и не скачивает карты, поэтому ему хватает 4 ГБ RAM.
- В git не попадают: `custom_files/` (карты, тайлы), `data/` (версии тайлов на сервере), `.env`.

## Что где лежит

| Файл | Зачем |
|---|---|
| `maps/cities.json` | Города: id, название, центр, `radius_km`. Генерируется из дампа, радиус можно править руками |
| `maps/sources.txt` | Откуда качать данные OSM (страны/области) |
| `scripts/export_cities.py` | Дамп logist → `maps/cities.json` |
| `scripts/build_cities_pbf.sh` | Вырезает окрестности городов → `custom_files/cities-<дата>.osm.pbf` |
| `scripts/update_cities.sh` | Всё обновление карты одной командой (экспорт → нарезка → сборка тайлов → проверка) |
| `scripts/check_cities.py` | Строит маршрут в каждом городе, печатает города без маршрута |
| `scripts/deploy_tiles.sh` | Выкладка тайлов на прод и откат |
| `docker-compose.yml` | Локально: сборка тайлов + API на :8012 + UI на :8013 |
| `docker-compose.prod.yml` | Прод: только API по готовым тайлам, порт на 127.0.0.1 |
| `deploy/nginx/valhalla.conf` | nginx на сервере: API по `X-Api-Key`, UI на `/ui/` по паролю, лимиты, лог по клиентам |
| `.env` (из `.env.example`) | `PROD_HOST`, `PROD_DIR`, `PROD_KEEP` |

---

## 1. Первичная настройка сервера (один раз)

Требования: Ubuntu 22.04/24.04 без панелей управления, 2 vCPU, 4 ГБ RAM, 30 ГБ SSD.

```bash
ssh root@<IP>

# Docker
curl -fsSL https://get.docker.com | sh

# пользователь для деплоя (тот же SSH-ключ, что у root)
adduser --disabled-password --gecos "" deploy
usermod -aG docker deploy
mkdir -p /home/deploy/.ssh && cp ~/.ssh/authorized_keys /home/deploy/.ssh/
chown -R deploy:deploy /home/deploy/.ssh

# код
apt-get install -y git rsync curl
git clone https://github.com/xsoftkz/valhalla-demo.git /opt/valhalla
chown -R deploy:deploy /opt/valhalla

# файрвол: SSH + HTTP
ufw allow OpenSSH && ufw allow 80/tcp && ufw --force enable

# nginx: внешний доступ с API-ключом
apt-get install -y nginx
KEY=$(openssl rand -hex 24)
printf 'map $http_x_api_key $valhalla_client {\n    default "";\n    "%s" "backend-1";\n}\n' "$KEY" > /etc/nginx/valhalla-keys.conf
chmod 640 /etc/nginx/valhalla-keys.conf && chown root:www-data /etc/nginx/valhalla-keys.conf
rm -f /etc/nginx/sites-enabled/default
ln -s /opt/valhalla/deploy/nginx/valhalla.conf /etc/nginx/sites-enabled/valhalla.conf
nginx -t && systemctl reload nginx
echo "API-ключ: $KEY"
```

> Docker публикует порты в обход ufw. Поэтому в `docker-compose.prod.yml` порт привязан к
> `127.0.0.1:8012` — снаружи Valhalla напрямую не видна. Не меняйте это на `8012:8002`.

### Внешний доступ

У Valhalla нет авторизации, поэтому снаружи запросы принимает nginx
(`deploy/nginx/valhalla.conf`) и пропускает только с заголовком `X-Api-Key`:

```bash
curl http://<IP>/route -H "X-Api-Key: <ключ>" -H "Content-Type: application/json" \
  -d '{"locations":[{"lat":55.75,"lon":37.62},{"lat":55.77,"lon":37.65}],"costing":"auto"}'
```

| Запрос | Ответ |
|---|---|
| без ключа / неверный ключ | `401 {"error":"invalid or missing X-Api-Key"}` |
| больше 50 запросов/с на ключ (+ всплеск 100) | `429` |
| `GET /health` (без ключа) | статус Valhalla — для мониторинга |

Ключи лежат **только на сервере** в `/etc/nginx/valhalla-keys.conf`, по одному на клиента —
так видно в логе (`/var/log/nginx/valhalla.access.log`), кто делает запросы, и ключ можно отозвать отдельно:

```nginx
map $http_x_api_key $valhalla_client {
    default "";
    "a1b2..." "backend-1";     # формат: "<ключ>" "<имя клиента>";
}
```

- Добавить клиента: `openssl rand -hex 24`, дописать строку, `nginx -t && systemctl reload nginx`.
- Отозвать: удалить строку и перезагрузить nginx.

### UI на проде

Карта и документация API — `http://<IP>/ui/` (`docs.html` — документация), по логину и паролю
(basic auth, файл `/etc/nginx/valhalla-ui.htpasswd`). Браузер ходит в API через `/ui/api/` под тем же
паролем — API-ключ в браузер не попадает. Документация на проде сама подставляет адрес сервера
и заголовок `X-Api-Key` в примеры cURL и коллекцию Postman.

```bash
# создать / сменить пароль (пользователь admin)
printf "admin:$(openssl passwd -apr1 '<пароль>')\n" > /etc/nginx/valhalla-ui.htpasswd
chown root:www-data /etc/nginx/valhalla-ui.htpasswd && chmod 640 /etc/nginx/valhalla-ui.htpasswd
systemctl reload nginx
```

UI обновляется вместе с кодом: `git pull` на сервере, перезагружать ничего не нужно.

Сейчас доступ идёт по HTTP — ключ и данные передаются открыто. Когда появится домен:
A-запись `route.<домен>` → IP сервера, затем `apt install certbot python3-certbot-nginx`,
`certbot --nginx -d route.<домен>`, `ufw allow 443/tcp`. Дополнительно можно ограничить доступ
IP-адресами своих серверов (`allow <IP>; deny all;` в `location /`).

## 2. Подготовка локальной машины (один раз)

```bash
cp .env.example .env
# PROD_HOST=deploy@<IP>
# PROD_DIR=/opt/valhalla
# PROD_KEEP=3
ssh deploy@<IP> true   # проверить, что вход по ключу работает без пароля
```

Локально нужны Docker (выделить ему ≥ 8 ГБ RAM), Python 3, rsync.

## 3. Обновление карты

### 3.1. Новые города в России

1. Город заведён в logist с правильными координатами центра.
2. Свежий дамп базы лежит в `../logist-db/`.
3. Собрать и проверить локально:
   ```bash
   ./scripts/update_cities.sh ../logist-db/app_courier_<дата>.sql.gz
   ```
   В конце: `108/108 городов ок` (или список городов, где маршрута нет).
4. Посмотреть на карте: http://localhost:8013.
5. Выложить — раздел 4.
6. Закоммитить изменённый `maps/cities.json`.

### 3.2. Город в новой стране (например, Турция)

1. В `maps/sources.txt` добавить ссылку на страну (для Турции строка уже есть — раскомментировать):
   ```
   https://download.geofabrik.de/europe/turkey-latest.osm.pbf
   ```
   Страны: https://download.geofabrik.de, отдельные области: https://download.openstreetmap.fr/extracts/.
   Имя файла должно оканчиваться на `-latest.osm.pbf`.
2. Дальше как в 3.1. Файл страны скачается один раз (Турция ~650 МБ), потом берётся из кэша.
3. Закоммитить `maps/sources.txt` и `maps/cities.json`.

### 3.3. Свежие данные OSM (новые улицы, дома) — раз в 1–3 месяца

```bash
./scripts/update_cities.sh ../logist-db/app_courier_<дата>.sql.gz --fresh
```

`--fresh` перекачивает все источники из `maps/sources.txt` (Россия ~4.2 ГБ, 8 параллельных потоков, ~20 мин).

### 3.4. Изменить зону вокруг города

В `maps/cities.json` поправить `radius_km` (половина стороны квадрата, км; по умолчанию 30,
Москва 60, СПб 50). Ручные значения сохраняются при следующем экспорте из дампа. Затем как в 3.1.

## 4. Выкладка на прод

```bash
./scripts/deploy_tiles.sh
```

Что происходит:
1. Проверка, что тайлы не устарели (архив новее файла карты).
2. `rsync` в `data/releases/<дата-время>/`; неизменённые файлы копируются на сервере, остальное — дельтой.
3. Симлинк `data/current` переключается на новую версию, контейнер пересоздаётся (простой — секунды).
4. Проверка: `/status` отвечает и строится тестовый маршрут.
5. Если проверка не прошла — **автоматический откат** на предыдущую версию, скрипт завершается с ошибкой.
6. Удаляются старые версии, кроме последних `PROD_KEEP` и активной.

### Откат вручную

```bash
./scripts/deploy_tiles.sh rollback
```

### Проверка прода

```bash
ssh deploy@<IP> 'curl -s localhost:8012/status; docker ps; readlink /opt/valhalla/data/current'
```

## 5. Обновление кода и конфигов на сервере

```bash
git push                                  # локально
ssh deploy@<IP> 'cd /opt/valhalla && git pull && docker compose -f docker-compose.prod.yml up -d'
```

Тайлы при этом не трогаются.

## 6. Если что-то пошло не так

| Симптом | Причина и что делать |
|---|---|
| `osmium` завершился с кодом 137 | Docker не хватает памяти. Docker Desktop → Settings → Resources → Memory ≥ 8 ГБ |
| Новый город не находится, хотя карта пересобрана | Сервис читает старый `valhalla_tiles.tar`. `update_cities.sh` удаляет его сам; при ручной сборке удалите `custom_files/valhalla_tiles*` и `admins.sqlite` |
| `deploy_tiles.sh`: «valhalla_tiles.tar старше …» | Карта нарезана, а тайлы не пересобраны — запустите `update_cities.sh` |
| Загрузка с Geofabrik очень медленная | Ограничение ~0.4 МБ/с на соединение; скрипт качает 8 потоками. При прерывании файл при следующем запуске скачается с начала |
| Город в `check_cities.py` с FAIL | Неверные координаты центра в logist или страна не добавлена в `maps/sources.txt` |
| Маршрут странно длинный в маленьком городе | Тестовая точка попала за город; проверьте на реальных адресах в UI |
| Контейнер на проде перезапускается | `ssh deploy@<IP> 'docker logs --tail 50 valhalla'`; откат — `deploy_tiles.sh rollback` |
| Вернуть Казахстан локально | Переложить `custom_files/disabled/kazakhstan/kazakhstan-latest.osm.pbf` в `custom_files/` и запустить сборку (или добавить страну в `maps/sources.txt` + города) |
