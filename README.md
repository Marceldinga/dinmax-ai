# Sky Intelligence

Cross-platform Flutter satellite dashboard with a Railway-hosted FastAPI backend.

## Live features

- Current weather and a three-day forecast for cities worldwide, using Open-Meteo.
- Live positions propagated with Skyfield from CelesTrak's active, analyst, and station orbital-element groups, including cataloged debris where elements are available.
- Local data assistant that searches the live satellite catalog and uses worldwide weather and city-time services.
- Current clock and searchable worldwide time zones.

The assistant does not use OpenAI or send questions to an external AI provider. It retrieves relevant records from the complete in-memory satellite catalog and queries Open-Meteo for live weather and city time. To improve its prompt suggestions, it stores anonymous counts by question category in SQLite; raw questions and chat messages are not retained. On Railway, attach a persistent volume mounted at `/data` so those counts survive redeployments.

This is a local retrieval-and-rules assistant, not a generative language model: it does not train model weights or answer arbitrary topics. Its aggregate memory changes which supported prompts it suggests most often.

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

Railway builds the Flutter site and backend together. No AI or weather API key is required. Attach a persistent volume to the service at `/data` for the anonymous question-category memory; without it, the memory database is stored in the container and resets when the service is replaced.

## Tests

```powershell
flutter analyze
flutter test
python -m unittest server.test_main
```
