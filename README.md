# Sky Intelligence

Cross-platform Flutter satellite dashboard with a Railway-hosted FastAPI backend.

## Live features

- Current weather and a three-day forecast for cities worldwide, using Open-Meteo.
- Live positions propagated with Skyfield from CelesTrak's active, analyst, and station orbital-element groups, including cataloged debris where elements are available.
- OpenAI reasoning assistant with live weather and orbital dashboard context; named-city weather and time questions use the app's live data services.
- Current clock and searchable worldwide time zones.

The assistant sends recent chat messages to OpenAI's Responses API using `gpt-6.2-sol` with high reasoning effort. Responses are not stored by the API, but provider usage may be billable. Current weather and city/time-zone lookups use Open-Meteo independently of the model.

The globe plots a sample of up to 1,500 objects so rotation remains smooth; the satellite directory searches the complete loaded catalog. The catalog count is not the same as the number of objects in the historical satellite catalog: only objects with usable published orbital elements can be propagated to a current position. CelesTrak refreshes group data on its own schedule, so this service caches the catalog for up to two hours.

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

Railway builds the Flutter site and backend together. No weather API key is required. Add `OPENAI_API_KEY` to the Railway service's Variables to enable hosted assistant replies; optionally set `OPENAI_MODEL` to use another compatible OpenAI model. Never commit the key to the repository.

## Tests

```powershell
flutter analyze
flutter test
python -m unittest server.test_main
```
