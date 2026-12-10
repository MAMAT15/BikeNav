declare module "mta-js" {
  export class MTA {
    constructor(options: { apiKey: string });

    readonly subway: {
      arrivals(query: {
        stopId: string;
        route: string;
        limit?: number;
      }): Promise<unknown[]>;
    };

    readonly nycFerry: {
      stops(): Promise<unknown[]>;
      arrivals(query: { stop: string; limit?: number }): Promise<unknown[]>;
    };
  }
}
