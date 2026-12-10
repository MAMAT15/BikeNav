# BikeNav live transit service

This is a standalone proxy for live subway and NYC Ferry data from
[mtaapi.dev](https://www.mtaapi.dev/). It runs independently of `backend/`:
it does not connect to Supabase, read `DATABASE_URL`, or modify the existing
Render backend.

## Deploy as a separate Render service

Create a new **Web Service** in the separate Render account and connect this
repository. Set **Root Directory** to `transit-api`; use `npm install` as the
build command and `npm start` as the start command. Render provides `PORT`.

Add `MTA_API_KEY` as a secret environment variable in that service. Create the
key in the mtaapi.dev dashboard; do not put it in this repository or in the
mobile app. The hosted mtaapi.dev API currently offers a 7-day trial and paid
plans afterward, so check its current pricing before relying on it.

The service provides:

- `GET /health`
- `GET /v1/subway/network`
- `GET /v1/subway/arrivals?stopId=A27&route=A`
- `GET /v1/nyc-ferry/stops`
- `GET /v1/nyc-ferry/arrivals?stop=17`

Successful responses use the JSON shapes returned by `mta-js`. Requests are
cached briefly and rate-limited; upstream errors are returned without exposing
the API key or provider response.
The station and route network is cached in service memory for 24 hours. On a
cold start, the proxy requests the route list and each subway route pattern
from mtaapi.dev to rebuild that cache. The mobile app gets one compact response
instead of downloading the roughly 20 MB MTA GTFS archive. Train travel times
are estimated from route stops; live arrivals are fetched separately.

## Point the Flutter app at the new service

Build or run the app with the base URL Render assigns to the new service:

```powershell
flutter run --dart-define=MTA_TRANSIT_API_URL=https://YOUR-TRANSIT-SERVICE.onrender.com
```

The app's existing published-schedule routing continues to work separately.
Live train predictions appear with the schedule at a planned train stop.
Choose **Nearby ferry arrivals** in the account menu to view arrivals at nearby
ferry stops; location permission is required for that lookup.

For local service development, set `MTA_API_KEY` in the shell before
`npm start`. Run `npm test` and `npm run typecheck` from this directory.
