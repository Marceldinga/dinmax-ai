import unittest
from unittest.mock import Mock, patch

import requests
from fastapi import HTTPException

from server.main import (
    ChatMessage,
    ChatRequest,
    _fetch_satellite_positions,
    _request_json,
    _weather_description,
    chat,
    places,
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
    @patch("server.main.OPENAI_API_KEY", "unit-test-key")
    @patch("server.main.requests.post")
    def test_chat_uses_high_reasoning_and_returns_model_text(self, post):
        response = Mock()
        response.json.return_value = {
            "output": [
                {
                    "type": "message",
                    "content": [
                        {"type": "output_text", "text": "A reasoned answer."}
                    ],
                }
            ]
        }
        post.return_value = response

        result = chat(
            ChatRequest(
                messages=[ChatMessage(role="user", content="Explain an orbit.")],
                context='{"catalog_count":17495}',
            )
        )

        self.assertEqual(result, {"reply": "A reasoned answer."})
        request = post.call_args
        self.assertEqual(request.args[0], "https://api.openai.com/v1/responses")
        self.assertEqual(request.kwargs["headers"]["Authorization"], "Bearer unit-test-key")
        self.assertEqual(request.kwargs["json"]["model"], "gpt-6.2-sol")
        self.assertEqual(request.kwargs["json"]["reasoning"], {"effort": "high"})
        self.assertFalse(request.kwargs["json"]["store"])
        self.assertIn("17495", request.kwargs["json"]["input"][0]["content"])

    @patch("server.main.OPENAI_API_KEY", None)
    def test_chat_reports_missing_provider_key(self):
        with self.assertRaises(HTTPException) as raised:
            chat(
                ChatRequest(
                    messages=[ChatMessage(role="user", content="Explain an orbit.")]
                )
            )

        self.assertEqual(raised.exception.status_code, 503)
        self.assertIn("OPENAI_API_KEY", raised.exception.detail)

    @patch("server.main.OPENAI_API_KEY", "unit-test-key")
    @patch("server.main.requests.post")
    def test_chat_reports_provider_quota_errors(self, post):
        error_response = Mock(status_code=429)
        response = Mock()
        response.raise_for_status.side_effect = requests.HTTPError(
            response=error_response
        )
        post.return_value = response

        with self.assertRaises(HTTPException) as raised:
            chat(
                ChatRequest(
                    messages=[ChatMessage(role="user", content="Explain an orbit.")]
                )
            )

        self.assertEqual(raised.exception.status_code, 503)
        self.assertIn("quota", raised.exception.detail)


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


if __name__ == "__main__":
    unittest.main()
