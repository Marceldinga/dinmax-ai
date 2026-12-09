import unittest
from unittest.mock import Mock, patch

import requests
from fastapi import HTTPException

from server.main import (
    _fetch_satellite_positions,
    _request_json,
    _weather_description,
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


class WeatherApiTests(unittest.TestCase):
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
