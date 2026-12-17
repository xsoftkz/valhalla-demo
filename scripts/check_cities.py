#!/usr/bin/env python3
"""Проверка карты: в каждом городе из maps/cities.json строит авто-маршрут
от центра до точки ~3 км к северо-востоку. Печатает города, где маршрута нет.

  python3 scripts/check_cities.py [http://localhost:8012]
"""
import json, os, sys, urllib.request

API = sys.argv[1] if len(sys.argv) > 1 else "http://localhost:8012"
cities = json.load(open(os.path.join(os.path.dirname(__file__), "..", "maps", "cities.json"), encoding="utf8"))
bad = []
for c in cities:
    body = {"locations": [{"lat": c["lat"], "lon": c["lng"]},
                          {"lat": c["lat"] + 0.02, "lon": c["lng"] + 0.03}],
            "costing": "auto", "units": "kilometers"}
    req = urllib.request.Request(f"{API}/route", json.dumps(body).encode(), {"Content-Type": "application/json"})
    try:
        s = json.load(urllib.request.urlopen(req, timeout=30))["trip"]["summary"]
        print(f"ok   {c['name']:<20} {s['length']:6.1f} км {s['time'] / 60:5.1f} мин")
    except Exception as e:
        msg = e.read().decode()[:120] if hasattr(e, "read") else str(e)
        print(f"FAIL {c['name']:<20} {msg}"); bad.append(c["name"])
print(f"\n{len(cities) - len(bad)}/{len(cities)} городов ок" + (f"; нет маршрута: {', '.join(bad)}" if bad else ""))
sys.exit(1 if bad else 0)
