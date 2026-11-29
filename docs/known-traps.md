# Known traps

Classes of bugs this game has already had. Each entry is **symptom → cause → rule**. Read this before you write new code and before you debug: most new bugs repeat one of these. The status line says what the `dev` code does today.

Sources: the 2026-06 audit (`Bomberman-2.0-BUG-REPORT.md`, outside this repo, items #1–#20) and the fixes merged after it.

## Event ghosting from a listener leak

**Symptom.** After a few rounds, bombs seem to explode faster, explosions multiply, enemies stutter or teleport, a spoil is applied twice, a match ends early. The effect grows with each round in the same tab.

**Cause.** The client socket is a singleton that survives React unmounts and Phaser scene restarts. `Playing` registered handlers with `this.onX.bind(this)` inline and removed them with the unbound `this.onX`. `.bind` makes a new function each call, so `socket.off` matched nothing and every round added one more full set of handlers. One server `detonate bomb` then ran N handlers. The same leak was in `GameOver` (no `off` at all), in `RestartGameModal` (its cleanup called `on` instead of `off`) and in `PhaserGame` (no `destroy()` on unmount). It was **not** the `DELAY` spoil (the bug also happened in games without it) and **not** a server fuse defect (no server path shortens one bomb's timer).

**Rule.** Follow the [Listener rule](socket-contract.md#listener-rule): create each handler once, pass the same reference to `on` and `off`, never `.bind` or an arrow inline in `on`/`off`, hang Phaser cleanup on the scene `SHUTDOWN` and `DESTROY` events. When a timing bug "grows over time", count listeners (`clientSocket.listeners(event).length`) before you touch game logic.

**Status.** Fixed in `Bomberman-2.0/src/game/scenes/Playing.ts` (the `socketHandlers` table), `Bomberman-2.0/src/game/scenes/GameOver.ts`, `Bomberman-2.0/src/routes/game/components/EndGameModal.tsx` and `Bomberman-2.0/src/game/PhaserGame.tsx`.

## Per-connection timers on the server

**Symptom.** Server CPU and memory grow with uptime. No visible game effect.

**Cause.** Each socket connection creates a `Play` instance whose constructor starts a 100 ms `setInterval` for the bomb queue. Nothing cleared it, so every connection and reconnect leaked one timer.

**Rule.** Anything a connection starts (timers, intervals, subscriptions) must be released in the `disconnect` handler in `Bomberman-2.0-Backend/src/server.ts`, also for sockets that never joined a game. Do not keep shared match state on a per-connection object: it dies with that connection.

**Status.** Fixed: the simulation is per game, stepped by one module-level tick loop in `Bomberman-2.0-Backend/src/play.ts` (it replaced the bomb queue). A connection starts no timer.

## Identity handshake race

**Symptom.** A player joins with no name, a join fails, or ghost and duplicate players appear after a network blip or a reconnect.

**Cause.** The client sent its identity with an `updateUserSocketId` emit after `connect`. Routes emitted `enter lobby`, `enter pending game` and `get current game` at once, so the server could handle them before it knew who the socket was. On reconnect the identity was not reliably sent again, and `Socket.tsx` re-subscribed its connection listeners on every state change.

**Rule.** Identity comes from the socket.io handshake `auth` (`socketId`, `email`, `name`, `picture`; see [socket-contract.md › Handshake auth](socket-contract.md#handshake-auth)). The player id is the localStorage `socket_id` UUID (`client.customId`), never socket.io's `client.id`, which changes on every reconnect. A new per-player field that the server needs before the first event goes in the handshake too. Do not make a handler depend on an earlier emit having been processed.

**Status.** Fixed. Limits: `auth` is built once when `Bomberman-2.0/src/utils/socket.ts` is imported, so a user who logs in later still depends on `updateUserSocketId`. Closing a tab emits nothing; the server's `disconnect` handler removes the player, and that was judged enough (no `pagehide` emit was added).

## Player rendered without name or skin

**Symptom.** A player who joins appears as a black sprite with no nickname, on some clients or all.

**Cause.** `Game.addPlayer` read name and skin from MongoDB with `getUserBySocketId`. That returned `null` when `User.socketID` had been overwritten by another session of the same account (the field holds one id per user) or when the write from `storeSocketID` had not landed yet. The player was created with empty name and skin.

**Rule.** Data needed to render a player travels with the connection (handshake `name` and `picture` on `client.userName` / `client.userPicture`), not through a DB lookup keyed by socket id at join time. Treat `User.socketID` as "last session wins".

**Status.** Fixed. `addPlayer` still falls back to the DB when the handshake has no name or picture.

## Black player sprite from `textures.get`

**Symptom.** A player whose avatar failed to load (or who has no photo) renders as a black square instead of a fallback avatar.

**Cause.** `setPlayerAvatar` checked `textures.get(id)`. Phaser returns the `__MISSING` texture for an unknown key, which is truthy, so the fallback branch never ran.

**Rule.** Use `textures.exists(key)` to test for a texture. Never use the result of `textures.get` as an existence check. See [assets.md › Avatar and skin pipeline](assets.md#avatar-and-skin-pipeline).

**Status.** Fixed in `Bomberman-2.0/src/utils/utils.ts`.

## Same account in two sessions collapses into one player

**Symptom.** Two windows join the same game but the lobby shows one player, or one player disappears when the other joins. Stats or names attach to the wrong session.

**Cause.** `Game.addPlayer` treats a player with the same id, or the same `name` **and** `skin`, as a re-join and replaces the old entry. Two sessions of one Google account match. Two tabs in one browser profile also share the localStorage `socket_id`, so they are the same player id. And the second session overwrites `User.socketID`.

**Rule.** Test multiplayer with two players that differ in `email` and `name`, in separate browser profiles (the two `make browsers` windows; `play-local` seeds two mocked players). Do not change the dedup key without a replacement for the re-join case it covers.

**Status.** Intended behaviour; keep it in mind when testing.

## Duplicate players and a second Phaser game from a repeated effect

**Symptom.** In dev, the pending room and the match show each player twice. The page has two game canvases, each scene listener count starts at 2, and one key press sends every `input` twice.

**Cause.** `React.StrictMode` (in `Bomberman-2.0/src/main.tsx`) runs each effect twice in dev: mount, cleanup, mount. Two effects did work that their cleanup did not undo:

- `Pending.tsx` emitted `enter pending game` on each run, and its cleanup does not leave the game.
- `PhaserGame.tsx` created the `Phaser.Game` in the async `get current game` ack. The first cleanup ran before the first ack, so it destroyed nothing, and each ack created a game.

On the server, `Game.addPlayer` did not catch the second join of the same id. It compared the stored `skin` (`""`) with the resolved one (`undefined` when no `User` document exists), so the re-join check missed.

**Rule.**

- An effect that emits or creates something must be safe to run twice. Guard a one-time emit with a ref, and let the cleanup cancel a pending async callback.
- The server must not depend on a client sending an event once. A second join of the same player id is a re-join.
- Compare normalized values: the value you compare must be the value you store.

**Status.** Fixed in `Bomberman-2.0/src/routes/pending/Pending.tsx` (also its `start timer` listener, which `off` could not remove), `Bomberman-2.0/src/game/PhaserGame.tsx` and `Bomberman-2.0-Backend/src/entity/game.ts`. `get current game` is still sent twice in dev. It is a read, and only one game is created.

## New users silently not created (`/auth` 422)

**Symptom.** A new Google user can play but has no `User` document: no stats, no DB fallback for name or skin.

**Cause.** The Joi schema for `POST /api/v1/auth` rejected the signup with 422: `socketID` was `null`, `picture` was `""` for accounts without a photo, `name` could be empty. The client's `addUser` ignored the failed response.

**Rule.**

- The validator runs with `allowUnknown: false` (`Bomberman-2.0-Backend/src/middlewares/validationMiddleware.ts`). A new field in the request body must be added to the schema in `Bomberman-2.0-Backend/src/middlewares/validation/schemas.ts`, or every request fails with 422.
- Optional profile data must allow `null` and `""`. Only `name` and `email` are required.
- Optional external steps (Cloudinary upload) must never block account creation.
- A client call must not swallow a non-OK response.

**Status.** Fixed: the schema allows `null` / `""` for `socketID`, `locale`, `picture`; `uploadAvatar` never throws; the client always sends a non-empty name and a socket id; `addUser` in `Bomberman-2.0/src/services/auth.ts` logs a non-OK response. Its caller in `Menu.tsx` still does nothing with the result.

## Chain reaction mistaken for a bug

**Symptom.** A bomb explodes before its fuse ends.

**Cause.** Another blast reached it. This is the intended chain reaction ([mechanics.md › Chain reaction](mechanics.md#chain-reaction-intended)).

**Rule.** Never add a grace period or ignore a chain on the server (`MatchSim.detonate`). If bombs explode early with no blast nearby, look for event ghosting first.

## Instant bomb from a stale client blast

**Symptom.** A bomb explodes at once, a moment after it is placed, long before its fuse ends. Players said "the bomb exploded almost instantly".

**Cause.** Before the server tick, any client that saw a `FireBlast` overlap a `Bomb` sent `detonate bomb by blast`, and the server detonated that bomb without a check. A blast animation lasts about 250 ms and each client shows it at a different time. A new bomb that appeared in fire that still burned on **one** client was detonated at once for everybody. The other causes of an early bomb are intended: the `DELAY` spoil (fuse down to 200 ms) and the chain reaction.

**Rule.** A client report must never detonate a bomb. The server decides chains in `MatchSim.detonate` at the tick of a detonation, from the cells of that detonation only. Fire that still burns does not set off a bomb placed into it later; that bomb keeps its own fuse. Do not add a client path that detonates a bomb, and do not make a bomb react to old fire.

**Status.** Fixed in the server tick netcode: `detonate bomb by blast` is removed, and `Bomberman-2.0-Backend/test/unit/match.test.ts` covers a chain in one tick and a bomb placed into burning fire. See [mechanics.md › Chain reaction](mechanics.md#chain-reaction-intended).

## Duplicated constants and maps drift

**Symptom.** Client and server disagree: a box is drawn where the server sees empty, a HUD value does not match the effect, a timer shows the wrong time.

**Cause.** The repos share no code. Constants and both map files exist twice and nothing checks that they agree.

**Rule.** When you change a shared constant or a map, change both repos in the same change set. The list is in [entities.md › Shared constants](entities.md#shared-constants) and [maps.md](maps.md#invariants).

## A map id reused for a new layout

**Symptom.** In the minutes between the backend deploy and the frontend deploy, players spawn inside boxes, blasts clear cells the client draws as walls, and a bomb on a row the server map does not have throws inside the bomb-queue timer and stops the server.

**Cause.** The map id travels on the wire (`create game` `mapName`). The server builds the grid from its copy of `<id>.json`, the client draws its own copy. The backend deploys first, so for a while the old client sends the old id and draws the old layout while the new server reads a new layout under the same id.

**Rule.** An id names one layout for good. A new layout gets a new id; to rename a map, change its menu title in `MAP_TITLES` (`Bomberman-2.0/src/utils/constants.ts`), not its id. `arena_map` is shown as "Default map" and `default_map` as "Classic map" for this reason.

**Status.** Guarded by `Bomberman-2.0-Backend/test/unit/arena-map.test.ts` (`default_map` keeps its 32 × 21 grid).

## Rules for new code

- **Socket payloads:** a new or changed handler validates the payload shape and checks ownership (`playerId === client.customId`, the sender is a player of the game). Do not widen what a client can claim (see [socket-contract.md › Authority rule](socket-contract.md#authority-rule)).
- **Identity:** do not treat a `User` document or `email` from `POST /api/v1/auth` as verified identity, and do not attach anything sensitive to it.
- **Errors:** new code returns or throws errors so the caller can act, and its types say when a value can be missing. Do not add catch-and-log blocks that return normally.
