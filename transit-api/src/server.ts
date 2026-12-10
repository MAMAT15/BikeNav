import { createServer, type IncomingMessage, type ServerResponse } from "node:http";
import { resolve } from "node:path";
import { pathToFileURL } from "node:url";
import { MTA } from "mta-js";

type TransitClient = Pick<MTA, "subway" | "nycFerry" | "routes">;
type CachedResponse = { expiresAt: number; body: string };
type RateWindow = { startedAt: number; count: number };

const cacheDurationMs = 15_000;
const networkCacheDurationMs = 24 * 60 * 60 * 1_000;
const rateWindowMs = 60_000;
const rateLimit = 60;

async function loadSubwayNetwork(transit: TransitClient) {
  const routes = await transit.routes.list({ modes: ["subway"] });
  const stationById = new Map<
    string,
    { id: string; name: string; lat: number; lon: number; routes: Set<string> }
  >();
  const patterns: { route: string; headsign: string; stops: string[] }[] = [];

  await Promise.all(
    routes.map(async (route) => {
      try {
        const network = await transit.subway.routeStations({ route: route.id });
        for (const direction of network.directions) {
          const stopIds: string[] = [];
          for (const stop of direction.stops) {
            if (
              typeof stop.id !== "string"
              || typeof stop.name !== "string"
              || typeof stop.lat !== "number"
              || typeof stop.lon !== "number"
            ) {
              continue;
            }
            const stationId = stop.parentId ?? stop.id;
            const station = stationById.get(stationId);
            if (station) {
              station.routes.add(route.id);
            } else {
              stationById.set(stationId, {
                id: stationId,
                name: stop.name,
                lat: stop.lat,
                lon: stop.lon,
                routes: new Set([route.id]),
              });
            }
            if (stopIds.at(-1) !== stationId) stopIds.push(stationId);
          }
          if (stopIds.length < 2) continue;
          patterns.push({
            route: route.shortName ?? route.id,
            headsign: direction.headsigns?.[0] ?? direction.direction,
            stops: stopIds,
          });
        }
      } catch (error) {
        console.error(`Could not load subway route ${route.id}:`, error);
      }
    }),
  );

  if (stationById.size === 0 || patterns.length === 0) {
    throw new Error("The MTA API returned no usable subway route data.");
  }
  return {
    stations: [...stationById.values()].map((station) => ({
      ...station,
      routes: [...station.routes].sort(),
    })),
    patterns,
  };
}

function json(response: ServerResponse, statusCode: number, body: unknown) {
  response.writeHead(statusCode, {
    "content-type": "application/json; charset=utf-8",
    "access-control-allow-origin": "*",
    "access-control-allow-methods": "GET, OPTIONS",
    "access-control-allow-headers": "content-type",
    "cache-control": "no-store",
  });
  response.end(JSON.stringify(body));
}

function clientAddress(request: IncomingMessage): string {
  const forwardedAddresses = request.headers["x-forwarded-for"]
    ?.toString()
    .split(",")
    .map((address) => address.trim())
    .filter(Boolean);
  return forwardedAddresses?.at(-1) ?? request.socket.remoteAddress ?? "unknown";
}

function validStopId(value: string | null): value is string {
  return value !== null && /^[A-Za-z0-9._ -]{1,80}$/.test(value);
}

function validRoute(value: string | null): value is string {
  return value !== null && /^[A-Za-z0-9]{1,4}$/.test(value);
}

function validCoordinate(value: string | null, min: number, max: number) {
  if (value === null || value.trim() === "") return false;
  const coordinate = Number(value);
  return Number.isFinite(coordinate) && coordinate >= min && coordinate <= max;
}

export function createHandler(
  transit: TransitClient,
  now: () => number = Date.now,
) {
  const cache = new Map<string, CachedResponse>();
  const rateWindows = new Map<string, RateWindow>();
  let subwayNetworkCache: { expiresAt: number; body: string } | undefined;
  let subwayNetworkRequest: Promise<unknown> | undefined;

  return async (request: IncomingMessage, response: ServerResponse) => {
    if (request.method === "OPTIONS") {
      response.writeHead(204, {
        "access-control-allow-origin": "*",
        "access-control-allow-methods": "GET, OPTIONS",
        "access-control-allow-headers": "content-type",
      });
      response.end();
      return;
    }
    if (request.method !== "GET") {
      json(response, 405, { error: "Method not allowed." });
      return;
    }

    const time = now();
    const address = clientAddress(request);
    const window = rateWindows.get(address);
    if (!window || time - window.startedAt >= rateWindowMs) {
      rateWindows.set(address, { startedAt: time, count: 1 });
      if (rateWindows.size > 5_000) {
        for (const [key, entry] of rateWindows) {
          if (time - entry.startedAt >= rateWindowMs) rateWindows.delete(key);
        }
        if (rateWindows.size > 5_000) {
          rateWindows.delete(rateWindows.keys().next().value!);
        }
      }
    } else if (window.count >= rateLimit) {
      json(response, 429, { error: "Too many transit requests. Try again shortly." });
      return;
    } else {
      window.count += 1;
    }

    const url = new URL(request.url ?? "/", "http://localhost");
    const cacheKey = `${url.pathname}?${url.searchParams.toString()}`;
    const cached = cache.get(cacheKey);
    if (cached && cached.expiresAt > time) {
      response.writeHead(200, {
        "content-type": "application/json; charset=utf-8",
        "access-control-allow-origin": "*",
        "cache-control": "public, max-age=15",
      });
      response.end(cached.body);
      return;
    }

    try {
      let body: unknown;
      if (url.pathname === "/health") {
        body = { ok: true };
      } else if (url.pathname === "/v1/subway/network") {
        if (subwayNetworkCache && subwayNetworkCache.expiresAt > time) {
          body = JSON.parse(subwayNetworkCache.body);
        } else {
          subwayNetworkRequest ??= loadSubwayNetwork(transit);
          try {
            body = await subwayNetworkRequest;
            subwayNetworkCache = {
              expiresAt: time + networkCacheDurationMs,
              body: JSON.stringify(body),
            };
          } finally {
            subwayNetworkRequest = undefined;
          }
        }
      } else if (url.pathname === "/v1/subway/arrivals") {
        const stopId = url.searchParams.get("stopId");
        const route = url.searchParams.get("route");
        if (!validStopId(stopId) || !validRoute(route)) {
          json(response, 400, { error: "A valid stopId and route are required." });
          return;
        }
        body = await transit.subway.arrivals({ stopId, route, limit: 5 });
      } else if (url.pathname === "/v1/subway/arrival-board") {
        const lat = url.searchParams.get("lat");
        const lon = url.searchParams.get("lon");
        if (
          !validCoordinate(lat, -90, 90)
          || !validCoordinate(lon, -180, 180)
        ) {
          json(response, 400, { error: "Valid latitude and longitude are required." });
          return;
        }
        body = await transit.subway.arrivalBoard({
          lat: Number(lat),
          lon: Number(lon),
          limitStations: 5,
          limitArrivals: 3,
        });
      } else if (url.pathname === "/v1/nyc-ferry/stops") {
        body = await transit.nycFerry.stops();
      } else if (url.pathname === "/v1/nyc-ferry/arrivals") {
        const stop = url.searchParams.get("stop");
        if (!validStopId(stop)) {
          json(response, 400, { error: "A valid ferry stop is required." });
          return;
        }
        body = await transit.nycFerry.arrivals({ stop, limit: 5 });
      } else {
        json(response, 404, { error: "Not found." });
        return;
      }

      const serialized = JSON.stringify(body);
      cache.set(cacheKey, { expiresAt: time + cacheDurationMs, body: serialized });
      if (cache.size > 500) {
        for (const [key, entry] of cache) {
          if (entry.expiresAt <= time) cache.delete(key);
        }
        if (cache.size > 500) cache.delete(cache.keys().next().value!);
      }
      json(response, 200, body);
    } catch (error) {
      console.error("Transit provider request failed:", error);
      json(response, 502, { error: "Live transit data is temporarily unavailable." });
    }
  };
}

export function createTransitServer(
  transit: TransitClient,
  port = Number(process.env.PORT ?? "8080"),
) {
  const server = createServer(createHandler(transit));
  server.listen(port, "0.0.0.0");
  return server;
}

if (
  process.argv[1] &&
  import.meta.url === pathToFileURL(resolve(process.argv[1])).href
) {
  const apiKey = process.env.MTA_API_KEY?.trim();
  if (!apiKey) {
    console.error("MTA_API_KEY is required.");
    process.exitCode = 1;
  } else {
    const port = Number(process.env.PORT ?? "8080");
    if (!Number.isInteger(port) || port < 1 || port > 65535) {
      console.error("PORT must be a valid TCP port.");
      process.exitCode = 1;
    } else {
      createTransitServer(new MTA({ apiKey }), port);
      console.log(`BikeNav transit API listening on port ${port}`);
    }
  }
}
