# Socket contract

Every socket.io event exchanged between the client (`Bomberman-2.0`) and the server (`Bomberman-2.0-Backend`). This seam is where past production bugs came from, so treat this file as the contract: change it in the same PR that changes an event.

`scripts/check-socket-contract.sh` compares the table below with the event names used in both repos (string literals, constants and handler tables). Run it after any socket change; it exits 1 and prints the difference when the two disagree. It checks event **names** only; see [Check limits](#check-limits).

## Transport and identity

- One socket per browser tab. The client creates it once at module load in `Bomberman-2.0/src/utils/socket.ts` and every React component and Phaser scene imports that singleton. The socket outlives route changes and Phaser scene restarts, so a listener that is not removed keeps firing in the next round (see [Listener rule](#listener-rule)).
- The server wires all handlers per connection in `Bomberman-2.0-Backend/src/server.ts`. Lobby handlers live in `Bomberman-2.0-Backend/src/lobby.ts`; gameplay handlers live on a per-connection `Play` instance (`Bomberman-2.0-Backend/src/play.ts`).

### Handshake `auth`

Identity travels in the socket.io handshake, so the server knows who the player is before any event handler runs and again on every reconnect. This replaced an earlier race where a player could join a game before `updateUserSocketId` was processed.

| `auth` field | Source on the client | Use on the server (`server.ts`) |
| --- | --- | --- |
| `socketId` | `getOrCreateSocketId()`: a UUID stored in localStorage under `socket_id`, created once and reused | `client.customId`. This is the player id everywhere in game state; it is **not** socket.io's `client.id`. |
| `email` | `google_user` in localStorage | `storeSocketID(email, socketId)` writes the id to the `User` document in MongoDB |
| `name` | `google_user` in localStorage | `client.userName`, used as the player name when joining a game |
| `picture` | `google_user` in localStorage | `client.userPicture`, used as the player skin URL |
| `protocol` | `PROTOCOL_VERSION` in `Bomberman-2.0/src/utils/constants.ts` (2) | The `io.use` middleware in `server.ts` compares it with its own `PROTOCOL_VERSION`. A missing or different value rejects the connection with the error `protocol` (see [Protocol version](#protocol-version)) |

The `auth` object is built once, when `utils/socket.ts` is first imported. A user who logs in later sends the same fields with `updateUserSocketId`; the server overwrites `customId`, `userName` and `userPicture` from it. `Game.addPlayer` prefers the handshake profile and falls back to a DB lookup by socket id only when name or picture is missing.

### Rooms

| Room | Joined by | Used for |
| --- | --- | --- |
| `lobby_room` | `enter lobby` | `display pending games` broadcasts |
| `<game id>` | `enter pending game` | all per-game broadcasts (`update game`, `launch game`, gameplay events, `end game`) |
| `<socket.io client.id>` | automatic | `Play.broadcast` (no event uses it now) |

## Events

Direction: `C→S` client to server, `S→C` server to client, `both` when the same name is used each way. "ack" means the client passes a socket.io acknowledgement callback as the last argument and the server answers through it instead of with a separate event. Paths are relative to the workspace root.

<!-- socket-contract:begin -->
| event | direction | payload shape | emitter file | handler file(s) |
| --- | --- | --- | --- | --- |
| `updateUserSocketId` | C→S | `{ email, name, picture, socket_id }` | `Bomberman-2.0/src/components/Socket.tsx` (on login and on every `connect`) | `Bomberman-2.0-Backend/src/server.ts` (inline; `storeSocketID` in `Bomberman-2.0-Backend/src/services/socket.ts`) |
| `enter lobby` | C→S | no data; ack `(games: Game[])` with the pending games that are not full | `Bomberman-2.0/src/routes/menu/Menu.tsx` | `Bomberman-2.0-Backend/src/lobby.ts` `onEnterLobby` (joins `lobby_room`) |
| `leave lobby` | C→S | none | `Bomberman-2.0/src/routes/menu/Menu.tsx`, `Bomberman-2.0/src/routes/menu/components/GameForm.tsx` | `Bomberman-2.0-Backend/src/lobby.ts` `onLeaveLobby` |
| `check game name` | C→S | `gameName: string`; ack `({ isAvailable: boolean })` | `Bomberman-2.0/src/routes/menu/components/GameForm.tsx` | `Bomberman-2.0-Backend/src/lobby.ts` `onCheckNameAvailable` |
| `create game` | C→S | `{ mapName, isPortalsEnabled, isDelaySpoilEnabled, texturePack, gameName }`; ack `({ game_id })`. `texturePack` is optional: missing, not a string, or not in `TEXTURE_PACKS` becomes `"default"`. A `mapName` that is not in the server's `MAP_NAMES` becomes `"default_map"` (`toMapName`), so a client one deploy ahead cannot make the server load a missing file | `Bomberman-2.0/src/routes/map/SelectMap.tsx` | `Bomberman-2.0-Backend/src/lobby.ts` `onCreateGame` (creator is not added; it navigates to the pending page and sends `enter pending game`) |
| `display pending games` | S→C | `Game[]` (pending games that are not full), to `lobby_room` | `Bomberman-2.0-Backend/src/lobby.ts` `updateLobbyGames` | `Bomberman-2.0/src/routes/menu/Menu.tsx` |
| `enter pending game` | C→S | `game_id: string` | `Bomberman-2.0/src/routes/pending/Pending.tsx`, `Bomberman-2.0/src/routes/game/components/EndGameModal.tsx` | `Bomberman-2.0-Backend/src/lobby.ts` `onEnterPendingGame` (joins game room, `addPlayer`) |
| `leave pending game` | C→S | none (server uses `socket.socket_game_id`) | `Bomberman-2.0/src/routes/pending/Pending.tsx`, `Bomberman-2.0/src/routes/game/components/EndGameModal.tsx`, `Bomberman-2.0/src/components/UserBar.tsx` | `Bomberman-2.0-Backend/src/lobby.ts` `onLeavePendingGame` (also called on `disconnect` from `Bomberman-2.0-Backend/src/server.ts`) |
| `update game` | S→C | `{ current_game: Game }`, to the game room | `Bomberman-2.0-Backend/src/lobby.ts` `updateCurrentGame` | `Bomberman-2.0/src/routes/pending/Pending.tsx`, `Bomberman-2.0/src/routes/game/components/EndGameModal.tsx` |
| `start timer` | both | C→S: `game_id: string`. S→C: no payload, to the game room | C→S: `Bomberman-2.0/src/routes/pending/Pending.tsx`, `Bomberman-2.0/src/routes/game/components/EndGameModal.tsx`; S→C: `Bomberman-2.0-Backend/src/play.ts` `onStartTimer` | S: `Bomberman-2.0-Backend/src/play.ts` `onStartTimer`; C: `Bomberman-2.0/src/routes/pending/Pending.tsx`, `Bomberman-2.0/src/routes/game/components/EndGameModal.tsx` |
| `start game` | C→S | `game_id: string` | `Bomberman-2.0/src/routes/pending/Pending.tsx`, `Bomberman-2.0/src/routes/game/components/EndGameModal.tsx` | `Bomberman-2.0-Backend/src/play.ts` `onStartGame` (moves the game from pending to running, schedules the time-limit `endGame`) |
| `launch game` | S→C | `Game` plus `protocol` (the server's `PROTOCOL_VERSION`), to the game room. Each `Player` in it has `idx`, `x` and `y` | `Bomberman-2.0-Backend/src/play.ts` `onStartGame` | `Bomberman-2.0/src/routes/pending/Pending.tsx`, `Bomberman-2.0/src/routes/game/components/EndGameModal.tsx`, `Bomberman-2.0/src/game/scenes/GameOver.ts` |
| `get current game` | C→S | `game_id: string`; ack `(game: Game plus protocol, or null)` from the running games (`null` when the game is unknown: `undefined` becomes `null` on the wire). Each `Player` in it has `idx`, `x` and `y` | `Bomberman-2.0/src/game/PhaserGame.tsx` | `Bomberman-2.0-Backend/src/server.ts` → `Bomberman-2.0-Backend/src/play.ts` `onGetCurrentGame` |
| `input` | C→S | `{ seq, keys }`. `seq` is a positive integer that grows for each input of a player. `keys` is an integer from 0 to 31, a bitmask: up 1, down 2, left 4, right 8, bomb 16 (`KEY_*` in `src/sim/step.ts` on both sides). The payload has no player or game id: the server takes them from the socket. The client sends one `input` for each 30 Hz step while a key is down or the mask changed, and one all-zero `input` on release, on `blur` and when the tab is hidden | `Bomberman-2.0/src/game/entities/player.ts` `sendInput` | `Bomberman-2.0-Backend/src/server.ts` → `Bomberman-2.0-Backend/src/play.ts` `onInput` (queues it on `Player.queueInput`) |
| `state` | S→C | `{ t, p }`, to the game room, once for each tick. `t` is the tick number. `p` is `[idx, x, y, seq][]`, one entry for each living player: `idx` is the player index, `x` and `y` are whole pixels, `seq` is the last `input` the server used for that player. Emitted after the events and deaths of the same tick | `Bomberman-2.0-Backend/src/play.ts` (the tick loop; `MatchSim.step` in `Bomberman-2.0-Backend/src/sim/match.ts` builds it) | `Bomberman-2.0/src/game/scenes/Playing.ts` `onState` |
| `show bomb` | S→C | `{ bomb_id, playerId, col, row, delay, t, exempt }`, to the game room; `delay` is the bomb's own fuse in ms; `t` is the placement tick; `exempt` is `idx[]`, the players whose bodies overlap the bomb at that tick (they can walk off it) | `Bomberman-2.0-Backend/src/sim/match.ts` `placeBomb` (sent by the tick loop in `Bomberman-2.0-Backend/src/play.ts`) | `Bomberman-2.0/src/game/scenes/Playing.ts` `onShowBomb` |
| `detonate bomb` | S→C | `{ bomb_id, playerId, blastedCells: BlastedCell[], t }`; `BlastedCell = { row, col, type: "explosion_<center/up/right/down/left/horizontal/vertical>", destroyed, spoil: Spoil or null, portal: Portal or null }`. A chained bomb sends its own event with the same `t` | `Bomberman-2.0-Backend/src/sim/match.ts` `detonate` (sent by the tick loop in `Bomberman-2.0-Backend/src/play.ts`) | `Bomberman-2.0/src/game/scenes/Playing.ts` `onDetonateBomb` |
| `spoil was picked` | S→C | `{ player_id, spoil_id, spoil_type, t }`, to the game room | `Bomberman-2.0-Backend/src/sim/match.ts` `pickUpSpoils` | `Bomberman-2.0/src/game/scenes/Playing.ts` `onSpoilWasPicked`, `Bomberman-2.0/src/routes/game/hooks/usePlayerInfo.ts` `updateInfo` |
| `teleport player` | S→C | `{ player_id, x, y, t, until }` (`x`, `y` is the pixel centre of a random other portal; `until` is the tick when the transit ends), to the game room | `Bomberman-2.0-Backend/src/sim/match.ts` `tryPortal` | `Bomberman-2.0/src/game/scenes/Playing.ts` `onTeleportPlayer` |
| `show tombstone` | S→C | `{ player_id, killerId, tombId, col, row, t }` (`killerId`: owner of the fire that killed; can equal `player_id`), to the game room | `Bomberman-2.0-Backend/src/play.ts` `applyDeaths` | `Bomberman-2.0/src/game/scenes/Playing.ts` `onShowTombstone`, `Bomberman-2.0/src/routes/game/hooks/usePlayerInfo.ts` `playerDied` |
| `player win` | S→C | `{ winner: Player, prevGameInfo, t }`, to the game room, when one player is left alive | `Bomberman-2.0-Backend/src/play.ts` `applyDeaths` | `Bomberman-2.0/src/game/scenes/Playing.ts` `onPlayerWin` (starts the end sequence), `Bomberman-2.0/src/routes/game/components/EndGameModal.tsx` |
| `end game` | S→C | `{ game_id, new_game_id, prevGameInfo, reason, t }` (`t` is the last tick of the match, or `null` when the match has no simulation), to the game room, after the delay of `endGame`; `reason` is `win` (one player alive), `draw` (nobody alive), `timeout` (time limit) or `disconnect` (one living player left after a leave or disconnect; a leave or disconnect that leaves no living player sends `draw`; a tick that throws for a game ends it at once with `draw`, without stats) | `Bomberman-2.0-Backend/src/play.ts` `endGame` | `Bomberman-2.0/src/game/scenes/Playing.ts` `onEndGame`, `Bomberman-2.0/src/routes/game/components/EndGameModal.tsx` |
| `leave game` | C→S | none | `Bomberman-2.0/src/game/scenes/Playing.ts` `onEndGame` | `Bomberman-2.0-Backend/src/play.ts` `onLeaveGame` |
| `player disconnect` | both | C→S: `{ player_id }`. The server ignores the field and removes the sender (its socket identity). S→C: `{ player_id }`, to the game room | C→S: `Bomberman-2.0/src/routes/game/hooks/usePlayerInfo.ts` `backToMenu`; S→C: `Bomberman-2.0-Backend/src/play.ts` `onDisconnectFromGame` | S: `Bomberman-2.0-Backend/src/server.ts` → `Bomberman-2.0-Backend/src/play.ts` `onDisconnectFromGame`; C: `Bomberman-2.0/src/game/scenes/Playing.ts` `onPlayerDisconnect` |
| `joinRoom` | C→S | `{ room_id }` | none (no client emits it) | `Bomberman-2.0-Backend/src/server.ts` (inline `client.join`) |
| `leaveRoom` | C→S | `{ room_id }` | none (no client emits it) | `Bomberman-2.0-Backend/src/server.ts` (inline `client.leave`) |
<!-- socket-contract:end -->

socket.io built-in events are not in the table and the check script ignores them: the server uses `connection` and `disconnect` (`Bomberman-2.0-Backend/src/server.ts` removes the player from a pending or running game); the client uses `connect` and `disconnect` in `Bomberman-2.0/src/components/Socket.tsx`.

### Check limits

`scripts/check-socket-contract.sh` compares only the **set of event names** in the table with the set in code. It does not check the direction, payload, emitter or handler columns; keep those correct by hand. It finds names on these receivers: `clientSocket`, `socket`, `client`, `sockets`, `broadcast`, `serverSocket`, `io` (plus `.to(...)`/`.in(...)` chains). It reads string, single-quoted and template literals, UPPER_CASE constants, handler-table variables, and a name on the line after a call that opens with `.on(` at the end of a line. It does not see a socket held in a variable with another name, or a name more than one line after the opening `(`. A template literal with `${...}` or an unreadable first argument fails the check instead of being guessed.

`Game`, `Player`, `Spoil` and `Portal` in payloads are the server entity objects serialised to JSON (see [entities.md](entities.md)). The `Map` fields of `Game` (`spoils`, `bombs`, `portals`, `tombstones`) serialise to `{}`; the client must not read them. `prevGameInfo` is the `Game` with each player that has no kills given a `noKillPhrase` string (that player is its JSON fields plus `noKillPhrase`). `Game.texturePack`, the room's texture pack id, is in every `Game` payload; the client draws the match with the one from the `get current game` ack ([assets.md › Texture packs](assets.md#texture-packs)). The client mirrors these shapes in `Bomberman-2.0/src/utils/types.ts` (`GameData`, `EndGame`, `PlayerWin`, `ICell`, `ITombStone`, `pickedSpoilSocketData`); the types are not shared, so a payload change must update both repos.

## Authority rule

The server owns the whole match. The client sends its keys and draws what the server decides. It predicts its own avatar for responsiveness, and the server correction always wins.

| Decision | Owner | Where |
| --- | --- | --- |
| Lobby and game membership, spawn points | Server | `Bomberman-2.0-Backend/src/lobby.ts`, `Bomberman-2.0-Backend/src/entity/game.ts` |
| All ids (game, bomb, spoil, portal, tombstone) | Server (`uuid`) | `Bomberman-2.0-Backend/src/entity/*` |
| Player positions, movement speed, collision with walls, boxes and bombs | Server (30 Hz step) | `Bomberman-2.0-Backend/src/sim/step.ts`, `Bomberman-2.0-Backend/src/sim/match.ts` |
| Bomb placement, max bombs at the same time, placement cooldown | Server | `Bomberman-2.0-Backend/src/sim/match.ts` `placeBomb` |
| Bomb timing (fuse in ticks), blast shape, destroyed boxes, spoil and portal drops | Server | `Bomberman-2.0-Backend/src/sim/match.ts` `detonate`, `Bomberman-2.0-Backend/src/entity/bomb.ts` |
| Chain reactions by blast | Server, at the tick of the detonation | `Bomberman-2.0-Backend/src/sim/match.ts` `detonate` |
| Death and its killer | Server, from the position and the fire of the tick | `Bomberman-2.0-Backend/src/sim/match.ts` `decideDeaths` |
| Spoil pick-up and its effect (`speed`, `power`, `bombs`, `delay`) | Server | `Bomberman-2.0-Backend/src/sim/match.ts` `pickUpSpoils`, `Bomberman-2.0-Backend/src/entity/player.ts` `pickSpoil` |
| Portal entry, cooldown and transit | Server | `Bomberman-2.0-Backend/src/sim/match.ts` `tryPortal` |
| Win, top-3, kills, stats | Server | `Bomberman-2.0-Backend/src/play.ts` `applyDeaths`, `Bomberman-2.0-Backend/src/services/stats.ts` |
| Picture of the local avatar between two snapshots | Client (prediction), corrected by the server | `Bomberman-2.0/src/game/entities/player.ts` |

Rules for new features:

1. The client sends an intent (keys in `input`). The server decides the outcome and broadcasts it to the game room. The client renders shared entities only from server events and snapshots. It never decides an outcome from its own overlap. Two client-side effects remain: the local player predicts its own movement, and it hides itself on its own `show tombstone`, not before.
2. The server must create the ids of new shared entities and send them in the payload, so every client can find the same sprite later.
3. A chain reaction by blast is an intended mechanic. The server decides it once, in the tick of the detonation: every bomb that already lies in a blasted cell detonates in the same tick. Fire that still burns does not set off a bomb that is placed later. No client event can detonate a bomb.
4. A new or changed handler validates the payload shape. Identity comes from the socket (`client.customId`, `client.socket_game_id`), never from the payload. The server ignores an `input` of a dead player or of a player who is not in the running game.

## Tick and snapshots

- The server runs one loop for all running games at `TICK_RATE` 30 Hz (`TICK_MS` = 1000 / 30, a fixed `dt` of 1 / 30 s). `Bomberman-2.0-Backend/src/sim/loop.ts` runs the missed steps when the process is late (at most 3 for each wake-up) and never runs a bigger step.
- In each tick, `MatchSim.step` (`Bomberman-2.0-Backend/src/sim/match.ts`) does this, in order: use one queued input for each player and move the players, place bombs, detonate due bombs and their chains, age the fire cells, decide deaths, pick up spoils, enter portals. The loop in `Bomberman-2.0-Backend/src/play.ts` then emits the events of the tick (`show bomb`, `detonate bomb`, `spoil was picked`, `teleport player`, each with `t`), then the deaths (`show tombstone`, `player win`), then `state`.
- A player has an input queue of at most `INPUT_QUEUE_CAP` (6) entries; the oldest is dropped. If the queue is empty, the server repeats the last movement keys, without the bomb bit, for at most `INPUT_HOLD_TICKS` (10) ticks, and then the player stands still. Each hold step is a debt: when the late inputs arrive, an input with the same movement keys and no bomb bit pays one hold step. The server consumes it (`seq` advances) without a step, so the server moves as far as the client predicted. An input with other keys or the bomb bit clears the debt.
- A fuse is counted in ticks (`msToTicks`, `ceil(ms × 30 / 1000)`), so it is exact to one tick (33 ms) on every screen. A blasted cell is a fire cell for `FIRE_TICKS` (8) ticks.
- Positions are in `state` only. Bombs, fire, spoils, portals and deaths are events, with the tick `t` in which they happened.
- The client predicts the local player with the same `stepPlayer` function, reconciles it on each `state` (it drops the inputs up to `seq` and replays the others) and shows the other players about 2 ticks in the past, interpolated between two snapshots. The two copies of `step.ts` must stay equal: `scripts/check-shared-sim.sh` checks this (see [entities.md › Shared constants](entities.md#shared-constants)).

## Protocol version

`PROTOCOL_VERSION` (2) exists on both sides (`Bomberman-2.0-Backend/src/constants.ts`, `Bomberman-2.0/src/utils/constants.ts`). A change that an old client or an old server cannot play with bumps it on both sides.

- The client sends it in the handshake `auth`. The server rejects a connection with a different or missing value: `connect_error` with the message `protocol`. The client then stops to reconnect and `ProtocolGate` (`Bomberman-2.0/src/components/ProtocolGate.tsx`) shows "A new version of the game is available" with a reload button.
- The server sends its version back as `protocol` in the `launch game` payload and in the `get current game` ack. A client that finds no `protocol`, or a different one, shows "The server is being updated. Try again in a few minutes." and does not start the match.
- A client from before the protocol check has no `connect_error` handler. It only retries in the background and cannot start a match until the page is reloaded. See [releases.md › Releasing a protocol change](releases.md#releasing-a-protocol-change).

## Listener rule

The client socket is a singleton that survives React unmounts and Phaser scene restarts. `socket.off(event, fn)` removes a listener only when `fn` is the **same function object** that was passed to `socket.on`. If it is not, `off` does nothing, the old listener stays, and the next round runs every handler twice ("event ghosting"). This happened in production: handlers were registered with `this.handler.bind(this)` inline and removed with the unbound `this.handler`.

- Create the handler function once and keep the reference. Use the same reference in `on` and `off`.
- Never write `.bind(this)` or an arrow function inline inside `socket.on(...)` or `socket.off(...)`.
- Phaser scenes: bind in `create()`, store the pairs (see the `socketHandlers` table in `Bomberman-2.0/src/game/scenes/Playing.ts` and `boundLaunchGame` in `Bomberman-2.0/src/game/scenes/GameOver.ts`), and remove them in a handler registered with `this.events.once` for both `Phaser.Scenes.Events.SHUTDOWN` and `DESTROY`. `scene.remove()` does not call your own end-of-game code, so cleanup must hang on the scene events.
- React: register in `useEffect` and remove the same `const` handlers in the effect cleanup.
- Register a listener before you emit the event that triggers the reply (for example `Menu.tsx` registers `display pending games` before it emits `enter lobby`).

## Changing the contract

1. Change the emitter and every handler in both repos in the same change set (one PR per repo).
2. Update the row above (name, payload, files) and the mirrored type in `Bomberman-2.0/src/utils/types.ts` or `Bomberman-2.0-Backend/src/types.ts`.
3. Run `./scripts/check-socket-contract.sh` from the workspace root.
