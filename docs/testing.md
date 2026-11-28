# Backend tests

The backend (`Bomberman-2.0-Backend`) has a Vitest suite. The frontend has no tests.

## What the suite covers

- `test/unit/`: single classes and the simulation (`Bomb`, `Player`, `Spoil`, `stepPlayer` in `step.test.ts`, the tick loop in `loop.test.ts`, `MatchSim` in `match.test.ts`). No server, no socket.
- `test/integration/`: a real server in the test process and real socket.io clients. Tests cover the HTTP routes, the handshake, the lobby, movement, bombs, spoils, win conditions and disconnects.

Tests check the behaviour that [mechanics.md](mechanics.md), [socket-contract.md](socket-contract.md) and [entities.md](entities.md) describe.

## Run the tests

Run these in `Bomberman-2.0-Backend/`:

| Command | Action |
| --- | --- |
| `npm test` | `vitest run`. Must exit 0. |
| `npm run test:watch` | Vitest in watch mode. |
| `npm run typecheck` | `tsc --noEmit`. It also checks `test/`, through `tsconfig.test.json`. |

`make ci` in the workspace root runs `npm test` in the backend, between `typecheck` and `build`. The `checks` CI job runs the same steps.

## Setup

- `vitest.config.ts` maps every `tsconfig.json` path alias (`@/`) to `src/`, never to `dist/`.
- `test/setup/global.ts` runs before each test file. It sets `DB_HOST` to a closed-port placeholder and sets the Cloudinary variables to `""`.
- Never use `.env`. Tests use only `mongodb-memory-server`.
- Tests never import `src/app.ts`. `startTestServer()` builds the server from `src/db` and `src/server`.

## Helpers

`test/helpers/server.ts`:

- `startTestServer(): Promise<TestServer>`. It starts an in-memory MongoDB and sets the `DB_HOST` URI. Then it imports `src` and listens on a random port. `TestServer` is `{ url, io, stop() }`. Start one server per test file. Call `stop()` in `afterAll`.

`test/helpers/players.ts`:

- `uniqueName(prefix?): string`. A name that no other test uses. Games and players live in module-level maps, so tests must not share names.
- `createUser(url, { name, email }): Promise<void>`. Calls `POST /api/v1/auth`, as the client does after sign-in.
- `connectPlayer(url, { name, email, socketId?, protocol? }): Promise<TestPlayer>`. Connects with the handshake `auth`, which has `protocol: PROTOCOL_VERSION` by default. `protocol` sets another value; `null` leaves it out (to test the rejection). `TestPlayer` is `{ socket, id, name, email }`.
- `waitFor<T>(socket, event, timeoutMs = 3000): Promise<T>`. Resolves with the first argument of the next `event`.
- `sendInput(player, seq, keys)`. Emits one `input`. `seq` must grow for each input of a player. `keys` is a mask of the `KEY_*` bits from `src/sim/step.ts`.
- `waitForState(socket, predicate, timeoutMs = 2000)`. Resolves with the first `state` snapshot for which `predicate` is true.
- `runningGame(gameId)`. The server's own `Game` object of a running match (the test server runs in the test process). Tests use it to put players on chosen cells.
- `expectNoEvent(socket, event, ms = 500): Promise<void>`. Rejects if the event arrives.
- `emitAck<T>(socket, event, ...args): Promise<T>`. Emits and resolves with the acknowledgement.
- `startTwoPlayerGame(url, opts?)`. Drives two players to a running game. It returns `{ p1, p2, gameId, game, launch }`; `launch` is the `launch game` payload (each player has `idx`, `x`, `y`). `opts` is `mapName`, `isPortalsEnabled`, `isDelaySpoilEnabled`, `texturePack` (sent only when set, so a test can create a room without a pack).
- `disconnectAllPlayers()`. `stop()` calls it.

## Example

```ts
import { afterAll, beforeAll, describe, expect, it } from "vitest";

import { KEY_BOMB } from "@/sim/step";

import { sendInput, startTwoPlayerGame, waitFor } from "../helpers/players";
import { TestServer, startTestServer } from "../helpers/server";

describe("example", () => {
  let server: TestServer;

  beforeAll(async () => {
    server = await startTestServer();
  });

  afterAll(async () => {
    await server?.stop();
  });

  it("sends a bomb to both players", async () => {
    const { p1, p2 } = await startTwoPlayerGame(server.url);
    const seen = waitFor<{ playerId: string }>(p2.socket, "show bomb");
    sendInput(p1, 1, KEY_BOMB);
    expect((await seen).playerId).toBe(p1.id);
  });
});
```

## Rules

- **Emails.** The HTTP route checks the email with Joi `.email()`. Use `@example.com`. A `.local` address gets `422`.
- **Handshake write.** The server does not await the `storeSocketID` database write in the handshake. If a test needs the `User` `socketID` (database fallback, stats), poll the database until it is set. Never rely on timing.
- **Randomness.** The server runs in the test process. `vi.spyOn(Math, "random")` controls the spoil roll and the spoil type. Restore the spy after the test.
- **Spoils.** Take spoils only from cells with `destroyed: true` (a broken box). Do not assert spoils on empty cells or walls.
- **Time.** Use real time, never fake timers, in integration tests. The bomb fuse is `INITIAL_DELAY` (2000 ms), which is 60 ticks. Unit tests of `MatchSim` call `step()` and count ticks, so they need no wait. `end game` arrives about 5 s after a win. Give every wait a timeout that names the event.
- **End a match through deaths.** Never wait for the 180 s timer.
- **Disconnects.** A disconnect from a running 2-player game ends the match (`end game`). `player disconnect` needs 3 or more players.
- **Own events.** The `state` event goes to the whole game room, so the sender of an `input` also receives it. It has an entry for each living player.
- **Unknown game.** The `get current game` acknowledgement for an unknown game arrives as `null`.

## Where a new test goes

- Logic in one class, no socket: `test/unit/<class>.test.ts`.
- An event, a route or a flow between players: `test/integration/<area>.test.ts`. Use one file for each area. Each file starts its own server.
- A change to backend game logic, a socket event or an HTTP route adds or updates a test in the same PR.

## Load test

`Bomberman-2.0-E2E/load/` holds a separate tool. It measures how many players one room holds before the game lags. Bots play real matches against a backend, one match per step (default 2, 4, … 14 players). Each step gets a verdict: green, amber or red. Details and options: `Bomberman-2.0-E2E/load/README.md`.

- Run it by hand from your computer: `cd Bomberman-2.0-E2E && npm run load`. The default target is the production backend, and the tool asks you to confirm. For a dry run, use `--url http://localhost:4000` with `make backend`.
- Run it against production only with the maintainer.
- Or run it from a GitHub runner: the `Load test` workflow in `Bomberman-2.0-E2E` (`workflow_dispatch`, production only). From a computer, the bots share one network link, and above about 14 bots the verdict measures that link. The runner has no SSH access: run `npm run load:watch` on your computer during the run for the droplet metrics.
- The `checks` CI job runs only its unit tests (`npm run load:test`, also in `make ci`).

What it measures:

- the move echo: the time from a bot's `input` to the first `state` whose entry for that bot has a `seq` that covers it, minus the network baseline (p95 of idle ack round trips before each step), and the gap between two `state` events at one bot (it shows whether the tick keeps time);
- inputs that no `state` covered (lost) and disconnects;
- with `LOAD_SSH` set (`<user>@<droplet-ip>`, in the shell or in the gitignored `Bomberman-2.0-E2E/.env`), the droplet's pm2 metrics (CPU, memory, event-loop p95, restarts) and free memory, polled over SSH every 5 s. `LOAD_SSH` applies only to the production URL. Never commit the droplet address.

Production safety:

- Bots send no `email` in the handshake, so the server writes no `User` document.
- Bots send movement `input` only and never place a bomb, so no bot dies, a match never ends with a win and writes no stats.
- After each match, one bot deletes the pending room that the match end creates.
- The teardown runs after an error and after Ctrl+C.
- The tool keeps only metric fields from `pm2 jlist`, because that output holds each process's environment.
- The droplet also runs other services. A step is red, and the run stops, when free memory falls below 50 MB or another service slows down.

During a production run, an agent can watch the droplet with the Keymetrics MCP (`get-servers-status`), read only. Never use its `restart-process` or `reload-process` tools.
