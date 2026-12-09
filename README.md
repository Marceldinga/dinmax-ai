# Sky Intelligence

Cross-platform Flutter satellite dashboard with a Railway-hosted FastAPI backend.

## Live features

- Current weather and a three-day forecast for cities worldwide, using Open-Meteo.
- Live satellite positions propagated from CelesTrak TLEs with Skyfield.
- Assistant chat that can fetch weather for a named city and answer satellite catalog questions.
- Current clock and searchable worldwide time zones.

The assistant is catalog/weather-grounded, not a general generative AI model. The weather and satellite providers are public services and can impose availability or usage limits.

## Run locally

Build the Flutter web client and serve it with its API from the same origin:

```powershell
flutter pub get
flutter build web --release --base-href /
python -m pip install -r server/requirements.txt
python -m uvicorn server.main:app --host 127.0.0.1 --port 8080
```

Open `http://127.0.0.1:8080`. The health endpoint is `/api/health`.

## Deploy on Railway

1. Push this folder to a GitHub repository.
2. In Railway, create a project and choose **Deploy from GitHub repo**.
3. Select the repository. Railway uses the included `Dockerfile` and `railway.toml`.
4. Wait for `/api/health` to pass, then open the Railway service's **Settings → Networking** and generate a public domain.

Railway builds the Flutter site and backend together. No weather API key is required.

## Tests

```powershell
flutter analyze
flutter test
python -m unittest server.test_main
```
