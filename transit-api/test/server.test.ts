import assert from "node:assert/strict";
import { once } from "node:events";
import { createServer } from "node:http";
import type { AddressInfo } from "node:net";
import test from "node:test";

import type { MTA } from "mta-js";
import { createHandler } from "../src/server.js";

type TransitClient = Pick<MTA, "subway" | "nycFerry">;

async function withServer(
  transit: TransitClient,
  run: (baseUrl: string) => Promise<void>,
) {
  const server = createServer(createHandler(transit));
  server.listen(0, "127.0.0.1");
  await once(server, "listening");
  const address = server.address() as AddressInfo;
  try {
    await run(`http://127.0.0.1:${address.port}`);
  } finally {
    server.close();
    await once(server, "close");
  }
}

test("health endpoint does not call the provider", async () => {
  let subwayCalls = 0;
  const transit = {
    subway: {
      arrivals: async () => {
        subwayCalls += 1;
        return [];
      },
    },
    nycFerry: {
      stops: async () => [],
      arrivals: async () => [],
    },
  } as unknown as TransitClient;

  await withServer(transit, async (baseUrl) => {
    const response = await fetch(`${baseUrl}/health`);
    assert.equal(response.status, 200);
    assert.deepEqual(await response.json(), { ok: true });
    assert.equal(subwayCalls, 0);
  });
});

test("validates requests and forwards valid train and ferry lookups", async () => {
  const calls: string[] = [];
  const transit = {
    subway: {
      arrivals: async (query: { stopId: string; route: string }) => {
        calls.push(`subway:${query.stopId}:${query.route}`);
        return [{ route: { id: query.route } }];
      },
    },
    nycFerry: {
      stops: async () => [{ id: "17", name: "Wall St/Pier 11" }],
      arrivals: async (query: { stop: string }) => {
        calls.push(`ferry:${query.stop}`);
        return [{ stop: { id: query.stop } }];
      },
    },
  } as unknown as TransitClient;

  await withServer(transit, async (baseUrl) => {
    const invalid = await fetch(`${baseUrl}/v1/subway/arrivals?stopId=A27`);
    assert.equal(invalid.status, 400);

    const subway = await fetch(
      `${baseUrl}/v1/subway/arrivals?stopId=A27&route=A`,
    );
    assert.equal(subway.status, 200);
    assert.deepEqual(await subway.json(), [{ route: { id: "A" } }]);

    const stops = await fetch(`${baseUrl}/v1/nyc-ferry/stops`);
    assert.equal(stops.status, 200);
    assert.deepEqual(await stops.json(), [{ id: "17", name: "Wall St/Pier 11" }]);

    const ferry = await fetch(
      `${baseUrl}/v1/nyc-ferry/arrivals?stop=17`,
    );
    assert.equal(ferry.status, 200);
    assert.deepEqual(await ferry.json(), [{ stop: { id: "17" } }]);
  });

  assert.deepEqual(calls, ["subway:A27:A", "ferry:17"]);
});

test("returns a safe upstream error without exposing provider details", async () => {
  const transit = {
    subway: {
      arrivals: async () => {
        throw new Error("secret upstream response");
      },
    },
    nycFerry: {
      stops: async () => [],
      arrivals: async () => [],
    },
  } as unknown as TransitClient;

  await withServer(transit, async (baseUrl) => {
    const response = await fetch(
      `${baseUrl}/v1/subway/arrivals?stopId=A27&route=A`,
    );
    assert.equal(response.status, 502);
    assert.deepEqual(await response.json(), {
      error: "Live transit data is temporarily unavailable.",
    });
  });

  test("caches repeated upstream requests and rate-limits clients", async () => {
    let stopLookups = 0;
    const transit = {
      subway: { arrivals: async () => [] },
      nycFerry: {
        stops: async () => {
          stopLookups += 1;
          return [];
        },
        arrivals: async () => [],
      },
    } as unknown as TransitClient;

    await withServer(transit, async (baseUrl) => {
      for (let request = 0; request < 2; request += 1) {
        const response = await fetch(`${baseUrl}/v1/nyc-ferry/stops`);
        assert.equal(response.status, 200);
      }
      assert.equal(stopLookups, 1);

      let response: Response | undefined;
      for (let request = 0; request < 61; request += 1) {
        response = await fetch(`${baseUrl}/health`);
      }
      assert.equal(response?.status, 429);
    });
  });
});
