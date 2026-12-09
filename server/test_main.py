import unittest
from unittest.mock import patch

import requests
from fastapi import HTTPException

from server.main import _request_json, _weather_description, weather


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
