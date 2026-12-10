# BikeNav live transit service

This Node.js/TypeScript service proxies subway and NYC Ferry data from
[mtaapi.dev](https://www.mtaapi.dev/). It runs independently of `backend/` and
does not use a database.

## Deploy on Render

Create a Web Service for this repository with:

- **Root Directory:** `transit-api`
- **Build Command:** `npm ci`
- **Start Command:** `npm start`

Render supplies `PORT`. Add `MTA_API_KEY` as a secret environment variable;
create the key through the mtaapi.dev dashboard. Check the provider's current
plans and limits before deploying.

## Endpoints

- `GET /health`
- `GET /v1/subway/network`
- `GET /v1/subway/arrivals?stopId=A27&route=A`
- `GET /v1/subway/arrival-board?lat=40.7&lon=-74.0`
- `GET /v1/nyc-ferry/stops`
- `GET /v1/nyc-ferry/arrivals?stop=17`

The subway network endpoint returns normalized station and route-pattern data.
Arrival and ferry endpoints return provider data. Responses are cached for 15
seconds; the subway network is cached in memory for 24 hours. Clients are
rate-limited to 60 requests per minute. Upstream errors return a safe error
message without exposing the API key or provider response.

On a cold start, the service loads the subway route list and route patterns
from mtaapi.dev. The app uses that network to plan subway trips; travel times
are estimates, while live arrivals are fetched separately.

## Connect the Flutter app

Run the app with the base URL assigned to the deployed service:

```sh
flutter run --dart-define=MTA_TRANSIT_API_URL=https://YOUR-TRANSIT-SERVICE.onrender.com
```

The app's existing published-schedule routing continues to work separately.
Live train predictions appear with the schedule at a planned train stop.
Choose **Nearby ferry arrivals** in the account menu to view arrivals at nearby
ferry stops; location permission is required for that lookup.

For local service development, set `MTA_API_KEY` in the shell before
`npm start`. Run `npm test` and `npm run typecheck` from this directory.
