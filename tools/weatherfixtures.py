#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Made-up answers in Open-Meteo's shape, for Weather's tests (`docs/weather.md`).

    python3 tools/weatherfixtures.py          # writes tools/weather/*.json

**Made up, every number**, and shaped exactly as Open-Meteo answers the
request of `weather.md` 2.4 - `timeformat=unixtime`, `timezone=auto`, 48
hours and 10 days, the same keys in the same sections - so what the Weather
library reads in a test is what it reads from the service. The shape was
taken from one real answer, asked for once by hand; none of its numbers are
here.

Two users: `tools/test_weather.lua`, on this Mac, reads the files written
into `tools/weather/`, made at a fixed hour so a test's checks can name
times; and `tools/weatherpeer.py` serves the same scenarios to a booted
machine, made at the hour it is asked, so the window shows hours to come.

The scenarios:
- **mild**: a summer's day in a city of the south, partly cloudy, nothing
  worth a warning;
- **storm**: the same day with thunderstorms in the evening, 12 mm in one
  hour and gusts to 80 km/h;
- **snow**: a northern city at -12 under heavy snow;
- **far**: a city on the other side of the world, nine hours ahead of UTC;
- **heat34** and **heat36**: the mild day with one hour a degree under and
  a degree over the heat rule (35 degrees);
- and three that must be refused: **ragged** (an hourly array a value
  short), **badcode** (a weather code WMO does not list) and **nocurrent**.
"""

import json
import math
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "weather")

# The hour the files in tools/weather/ are made at: 6 December 2026, 20:00
# UTC - 17:00 in the city of the south.
FIXED = 1796587200

PLACES = {
    "south": {"lat": -34.91, "lon": -56.16, "offset": -10800, "zone": "America/Montevideo",
              "abbr": "GMT-3", "rise": (5, 37), "set": (19, 58)},
    "north": {"lat": 59.91, "lon": 10.75, "offset": 3600, "zone": "Europe/Oslo",
              "abbr": "GMT+1", "rise": (9, 11), "set": (15, 13)},
    "far": {"lat": 35.68, "lon": 139.69, "offset": 32400, "zone": "Asia/Tokyo",
            "abbr": "GMT+9", "rise": (6, 38), "set": (16, 28)},
}


def local_hour(t, offset):
    return ((t + offset) // 3600) % 24


def diurnal(t, offset, low, high):
    """A day's temperature: lowest at five in the morning, highest at three."""
    h = ((t + offset) % 86400) / 3600.0
    return low + (high - low) * (0.5 - 0.5 * math.cos((h - 5) / 10 * math.pi)) if 5 <= h <= 15 \
        else low + (high - low) * (0.5 + 0.5 * math.cos(((h - 15) % 24) / 14 * math.pi))


def answer(scenario, base):
    """The whole answer for `scenario`, its first hour `base` (a whole hour)."""
    kind = {"storm": "south", "heat34": "south", "heat36": "south", "ragged": "south",
            "badcode": "south", "nocurrent": "south", "mild": "south",
            "snow": "north", "far": "far"}[scenario]
    p = PLACES[kind]
    off = p["offset"]
    hours = [base + 3600 * i for i in range(48)]
    first_day = (base + off) // 86400 * 86400 - off
    days = [first_day + 86400 * i for i in range(10)]

    if kind == "north":
        low, high = -14.0, -9.0
    elif kind == "far":
        low, high = 4.0, 12.0
    else:
        low, high = 18.0, 27.0

    h = {k: [] for k in ("time", "temperature_2m", "weather_code", "precipitation_probability",
                         "precipitation", "wind_speed_10m", "wind_gusts_10m", "uv_index",
                         "visibility", "dew_point_2m", "relative_humidity_2m", "is_day",
                         "pressure_msl")}

    for i, t in enumerate(hours):
        lh = local_hour(t, off)
        day = 1 if p["rise"][0] <= lh < p["set"][0] + (1 if p["set"][1] >= 30 else 0) else 0
        temp = round(diurnal(t, off, low, high), 1)
        code, chance, rain, gust = (2 if day else 1), 5, 0.0, 22.0

        if kind == "north":
            code, chance, rain, gust = (75 if 3 <= i <= 14 else 71), 90, 0.8, 30.0
        elif kind == "far":
            code, chance, rain = (1 if day else 0), 0, 0.0
        elif scenario == "storm" and 2 <= i <= 6:
            code, chance, rain, gust = (95 if i != 4 else 96), 85, (12.0 if i == 4 else 4.0), \
                (80.0 if i == 4 else 50.0)
        elif lh in (21, 22):
            code, chance = 3, 20

        if scenario == "heat34" and i == 20:
            temp = 34.0
        if scenario == "heat36" and i == 20:
            temp = 36.0

        h["time"].append(t)
        h["temperature_2m"].append(temp)
        h["weather_code"].append(code)
        h["precipitation_probability"].append(chance)
        h["precipitation"].append(rain)
        h["wind_speed_10m"].append(round(gust * 0.6, 1))
        h["wind_gusts_10m"].append(gust)
        h["uv_index"].append(round(max(0.0, 7.5 * math.sin((lh - 6) / 14 * math.pi)), 2) if day else 0.0)
        h["visibility"].append(24140.0 if code < 45 else 3200.0)
        h["dew_point_2m"].append(round(temp - 7, 1))
        h["relative_humidity_2m"].append(64 if day else 78)
        h["is_day"].append(day)
        h["pressure_msl"].append(round(1012.0 - i * 0.1, 1))

    if scenario == "ragged":
        h["uv_index"].pop()
    if scenario == "badcode":
        h["weather_code"][9] = 42

    d = {k: [] for k in ("time", "weather_code", "temperature_2m_max", "temperature_2m_min",
                         "precipitation_probability_max", "precipitation_sum", "sunrise",
                         "sunset", "uv_index_max", "wind_gusts_10m_max")}

    for i, t in enumerate(days):
        mine = [k for k, ht in enumerate(hours) if t <= ht < t + 86400]
        temps = [h["temperature_2m"][k] for k in mine] or [low, high]
        codes = [h["weather_code"][k] for k in mine] or [2]
        d["time"].append(t)
        d["weather_code"].append(max(codes) if mine else (3 if i % 4 == 1 else 2))
        d["temperature_2m_max"].append(max(temps) if mine else high - (i % 3))
        d["temperature_2m_min"].append(min(temps) if mine else low - (i % 2))
        d["precipitation_probability_max"].append(
            max(h["precipitation_probability"][k] for k in mine) if mine else 10 * (i % 3))
        d["precipitation_sum"].append(
            round(sum(h["precipitation"][k] for k in mine), 1) if mine else 0.0)
        d["sunrise"].append(t + p["rise"][0] * 3600 + p["rise"][1] * 60)
        d["sunset"].append(t + p["set"][0] * 3600 + p["set"][1] * 60)
        d["uv_index_max"].append(7.5 if kind == "south" else 1.2)
        d["wind_gusts_10m_max"].append(max(h["wind_gusts_10m"][k] for k in mine) if mine else 25.0)

    now = base + 15 * 60
    first = 0
    current = {"time": now, "interval": 900, "temperature_2m": h["temperature_2m"][first],
               "apparent_temperature": round(h["temperature_2m"][first] + 1.0, 1),
               "relative_humidity_2m": h["relative_humidity_2m"][first],
               "weather_code": h["weather_code"][first], "is_day": h["is_day"][first],
               "wind_speed_10m": h["wind_speed_10m"][first], "wind_direction_10m": 45,
               "wind_gusts_10m": h["wind_gusts_10m"][first],
               "pressure_msl": h["pressure_msl"][first], "precipitation": 0.0}

    out = {
        "latitude": p["lat"] + 0.00666, "longitude": p["lon"] - 0.0329,
        "generationtime_ms": 0.43, "utc_offset_seconds": off, "timezone": p["zone"],
        "timezone_abbreviation": p["abbr"], "elevation": 31.0,
        "current_units": {"time": "unixtime", "interval": "seconds", "temperature_2m": "°C",
                          "apparent_temperature": "°C", "relative_humidity_2m": "%",
                          "weather_code": "wmo code", "is_day": "", "wind_speed_10m": "km/h",
                          "wind_direction_10m": "°", "wind_gusts_10m": "km/h",
                          "pressure_msl": "hPa", "precipitation": "mm"},
        "current": current,
        "hourly_units": {"time": "unixtime", "temperature_2m": "°C", "weather_code": "wmo code",
                         "precipitation_probability": "%", "precipitation": "mm",
                         "wind_speed_10m": "km/h", "wind_gusts_10m": "km/h", "uv_index": "",
                         "visibility": "m", "dew_point_2m": "°C", "relative_humidity_2m": "%",
                         "is_day": "", "pressure_msl": "hPa"},
        "hourly": h,
        "daily_units": {"time": "unixtime", "weather_code": "wmo code",
                        "temperature_2m_max": "°C", "temperature_2m_min": "°C",
                        "precipitation_probability_max": "%", "precipitation_sum": "mm",
                        "sunrise": "unixtime", "sunset": "unixtime", "uv_index_max": "",
                        "wind_gusts_10m_max": "km/h"},
        "daily": d,
    }

    if scenario == "nocurrent":
        del out["current"]

    return out


SCENARIOS = ("mild", "storm", "snow", "far", "heat34", "heat36", "ragged", "badcode", "nocurrent")


def text(scenario, base):
    return json.dumps(answer(scenario, base), separators=(",", ":"), ensure_ascii=False)


def main():
    os.makedirs(OUT, exist_ok=True)

    for s in SCENARIOS:
        with open(os.path.join(OUT, s + ".json"), "w", encoding="utf-8") as f:
            f.write(text(s, FIXED))

    print("weatherfixtures: %d answers into %s, made at %d"
          % (len(SCENARIOS), os.path.relpath(OUT, os.path.dirname(HERE)), FIXED))
    return 0


if __name__ == "__main__":
    sys.exit(main())
