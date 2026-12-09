from __future__ import annotations

from contextlib import closing
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import re
import sqlite3
import threading
import time
from typing import Literal
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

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
HTTP_HEADERS = {"User-Agent": "SkyIntelligence/1.0 (weather and orbital dashboard)"}
PROJECT_DIR = Path(__file__).resolve().parent.parent
ASSISTANT_MEMORY_PATH = Path(
    os.getenv(
        "RAILWAY_VOLUME_MOUNT_PATH",
        str(PROJECT_DIR / "server" / "data"),
    )
) / "question-memory.sqlite3"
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


class QuestionObservation(BaseModel):
    question: str = Field(min_length=1, max_length=3000)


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


ASSISTANT_INTENTS = {
    "weather": "Worldwide weather",
    "city_time": "City time",
    "catalog": "Satellite catalog",
    "satellite_lookup": "Satellite lookup",
    "orbital_science": "Orbital science",
    "question_trends": "Popular questions",
    "general": "Other questions",
}

ASSISTANT_PROMPTS = {
    "weather": "What is the weather in Tokyo, Japan?",
    "city_time": "What time is it in Tokyo?",
    "catalog": "How many satellites are tracked?",
    "satellite_lookup": "Where is the ISS?",
    "orbital_science": "What is orbital inclination?",
    "question_trends": "What topics are people asking about?",
    "general": "Explain how satellites stay in orbit.",
}


def _classify_question(question: str) -> str:
    normalized = question.casefold()
    if re.search(
        r"\b(what (?:topics|questions) (?:are )?people (?:ask|asking)|what do people ask|popular questions|most asked|common questions|trending topics)\b",
        normalized,
    ):
        return "question_trends"
    if re.search(
        r"\b(weather|forecast|conditions|temperature|rain|wind|humidity|snow|sunny)\b",
        normalized,
    ):
        return "weather"
    if re.search(r"\b(time|clock|timezone|time zone)\b", normalized):
        return "city_time"
    if re.search(r"\b(how many|catalog|tracked|total|count|coverage)\b", normalized):
        return "catalog"
    if re.search(
        r"\b(where is|where's|position|location|tell me about|details|norad|"
        r"selected|this satellite|its speed|its location)\b",
        normalized,
    ):
        return "satellite_lookup"
    if re.search(r"\b(orbit|orbital|tle|inclination|altitude|debris)\b", normalized):
        return "orbital_science"
    if re.search(r"\b(satellite|iss|starlink|hubble|noaa)\b", normalized):
        return "satellite_lookup"
    return "general"


def _question_memory_connection() -> sqlite3.Connection:
    ASSISTANT_MEMORY_PATH.parent.mkdir(parents=True, exist_ok=True)
    connection = sqlite3.connect(str(ASSISTANT_MEMORY_PATH), timeout=5)
    try:
        connection.execute(
            """
            CREATE TABLE IF NOT EXISTS assistant_intent_counts (
                intent TEXT PRIMARY KEY,
                count INTEGER NOT NULL,
                updated_at TEXT NOT NULL
            )
            """
        )
        connection.commit()
    except sqlite3.Error:
        connection.close()
        raise
    return connection


def _record_question_intent(intent: str) -> None:
    try:
        with closing(_question_memory_connection()) as connection:
            with connection:
                connection.execute(
                    """
                    INSERT INTO assistant_intent_counts (intent, count, updated_at)
                    VALUES (?, 1, ?)
                    ON CONFLICT(intent) DO UPDATE SET
                        count = assistant_intent_counts.count + 1,
                        updated_at = excluded.updated_at
                    """,
                    (intent, datetime.now(timezone.utc).isoformat()),
                )
    except (OSError, sqlite3.Error) as error:
        raise HTTPException(
            status_code=503,
            detail="Anonymous question-topic memory is temporarily unavailable.",
        ) from error


def _question_intent_counts() -> dict[str, int]:
    try:
        with closing(_question_memory_connection()) as connection:
            rows = connection.execute(
                "SELECT intent, count FROM assistant_intent_counts "
                "ORDER BY count DESC, intent"
            ).fetchall()
    except (OSError, sqlite3.Error) as error:
        raise HTTPException(
            status_code=503,
            detail="Anonymous question-topic memory is temporarily unavailable.",
        ) from error
    return {intent: count for intent, count in rows}


def _suggested_prompts() -> list[str]:
    counts = _question_intent_counts()
    ordered_intents = sorted(
        ASSISTANT_INTENTS,
        key=lambda intent: -counts.get(intent, 0),
    )
    return [ASSISTANT_PROMPTS[intent] for intent in ordered_intents[:4]]


@app.post("/api/chat/observe")
def observe_question(payload: QuestionObservation) -> dict[str, str]:
    intent = _classify_question(payload.question)
    _record_question_intent(intent)
    return {"status": "recorded", "intent": intent}


@app.get("/api/chat/trends")
def question_trends() -> dict:
    counts = _question_intent_counts()
    return {
        "topics": [
            {"intent": intent, "label": ASSISTANT_INTENTS[intent], "count": count}
            for intent, count in counts.items()
            if intent in ASSISTANT_INTENTS
        ],
        "suggestions": _suggested_prompts(),
        "retention": "anonymous topic counts only; question text is not stored",
    }


def _question_city(question: str) -> str:
    location_match = re.search(
        rf"\b(?:in|for|at)\s+(.+)$",
        question,
        re.IGNORECASE,
    )
    if location_match is None:
        return ""
    city = re.sub(r"[?!\.]+$", "", location_match.group(1).strip())
    city = re.sub(
        r"\s+(today|tonight|tomorrow|right now|currently)$",
        "",
        city,
        flags=re.IGNORECASE,
    )
    return city.strip()


def _weather_reply(question: str) -> str:
    city = _question_city(question)
    if not city:
        return "Tell me a city and country so I can look up the live weather."
    result = weather(city)
    location = result["location"]
    current = result["current"]
    units = result["units"]
    place = ", ".join(
        part
        for part in (location.get("name"), location.get("admin1"), location.get("country"))
        if part
    )
    reply = (
        f"Live weather for {place}: {current.get('description', 'unknown conditions')}, "
        f"{current.get('temperature_2m', 'unknown')} {units['temperature']}; "
        f"feels like {current.get('apparent_temperature', 'unknown')} "
        f"{units['temperature']}; humidity "
        f"{current.get('relative_humidity_2m', 'unknown')}%; wind "
        f"{current.get('wind_speed_10m', 'unknown')} {units['wind_speed']}. "
        f"Updated {current.get('time', 'unknown local time')}."
    )
    daily = result.get("daily", {})
    forecast_rows = zip(
        daily.get("time", [])[:3],
        daily.get("descriptions", []),
        daily.get("temperature_2m_max", []),
        daily.get("temperature_2m_min", []),
    )
    for forecast_date, description, high, low in forecast_rows:
        reply += (
            f" {forecast_date}: {description}, high {high} "
            f"{units['temperature']}, low {low} {units['temperature']}."
        )
    return reply


def _city_time_reply(question: str) -> str:
    city = _question_city(question)
    if not city:
        return "Tell me a city and country so I can look up its current local time."
    results = places(city).get("results") or []
    if not results:
        return f"I could not find {city}. Include its country for a more precise search."
    location = results[0]
    timezone_name = location.get("timezone")
    if not timezone_name:
        return f"I found {location.get('name', city)}, but no time zone was returned."
    try:
        current_time = datetime.now(timezone.utc).astimezone(ZoneInfo(timezone_name))
    except ZoneInfoNotFoundError as error:
        raise HTTPException(
            status_code=502,
            detail="The city provider returned an unsupported time zone.",
        ) from error
    display_location = ", ".join(
        part
        for part in (
            location.get("name"),
            location.get("admin1"),
            location.get("country"),
        )
        if part
    )
    return (
        f"It is {current_time.strftime('%H:%M')} on "
        f"{current_time.strftime('%A, %B %d, %Y')} in {display_location} "
        f"({timezone_name})."
    )


def _catalog_reply(question: str) -> str:
    catalog = satellite_positions()
    records = catalog["satellites"]
    category_counts: dict[str, int] = {}
    for record in records:
        category = record["category"].title()
        category_counts[category] = category_counts.get(category, 0) + 1
    categories = ", ".join(
        f"{category}: {count}"
        for category, count in sorted(category_counts.items())
    )
    loaded_groups = ", ".join(catalog.get("catalog_groups", []))
    coverage = "complete" if catalog.get("complete") else "partial"
    reply = (
        f"The live catalog currently has {catalog['count']:,} usable positions "
        f"from a {coverage} load of {loaded_groups or 'no catalog groups'}. "
        f"Altitude groups: {categories or 'not available'}. "
        f"Updated {catalog['updated_at_utc']}."
    )
    if catalog.get("warning"):
        reply += f" Warning: {catalog['warning']}"
    if re.search(r"\b(list|names|show)\b", question, re.IGNORECASE):
        names = ", ".join(record["name"] for record in records[:15])
        reply += f" First 15 catalog names: {names}."
    return reply


def _satellite_record_reply(
    question: str,
    context: dict,
) -> str | None:
    selected = context.get("selected_object")
    if (
        isinstance(selected, dict)
        and re.search(
            r"\b(selected|this satellite|this object)\b",
            question,
            re.IGNORECASE,
        )
    ):
        record = selected
        if context.get("catalog_status") == "demo data only":
            return (
                f"{record.get('name', 'Selected object')} (NORAD "
                f"{record.get('norad', 'unknown')}) is currently demo data; "
                "a live position is not available."
            )
    else:
        catalog = satellite_positions()
        records = catalog["satellites"]
        norad_match = re.search(
            r"\b(?:norad\s*)?(\d{3,8})\b",
            question,
            re.IGNORECASE,
        )
        record = None
        if norad_match:
            requested_id = int(norad_match.group(1))
            record = next(
                (item for item in records if item["norad"] == requested_id),
                None,
            )
        if record is None:
            stop_words = {
                "where",
                "is",
                "the",
                "tell",
                "me",
                "about",
                "details",
                "of",
                "its",
                "this",
                "satellite",
            }
            query_terms = {
                term
                for term in re.findall(r"[a-z0-9]+", question.casefold())
                if len(term) > 2 and term not in stop_words
            }
            matches = []
            for item in records:
                name_terms = set(re.findall(r"[a-z0-9]+", item["name"].casefold()))
                overlap = query_terms & name_terms
                if overlap:
                    matches.append((len(overlap), item))
            if matches:
                matches.sort(key=lambda result: result[0], reverse=True)
                record = matches[0][1]
    if record is None:
        return None
    return (
        f"{record.get('name', 'Selected object')} (NORAD "
        f"{record.get('norad', 'unknown')}): latitude "
        f"{record.get('latitude', 'unknown')}°, longitude "
        f"{record.get('longitude', 'unknown')}°, altitude "
        f"{record.get('altitude_km', record.get('altitude', 'unknown'))} km, "
        f"speed {record.get('speed_kmh', record.get('speed', 'unknown'))} km/h. "
        "Position is calculated from the latest available orbital elements."
    )


def _local_assistant_reply(question: str, context_text: str) -> str:
    if context_text:
        try:
            context = json.loads(context_text)
        except ValueError as error:
            raise HTTPException(
                status_code=422,
                detail="Assistant context must be valid JSON.",
            ) from error
        if not isinstance(context, dict):
            raise HTTPException(
                status_code=422,
                detail="Assistant context must be a JSON object.",
            )
    else:
        context = {}

    intent = _classify_question(question)
    if intent == "weather":
        return _weather_reply(question)
    if intent == "city_time":
        return _city_time_reply(question)
    if intent == "question_trends":
        counts = _question_intent_counts()
        if not counts:
            return (
                "I have not seen enough questions to show popular topics yet. "
                "Only anonymous topic counts are retained; no chat text is stored."
            )
        popular = ", ".join(
            f"{ASSISTANT_INTENTS[intent]} ({count})"
            for intent, count in list(counts.items())[:5]
            if intent in ASSISTANT_INTENTS
        )
        return f"Popular question topics from anonymous counts: {popular}."
    if intent == "catalog":
        return _catalog_reply(question)
    if intent == "satellite_lookup":
        reply = _satellite_record_reply(question, context)
        if reply is not None:
            return reply
        return (
            "I could not match that name or NORAD ID in the live catalog. "
            "Try a more specific satellite name or its catalog number."
        )
    if intent == "orbital_science":
        if re.search(r"\b(norad|catalog number)\b", question, re.IGNORECASE):
            return (
                "A NORAD catalog number is the unique numeric identifier assigned "
                "to a tracked space object. The live directory can search by name "
                "or that number."
            )
        if re.search(r"\b(tle|omm|orbital elements)\b", question, re.IGNORECASE):
            return (
                "Orbital elements describe an object's orbit and epoch. Sky "
                "Intelligence uses the latest available CelesTrak OMM elements "
                "with Skyfield to calculate current positions; stale or invalid "
                "elements may not produce a usable position."
            )
        if re.search(r"\b(inclination)\b", question, re.IGNORECASE):
            return (
                "Orbital inclination is the angle between an orbit's plane and "
                "Earth's equatorial plane. The live directory shows current "
                "position, altitude and speed; it does not expose every orbital "
                "element for every object."
            )
        if re.search(r"\b(altitude|orbit)\b", question, re.IGNORECASE):
            return (
                "Satellites stay in orbit because their sideways velocity and "
                "Earth's gravity continually balance into a curved path. Sky "
                "Intelligence calculates current positions from published "
                "orbital elements and groups objects by current altitude."
            )
    return (
        "I am Sky's local data assistant. I can look up current satellite "
        "positions, catalog totals, worldwide weather and city time, and explain "
        "basic orbital data. I do not send questions to an external AI provider."
    )


@app.post("/api/chat")
def chat(payload: ChatRequest) -> dict[str, str]:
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
    question = payload.messages[-1].content
    return {"reply": _local_assistant_reply(question, payload.context)}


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
