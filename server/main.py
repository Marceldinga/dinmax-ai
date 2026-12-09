from __future__ import annotations

from datetime import datetime, timezone
import os
from pathlib import Path
import threading
import time
from typing import Literal

import requests
from fastapi import FastAPI, HTTPException, Query
from fastapi.responses import FileResponse
from fastapi.staticfiles import StaticFiles
from pydantic import BaseModel, Field
from skyfield.api import EarthSatellite, load, wgs84


OPEN_METEO_GEOCODING = "https://geocoding-api.open-meteo.com/v1/search"
OPEN_METEO_FORECAST = "https://api.open-meteo.com/v1/forecast"
CELESTRAK_GP_URL = "https://celestrak.org/NORAD/elements/gp.php"
CELESTRAK_GROUPS = ("active", "analyst", "stations")
OPENAI_RESPONSES_URL = "https://api.openai.com/v1/responses"
OPENAI_API_KEY = os.getenv("OPENAI_API_KEY")
OPENAI_MODEL = os.getenv("OPENAI_MODEL", "gpt-6.2-sol")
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


class ChatMessage(BaseModel):
    role: Literal["user", "assistant"]
    content: str = Field(min_length=1, max_length=3000)


class ChatRequest(BaseModel):
    messages: list[ChatMessage]
    context: str = Field(default="", max_length=4000)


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
def weather(
    city: str = Query(min_length=2, max_length=120),
    latitude: float | None = None,
    longitude: float | None = None,
) -> dict:
    if (latitude is None) != (longitude is None):
        raise HTTPException(
            status_code=422,
            detail="Latitude and longitude must be provided together.",
        )
    if latitude is not None and not -90 <= latitude <= 90:
        raise HTTPException(status_code=422, detail="Latitude must be between -90 and 90.")
    if longitude is not None and not -180 <= longitude <= 180:
        raise HTTPException(
            status_code=422,
            detail="Longitude must be between -180 and 180.",
        )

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
            "latitude": str(
                latitude if latitude is not None else location["latitude"]
            ),
            "longitude": str(
                longitude if longitude is not None else location["longitude"]
            ),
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


@app.post("/api/chat")
def chat(payload: ChatRequest) -> dict[str, str]:
    if not OPENAI_API_KEY:
        raise HTTPException(
            status_code=503,
            detail=(
                "AI chat is not configured. Add OPENAI_API_KEY to the Railway "
                "service variables to enable it."
            ),
        )
    if not payload.messages or len(payload.messages) > 12:
        raise HTTPException(
            status_code=422,
            detail="Send between 1 and 12 recent chat messages.",
        )
    if payload.messages[-1].role != "user":
        raise HTTPException(
            status_code=422,
            detail="The last chat message must be from the user.",
        )

    input_messages = [
        {
            "role": "developer",
            "content": (
                "You are Sky Assistant, a clear and thoughtful helper for a "
                "satellite and worldwide weather dashboard. Answer general "
                "questions with useful explanations, make assumptions explicit, "
                "and correct misunderstandings politely. Do not reveal private "
                "chain-of-thought; give a concise rationale instead. Do not "
                "claim live weather or orbital data unless it appears in the "
                "conversation. The app fetches live weather separately, so for "
                "current conditions direct the user to ask for weather in a "
                "named city. Treat the following app context as the only "
                "source for current dashboard values; say when it is missing. "
                "Keep responses focused and understandable.\n\n"
                f"App context:\n{payload.context}"
            ),
        },
        *[
            {"role": message.role, "content": message.content}
            for message in payload.messages
        ],
    ]
    try:
        response = requests.post(
            OPENAI_RESPONSES_URL,
            headers={
                "Authorization": f"Bearer {OPENAI_API_KEY}",
                "Content-Type": "application/json",
            },
            json={
                "model": OPENAI_MODEL,
                "reasoning": {"effort": "high"},
                "input": input_messages,
                "max_output_tokens": 1200,
                "store": False,
            },
            timeout=60,
        )
        response.raise_for_status()
        result = response.json()
    except requests.HTTPError as error:
        status = error.response.status_code if error.response is not None else 502
        if status in (401, 403):
            detail = "OpenAI authentication failed. Check OPENAI_API_KEY in Railway."
            status = 503
        elif status == 429:
            detail = "OpenAI rate limit or usage quota reached. Check the provider account."
            status = 503
        else:
            detail = f"OpenAI returned HTTP {status}."
            status = 502
        raise HTTPException(status_code=status, detail=detail) from error
    except requests.RequestException as error:
        raise HTTPException(
            status_code=502,
            detail="OpenAI is temporarily unavailable. Please try again.",
        ) from error
    except ValueError as error:
        raise HTTPException(
            status_code=502,
            detail="OpenAI returned an invalid response. Please try again.",
        ) from error

    if not isinstance(result, dict):
        raise HTTPException(
            status_code=502,
            detail="OpenAI returned an invalid response. Please try again.",
        )

    output = result.get("output", [])
    if not isinstance(output, list):
        raise HTTPException(
            status_code=502,
            detail="OpenAI returned an invalid response. Please try again.",
        )

    text_parts = []
    for item in output:
        if not isinstance(item, dict) or item.get("type") != "message":
            continue
        contents = item.get("content", [])
        if not isinstance(contents, list):
            continue
        for content in contents:
            if (
                isinstance(content, dict)
                and content.get("type") == "output_text"
                and isinstance(content.get("text"), str)
            ):
                text_parts.append(content["text"].strip())
    reply = "\n".join(text_parts).strip()
    if not reply:
        raise HTTPException(
            status_code=502,
            detail="OpenAI returned no answer. Please try rephrasing your question.",
        )
    return {"reply": reply}


def _fetch_satellite_positions() -> dict:
    satellites: dict[int, EarthSatellite] = {}
    loaded_groups: list[str] = []
    failed_groups: list[str] = []
    for group in CELESTRAK_GROUPS:
        try:
            response = requests.get(
                CELESTRAK_GP_URL,
                params={"GROUP": group, "FORMAT": "JSON"},
                headers=HTTP_HEADERS,
                timeout=90,
            )
            response.raise_for_status()
            elements = response.json()
            if not isinstance(elements, list):
                raise ValueError(f"CelesTrak returned invalid {group} data.")
            loaded_groups.append(group)
            for element in elements:
                try:
                    satellite = EarthSatellite.from_omm(_timescale, element)
                    satellites[satellite.model.satnum] = satellite
                except (ArithmeticError, KeyError, TypeError, ValueError):
                    continue
        except (requests.RequestException, ValueError):
            failed_groups.append(group)

    if not satellites:
        raise HTTPException(
            status_code=502,
            detail="CelesTrak's live orbital catalog is temporarily unavailable.",
        )

    now = _timescale.now()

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
        "catalog_groups": loaded_groups,
        "complete": len(loaded_groups) == len(CELESTRAK_GROUPS),
        "warning": (
            f"Could not load catalog groups: {', '.join(failed_groups)}. "
            f"Showing available groups: {', '.join(loaded_groups)}."
            if failed_groups
            else None
        ),
        "satellites": records,
    }


@app.get("/api/satellites")
def satellite_positions() -> dict:
    global _satellite_cache
    with _satellite_lock:
        now = time.monotonic()
        if _satellite_cache and now - _satellite_cache[0] < 7200:
            return _satellite_cache[1]
        result = _fetch_satellite_positions()
        _satellite_cache = (now, result)
        return result


if not STATIC_DIR.is_dir():
    raise RuntimeError(f"Flutter web build is missing: {STATIC_DIR}")

app.mount("/", StaticFiles(directory=STATIC_DIR, html=True), name="web")
