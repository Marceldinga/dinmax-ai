from contextlib import closing
from pathlib import Path
import sqlite3
import tempfile
import unittest
from unittest.mock import Mock, patch

import requests
from fastapi import HTTPException

from server.main import (
    ChatRequest,
    QuestionObservation,
    _classify_question,
    _fetch_satellite_positions,
    _intelligence_snapshot,
    _record_question_intent,
    _request_json,
    _weather_description,
    chat,
    observe_question,
    places,
    question_trends,
    weather,
)


class SatelliteCatalogTests(unittest.TestCase):
    @staticmethod
    def _omm_element():
        return {
            "OBJECT_NAME": "TEST DEBRIS",
            "OBJECT_ID": "2026-001A",
            "EPOCH": "2026-12-08T23:07:49.166400",
            "MEAN_MOTION": 15.5,
            "ECCENTRICITY": 0.0007,
            "INCLINATION": 51.6,
            "RA_OF_ASC_NODE": 155.5,
            "ARG_OF_PERICENTER": 109.3,
            "MEAN_ANOMALY": 250.8,
            "EPHEMERIS_TYPE": 0,
            "CLASSIFICATION_TYPE": "U",
            "NORAD_CAT_ID": 100001,
            "ELEMENT_SET_NO": 999,
            "REV_AT_EPOCH": 12345,
            "BSTAR": 0.0001,
            "MEAN_MOTION_DOT": 0.00001,
            "MEAN_MOTION_DDOT": 0,
        }

    @patch("server.main.requests.get")
    def test_loads_full_catalog_groups_and_supports_six_digit_ids(self, get):
        response = Mock()
        response.json.return_value = [self._omm_element()]
        get.return_value = response

        result = _fetch_satellite_positions()

        self.assertTrue(result["complete"])
        self.assertEqual(result["catalog_groups"], ["active", "analyst", "stations"])
        self.assertEqual(result["count"], 1)
        self.assertEqual(result["satellites"][0]["norad"], 100001)
        self.assertGreater(result["satellites"][0]["period_min"], 0)
        self.assertIn(result["satellites"][0]["orbit_class"], {"LEO", "MEO", "GEO", "HEO"})
        self.assertEqual(
            [call.kwargs["params"]["GROUP"] for call in get.call_args_list],
            ["active", "analyst", "stations"],
        )

    @patch("server.main.requests.get")
    def test_reports_partial_catalog_when_a_group_fails(self, get):
        response = Mock()
        response.json.return_value = [self._omm_element()]
        get.side_effect = [
            response,
            requests.RequestException("temporarily rate limited"),
            response,
        ]

        result = _fetch_satellite_positions()

        self.assertFalse(result["complete"])
        self.assertIn("analyst", result["warning"])
        self.assertEqual(result["catalog_groups"], ["active", "stations"])


class AssistantApiTests(unittest.TestCase):
    @patch("server.main.weather")
    def test_local_chat_uses_live_weather_without_external_model(self, live_weather):
        live_weather.return_value = {
            "location": {
                "name": "Yaounde",
                "admin1": "Centre",
                "country": "Cameroon",
            },
            "current": {
                "description": "Light rain",
                "temperature_2m": 22.4,
                "apparent_temperature": 23,
                "relative_humidity_2m": 80,
                "wind_speed_10m": 5,
                "time": "2026-12-09T08:00",
            },
            "units": {"temperature": "°C", "wind_speed": "km/h"},
            "daily": {
                "time": ["2026-12-09"],
                "descriptions": ["Light rain"],
                "temperature_2m_max": [25],
                "temperature_2m_min": [19],
            },
        }

        result = chat(
            ChatRequest(
                messages=[
                    {"role": "user", "content": "What is the weather in Yaounde?"}
                ]
            )
        )

        self.assertIn("Yaounde", result["reply"])
        self.assertIn("22.4 °C", result["reply"])
        self.assertIn("Light rain", result["reply"])
        live_weather.assert_called_once_with("Yaounde")

    @patch("server.main.satellite_positions")
    def test_local_chat_searches_the_full_live_catalog(self, live_catalog):
        live_catalog.return_value = {
            "count": 1,
            "updated_at_utc": "2026-12-09T00:00:00Z",
            "satellites": [
                {
                    "name": "ISS (ZARYA)",
                    "norad": 25544,
                    "latitude": 12.5,
                    "longitude": -70.2,
                    "altitude_km": 418,
                    "speed_kmh": 27600,
                }
            ],
        }

        result = chat(
            ChatRequest(
                messages=[{"role": "user", "content": "Where is the ISS?"}],
                context='{"catalog_count":1}',
            )
        )

        self.assertIn("ISS (ZARYA)", result["reply"])
        self.assertIn("NORAD 25544", result["reply"])
        self.assertIn("12.5°", result["reply"])
        live_catalog.assert_called_once()

    @patch("server.main.places")
    def test_local_chat_converts_city_time_without_external_model(self, place_search):
        place_search.return_value = {
            "results": [
                {
                    "name": "Yaounde",
                    "country": "Cameroon",
                    "timezone": "Africa/Douala",
                }
            ]
        }

        result = chat(
            ChatRequest(
                messages=[
                    {
                        "role": "user",
                        "content": "What time is it in Yaounde, Cameroon?",
                    }
                ]
            )
        )

        self.assertIn("Yaounde, Cameroon", result["reply"])
        self.assertIn("Africa/Douala", result["reply"])
        place_search.assert_called_once_with("Yaounde, Cameroon")

    def test_question_memory_persists_only_aggregate_categories(self):
        question = "What is the weather in Yaounde, Cameroon?"
        with tempfile.TemporaryDirectory() as directory:
            memory_path = Path(directory) / "memory.sqlite3"
            with patch("server.main.ASSISTANT_MEMORY_PATH", memory_path):
                first = observe_question(QuestionObservation(question=question))
                observe_question(QuestionObservation(question="Weather in Tokyo?"))

                with closing(sqlite3.connect(memory_path)) as connection:
                    rows = connection.execute(
                        "SELECT intent, count FROM assistant_intent_counts"
                    ).fetchall()

                stored_bytes = memory_path.read_bytes()

        self.assertEqual(first["intent"], "weather")
        self.assertEqual(rows, [("weather", 2)])
        self.assertNotIn(question.encode(), stored_bytes)

    def test_trends_sort_anonymous_topic_counts_into_prompts(self):
        with tempfile.TemporaryDirectory() as directory:
            memory_path = Path(directory) / "memory.sqlite3"
            with patch("server.main.ASSISTANT_MEMORY_PATH", memory_path):
                _record_question_intent("weather")
                _record_question_intent("weather")
                _record_question_intent("city_time")

                result = question_trends()

        self.assertEqual(result["topics"][0]["intent"], "weather")
        self.assertEqual(result["topics"][0]["count"], 2)
        self.assertEqual(result["suggestions"][0], "What is the weather in Tokyo, Japan?")
        self.assertIn("question text is not stored", result["retention"])

    def test_trending_prompt_reads_aggregate_memory(self):
        with tempfile.TemporaryDirectory() as directory:
            memory_path = Path(directory) / "memory.sqlite3"
            with patch("server.main.ASSISTANT_MEMORY_PATH", memory_path):
                _record_question_intent("satellite_lookup")
                _record_question_intent("satellite_lookup")

                result = chat(
                    ChatRequest(
                        messages=[
                            {
                                "role": "user",
                                "content": "What topics are people asking about?",
                            }
                        ]
                    )
                )

        self.assertIn("Satellite lookup (2)", result["reply"])
        self.assertEqual(
            _classify_question("What topics are people asking about?"),
            "question_trends",
        )

    def test_selected_demo_data_is_not_claimed_as_live(self):
        result = chat(
            ChatRequest(
                messages=[
                    {"role": "user", "content": "Tell me about this satellite"}
                ],
                context=(
                    '{"catalog_status":"demo data only",'
                    '"selected_object":{"name":"ISS (ZARYA)","norad":25544}}'
                ),
            )
        )

        self.assertIn("currently demo data", result["reply"])
        self.assertIn("live position is not available", result["reply"])

    def test_local_chat_rejects_malformed_context(self):
        with self.assertRaises(HTTPException) as raised:
            chat(
                ChatRequest(
                    messages=[{"role": "user", "content": "Where is the ISS?"}],
                    context="not JSON",
                )
            )

        self.assertEqual(raised.exception.status_code, 422)


class WeatherApiTests(unittest.TestCase):
    @patch("server.main._request_json")
    def test_places_returns_global_city_and_timezone_matches(self, request_json):
        request_json.return_value = {
            "results": [
                {
                    "name": "Yaounde",
                    "country": "Cameroon",
                    "timezone": "Africa/Douala",
                },
                {
                    "name": "Yaounde",
                    "country": "United States",
                    "timezone": "America/Los_Angeles",
                },
            ]
        }

        result = places("Yaounde")

        self.assertEqual(len(result["results"]), 2)
        self.assertEqual(result["results"][0]["country"], "Cameroon")
        self.assertEqual(result["results"][0]["timezone"], "Africa/Douala")

    @patch("server.main._request_json")
    def test_weather_resolves_city_and_returns_current_conditions(self, request_json):
        request_json.side_effect = [
            {
                "results": [
                    {
                        "name": "Tokyo",
                        "admin1": "Tokyo",
                        "country": "Japan",
                        "country_code": "JP",
                        "latitude": 35.6762,
                        "longitude": 139.6503,
                    }
                ]
            },
            {
                "timezone": "Asia/Tokyo",
                "current": {
                    "temperature_2m": 22.4,
                    "weather_code": 1,
                },
                "current_units": {"temperature_2m": "°C"},
                "daily": {"weather_code": [1]},
            },
        ]

        result = weather("Tokyo")

        self.assertEqual(result["location"]["country"], "Japan")
        self.assertEqual(result["current"]["description"], "Mainly clear")
        self.assertEqual(result["daily"]["descriptions"], ["Mainly clear"])
        self.assertEqual(result["source"], "Open-Meteo")

    @patch("server.main._request_json")
    def test_weather_uses_selected_city_coordinates(self, request_json):
        request_json.side_effect = [
            {
                "results": [
                    {
                        "name": "Paris",
                        "country": "France",
                        "latitude": 48.8566,
                        "longitude": 2.3522,
                    }
                ]
            },
            {"current": {}, "current_units": {}, "daily": {}},
        ]

        weather("Paris, France", latitude=48.9, longitude=2.4)

        self.assertEqual(request_json.call_args_list[1].args[1]["latitude"], "48.9")
        self.assertEqual(request_json.call_args_list[1].args[1]["longitude"], "2.4")

    @patch("server.main._request_json")
    def test_weather_requires_coordinate_pair(self, request_json):
        with self.assertRaises(HTTPException) as raised:
            weather("Tokyo", latitude=35.0)

        self.assertEqual(raised.exception.status_code, 422)
        request_json.assert_not_called()

    @patch("server.main._request_json")
    def test_weather_reports_unknown_city(self, request_json):
        request_json.return_value = {"results": []}

        with self.assertRaises(HTTPException) as raised:
            weather("No such city")

        self.assertEqual(raised.exception.status_code, 404)

    @patch("server.main.requests.get")
    def test_provider_errors_are_reported_as_gateway_errors(self, get):
        get.side_effect = requests.Timeout("provider timed out")

        with self.assertRaises(HTTPException) as raised:
            _request_json("https://example.test", {})

        self.assertEqual(raised.exception.status_code, 502)

    def test_weather_code_fallback_is_explicit(self):
        self.assertEqual(_weather_description(999), "Unknown conditions")


class PublicIntelligenceTests(unittest.TestCase):
    def test_partial_provider_failure_does_not_hide_available_observations(self):
        def provider(url, params=None):
            if "planetary_k_index_1m" in url:
                return (
                    [
                        ["time_tag", "estimated_kp"],
                        ["2026-12-09 00:01:00", "3.33"],
                    ],
                    None,
                )
            if "earthquake.usgs.gov" in url:
                return (
                    {
                        "features": [
                            {
                                "id": "test-quake",
                                "geometry": {"coordinates": [-122.1, 38.2, 4.0]},
                                "properties": {
                                    "mag": 2.4,
                                    "place": "Test region",
                                    "time": 1796774400000,
                                },
                            }
                        ]
                    },
                    None,
                )
            if "rtsw_wind_1m" in url:
                return (
                    [
                        {"time_tag": "2026-12-09T12:02:00", "proton_speed": 410},
                        {"time_tag": "2026-12-09T12:01:00", "proton_speed": 400},
                    ],
                    None,
                )
            return None, "provider unavailable"

        with (
            patch("server.main._intelligence_cache", None),
            patch("server.main._fetch_optional_json", side_effect=provider),
        ):
            result = _intelligence_snapshot(38.9, -77.0)

        self.assertEqual(result["space_weather"]["kp_index"], 3.33)
        self.assertEqual(result["space_weather"]["solar_wind_speed_kms"], 410)
        self.assertEqual(
            result["space_weather"]["solar_wind_time"], "2026-12-09T12:02:00"
        )
        self.assertEqual(result["earthquakes"][0]["place"], "Test region")
        self.assertEqual(
            next(
                source["status"]
                for source in result["sources"]
                if source["key"] == "solar_xray"
            ),
            "unavailable",
        )
        self.assertIn("Not an emergency", result["limitations"])


if __name__ == "__main__":
    unittest.main()
