from __future__ import annotations

from datetime import datetime, timezone
from pathlib import Path
import threading
import time

import requests
from fastapi import FastAPI, HTTPException, Query
from fastapi.responses import FileResponse
from fastapi.staticfiles import StaticFiles
from skyfield.api import EarthSatellite, load, wgs84


OPEN_METEO_GEOCODING = "https://geocoding-api.open-meteo.com/v1/search"
OPEN_METEO_FORECAST = "https://api.open-meteo.com/v1/forecast"
CELESTRAK_TLE_URLS = (
    "https://celestrak.org/NORAD/elements/gp.php"
    "?GROUP=stations&FORMAT=tle",
    "https://celestrak.org/NORAD/elements/stations.txt",
    "https://www.celestrak.com/NORAD/elements/gp.php"
    "?GROUP=stations&FORMAT=tle",
)
TLE_MIRROR_URL = "https://tle.ivanstanojevic.me/api/tle"
TLE_MIRROR_IDS = (
    25544,
    20580,
    30276,
    43013,
    24876,
    41866,
    48274,
    49044,
    53239,
    54216,
    36086,
)
HTTP_HEADERS = {"User-Agent": "SkyIntelligence/1.0 (weather and orbital dashboard)"}
PROJECT_DIR = Path(__file__).resolve().parent.parent
STATIC_DIR = PROJECT_DIR / "static"
if not STATIC_DIR.is_dir():
    STATIC_DIR = PROJECT_DIR / "build" / "web"

WEATHER_CODES = {
    0: "Clear sky",
    1: "Mainly clear",
    2: "Partly cloudy",
    3: "Overcast",
    45: "Fog",
    48: "Depositing rime fog",
    51: "Light drizzle",
    53: "Moderate drizzle",
    55: "Dense drizzle",
    56: "Freezing drizzle",
    57: "Heavy freezing drizzle",
    61: "Light rain",
    63: "Moderate rain",
    65: "Heavy rain",
    66: "Freezing rain",
    67: "Heavy freezing rain",
    71: "Light snow",
    73: "Moderate snow",
    75: "Heavy snow",
    77: "Snow grains",
    80: "Light rain showers",
    81: "Moderate rain showers",
    82: "Violent rain showers",
    85: "Light snow showers",
    86: "Heavy snow showers",
    95: "Thunderstorm",
    96: "Thunderstorm with light hail",
    99: "Thunderstorm with heavy hail",
}

app = FastAPI(title="Sky Intelligence API", version="1.0.0")
_timescale = load.timescale(builtin=True)
_satellite_lock = threading.Lock()
_satellite_cache: tuple[float, dict] | None = None


def _request_json(url: str, params: dict[str, str], timeout: int = 15) -> dict:
    try:
        response = requests.get(
            url,
            params=params,
            headers=HTTP_HEADERS,
            timeout=timeout,
        )
        response.raise_for_status()
        return response.json()
    except (requests.RequestException, ValueError) as error:
        raise HTTPException(
            status_code=502,
            detail="The live data provider is temporarily unavailable.",
        ) from error


def _weather_description(code: int | None) -> str:
    if code is None:
        return "Unknown conditions"
    return WEATHER_CODES.get(code, "Unknown conditions")


@app.get("/api/health")
def health() -> dict[str, str]:
    return {"status": "ok", "service": "sky-intelligence"}


@app.get("/api/places")
def places(q: str = Query(min_length=2, max_length=100)) -> dict:
    result = _request_json(
        OPEN_METEO_GEOCODING,
        {"name": q, "count": "8", "language": "en", "format": "json"},
    )
    return {"results": result.get("results", [])}


@app.get("/api/weather")
def weather(city: str = Query(min_length=2, max_length=120)) -> dict:
    geocoding = _request_json(
        OPEN_METEO_GEOCODING,
        {"name": city, "count": "1", "language": "en", "format": "json"},
    )
    results = geocoding.get("results") or []
    if not results:
        raise HTTPException(
            status_code=404,
            detail=f"No city found for '{city}'. Try adding a country name.",
        )

    location = results[0]
    forecast = _request_json(
        OPEN_METEO_FORECAST,
        {
            "latitude": str(location["latitude"]),
            "longitude": str(location["longitude"]),
            "current": (
                "temperature_2m,relative_humidity_2m,apparent_temperature,"
                "is_day,precipitation,weather_code,wind_speed_10m,"
                "wind_direction_10m"
            ),
            "daily": (
                "weather_code,temperature_2m_max,temperature_2m_min,"
                "precipitation_probability_max"
            ),
            "timezone": "auto",
            "forecast_days": "3",
        },
    )
    current = forecast.get("current", {})
    current["description"] = _weather_description(current.get("weather_code"))
    daily = forecast.get("daily", {})
    daily["descriptions"] = [
        _weather_description(code) for code in daily.get("weather_code", [])
    ]

    return {
        "location": {
            "name": location.get("name"),
            "admin1": location.get("admin1"),
            "country": location.get("country"),
            "country_code": location.get("country_code"),
            "latitude": location.get("latitude"),
            "longitude": location.get("longitude"),
            "timezone": forecast.get("timezone", location.get("timezone")),
        },
        "current": current,
        "daily": daily,
        "units": {
            "temperature": forecast.get("current_units", {}).get(
                "temperature_2m", "°C"
            ),
            "wind_speed": forecast.get("current_units", {}).get(
                "wind_speed_10m", "km/h"
            ),
        },
        "source": "Open-Meteo",
        "updated_at_utc": datetime.now(timezone.utc).isoformat(),
    }


def _fetch_satellite_positions() -> dict:
    response_text = ""
    last_error: requests.RequestException | None = None
    for url in CELESTRAK_TLE_URLS:
        try:
            response = requests.get(url, headers=HTTP_HEADERS, timeout=25)
            response.raise_for_status()
            if response.text.strip():
                response_text = response.text
                break
        except requests.RequestException as error:
            last_error = error

    if not response_text:
        tle_lines: list[str] = []
        for norad in TLE_MIRROR_IDS:
            try:
                response = requests.get(
                    f"{TLE_MIRROR_URL}/{norad}",
                    headers=HTTP_HEADERS,
                    timeout=15,
                )
                response.raise_for_status()
                tle = response.json()
                name = tle.get("name")
                line1 = tle.get("line1")
                line2 = tle.get("line2")
                if name and line1 and line2:
                    tle_lines.extend((str(name).strip(), str(line1).strip(), str(line2).strip()))
            except (requests.RequestException, ValueError):
                continue
        response_text = "\n".join(tle_lines)

    if not response_text:
        detail = "CelesTrak and the TLE mirror are temporarily unavailable."
        raise HTTPException(status_code=502, detail=detail) from last_error

    lines = response_text.splitlines()
    now = _timescale.now()
    satellites: dict[int, EarthSatellite] = {}

    for index in range(len(lines) - 2):
        name = lines[index].strip()
        line1 = lines[index + 1].strip()
        line2 = lines[index + 2].strip()
        if not line1.startswith("1 ") or not line2.startswith("2 "):
            continue
        try:
            satellite = EarthSatellite(line1, line2, name, _timescale)
            satellites[satellite.model.satnum] = satellite
        except (ValueError, TypeError):
            continue

    records = []
    failed = 0
    for satellite in satellites.values():
        try:
            position = satellite.at(now)
            if position.message:
                failed += 1
                continue
            geographic = wgs84.geographic_position_of(position)
            xyz = geographic.itrs_xyz.km
            altitude = float(geographic.elevation.km)
            if altitude < 0:
                failed += 1
                continue
            category = "LOW" if altitude < 2000 else "MEDIUM" if altitude < 35000 else "HIGH"
            records.append(
                {
                    "name": satellite.name,
                    "norad": satellite.model.satnum,
                    "latitude": float(geographic.latitude.degrees),
                    "longitude": float(geographic.longitude.degrees),
                    "altitude_km": altitude,
                    "speed_kmh": float(
                        sum(component * component for component in position.velocity.km_per_s)
                        ** 0.5
                        * 3600
                    ),
                    "category": category,
                    "x": float(xyz[0]),
                    "y": float(xyz[1]),
                    "z": float(xyz[2]),
                    "element_age_days": abs(now.tt - satellite.epoch.tt),
                }
            )
        except (ArithmeticError, ValueError, TypeError):
            failed += 1

    if not records:
        raise HTTPException(
            status_code=502,
            detail="The orbital catalog was received, but no positions could be calculated.",
        )

    return {
        "updated_at_utc": now.utc_iso(),
        "count": len(records),
        "failed": failed,
        "satellites": records,
    }


@app.get("/api/satellites")
def satellite_positions() -> dict:
    global _satellite_cache
    with _satellite_lock:
        now = time.monotonic()
        if _satellite_cache and now - _satellite_cache[0] < 60:
            return _satellite_cache[1]
        result = _fetch_satellite_positions()
        _satellite_cache = (now, result)
        return result


if not STATIC_DIR.is_dir():
    raise RuntimeError(f"Flutter web build is missing: {STATIC_DIR}")

app.mount("/", StaticFiles(directory=STATIC_DIR, html=True), name="web")
