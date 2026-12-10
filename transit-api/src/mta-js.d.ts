declare module "mta-js" {
  export class MTA {
    constructor(options: { apiKey: string });

    readonly subway: {
      routeStations(query: {
        route: string;
      }): Promise<{
        directions: {
          direction: string;
          headsigns?: string[];
          stops: {
            id: string;
            name: string;
            lat?: number;
            lon?: number;
            parentId?: string;
          }[];
        }[];
      }>;
      arrivals(query: {
        stopId: string;
        route: string;
        limit?: number;
      }): Promise<unknown[]>;
      arrivalBoard(query: {
        lat: number;
        lon: number;
        limitStations?: number;
        limitArrivals?: number;
      }): Promise<unknown[]>;
    };

    readonly routes: {
      list(query: {
        modes: string[];
      }): Promise<{ id: string; shortName?: string }[]>;
    };

    readonly nycFerry: {
      stops(): Promise<unknown[]>;
      arrivals(query: { stop: string; limit?: number }): Promise<unknown[]>;
    };
  }
}
