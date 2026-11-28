# Entities

The game objects on each side and which side owns what. Server entities are plain classes in `Bomberman-2.0-Backend/src/entity/`; they hold the authoritative state and are sent to clients as JSON. Client entities are Phaser sprites in `Bomberman-2.0/src/game/entities/`; they render that state. The two sides share **no code**, with one exception kept equal by a script: the movement step `step.ts` (see [Shared constants](#shared-constants)). Payload types are mirrored by hand in `Bomberman-2.0/src/utils/types.ts`, and constants are duplicated.

## Server class ↔ client class

| Concept | Server (`Bomberman-2.0-Backend/src/`) | Client (`Bomberman-2.0/src/`) | Owner |
| --- | --- | --- | --- |
| Match | `Game` in `entity/game.ts` | no class: `GameData` type in `utils/types.ts`, held as `Playing.currentGame` and in React state | Server |
| Local player | `Player` in `entity/player.ts` | `Player` in `game/entities/player.ts` (keyboard, predicted position, sends `input`) | Server; the client predicts |
| Other players | same `Player` | `EnemyPlayer` in `game/entities/enemy_player.ts` (drawn from `state` snapshots) | Server |
| Bomb | `Bomb` in `entity/bomb.ts` | `Bomb` in `game/entities/bomb.ts` | Server |
| Blast | no class: `BlastedCell` objects returned by `Bomb.detonate()` | `FireBlast` in `game/entities/fire_blast.ts`, one per blasted cell | Server computes and decides hits; the client only draws |
| Simulation of a match | `MatchSim` in `sim/match.ts`, `stepPlayer` in `sim/step.ts`, tick loop in `sim/loop.ts` | `stepPlayer` in `game/sim/step.ts` (prediction only) | Server |
| Spoil (power-up) | `Spoil` in `entity/spoil.ts` | `Spoil` in `game/entities/spoil.ts` | Server |
| Portal | `Portal` in `entity/portal.ts` | `Portal` in `game/entities/portal.ts` | Server |
| Tombstone | no class: `{ row, col }` in `Game.tombstones` | `Tombstone` in `game/entities/tombstone.ts` | Server |
| Map | `Game.shadow_map` (built from `maps/<name>.json`) | Tiled tilemap from `public/assets/maps/<name>.json`, layer `Blocks` | Server; client mirrors box removal |

Client sprites carry the server id in `id` so handlers can find them (`findById` / `findAndDestroyById` in `Bomberman-2.0/src/utils/utils.ts`). Bombs, spoils and blasts are also found by grid position (`findByCoordinates`).

## Game (server)

`Game` is one lobby slot and, after start, one match. Created by `Lobby.createPendingGame` from the `create game` payload.

- Identity and settings: `id` (uuid), `name`, `mapName`, `isPortalsEnabled`, `isDelaySpoilEnabled`, `texturePack`, `createdAt`. `texturePack` is always an id from `TEXTURE_PACKS`: the constructor passes the payload value through `toTexturePack` (`Bomberman-2.0-Backend/src/constants.ts`), which turns a missing, non-string or unknown value into `DEFAULT_TEXTURE_PACK` (`"default"`). Every player of the room draws this pack ([assets.md › Texture packs](assets.md#texture-packs)).
- Map: `layer_info` (the first layer of the map JSON, including `properties.max_players`, `spawns`, and the tile ids of `wall` and `box`), `max_players`, `shadow_map` (grid of `EMPTY_CELL` 6 / `DESTRUCTIBLE_CELL` 5 / `NON_DESTRUCTIBLE_CELL` 1).
- People: `players: Player[]`, `playerSpawns` (free spawn cells; a spawn is removed on join and returned on leave).
- Live objects: `bombs`, `spoils`, `portals`, `tombstones`, all `Map<id, …>`. These serialise to `{}` in socket payloads; clients learn about them only through events.

Responsibilities: add or remove players (a re-join with the same player id, or the same name and skin, replaces the old entry), full/empty checks, map cell reads and writes for the blast, registries of bombs/spoils/portals/tombstones, and `processGameStats` at the end of a match.

## Player

Server `Player` (`entity/player.ts`):

- `id` is the handshake `socketId` (stable UUID from the browser), not the socket.io connection id. It is also the key for `PlayStats.userId` and the Phaser texture key of the skin.
- `name`, `skin` (avatar URL), `spawn` (pixels), `spawnOnGrid` (row/col).
- Match state: `isAlive`, `isTop3`, `kills: string[]` (victim ids), `power`, `delay`.
- Sim state (set by `MatchSim`; `x`, `y`, `idx` are also in the `Player` JSON): `idx` (the index in the room, 0 to `max_players − 1`, given in the order of `Game.players` when the match starts, the key of a `state` entry), `x`, `y` (pixels), `speed`, `bombs` (max bombs at the same time), `activeBombs`, `lastSeq` (the last `input` used), `walkOff` (ids of bombs that the player may walk off), `bombReadyTick`, `transitUntil` and `lastTeleportTick` (portal), and a private input queue (`queueInput`, `nextKeys`, `discardInputs`).
- `pickSpoil` applies `SPEED` (+25, max 400), `BOMBS` (+1), `POWER` (+1 blast range) and `DELAY` (fuse −200 ms, minimum 200 ms). `processStats` writes kills, win and top-3 points.

Client `Player` (`game/entities/player.ts`) is the prediction of the local avatar:

- Keyboard: arrows move, space places a bomb. At a fixed 30 Hz step (`fixedUpdate`) it samples the keys and the touch input, sends `input` `{ seq, keys }`, and runs `stepPlayer` on its predicted state `sim`. It keeps the unacknowledged inputs in `history` (at most 90).
- `reconcile` runs on each `state`: it drops the history up to the server `seq`, sets the predicted state to the server position and replays the rest. A correction above 1 px is eased out over a few frames. `teleportTo` snaps. `addWalkOff` takes the `exempt` list of `show bomb`. `render` draws the sprite between the last two predicted states.
- Local copies of `speed`, `power` and `delay` follow the spoils for the prediction and the HUD. The server values decide. `becomesDead` hides it; `resetProperties` and `removeKeyboard` run at match end.

`EnemyPlayer` has no input. `Playing` stores the last snapshots and draws each enemy about `RENDER_DELAY_TICKS` (2) ticks in the past, interpolated between the two snapshots around that time (`showAt`). It stops the walk animation when the position did not change for 200 ms. Both player classes call `setPlayerAvatar`, which must use `textures.exists(id)`: `textures.get(id)` always returns a truthy object (the `__MISSING` texture) and hid failed skin loads.

## Bomb and blast

- Server `Bomb`: `id`, `col`, `row`, `power` and `delay` copied from the owner at creation, and a back-reference `game`. `MatchSim.placeBomb` adds it to `Game.bombs` with `seq` (the placement order), `placedTick`, `fuseTicks` (`msToTicks(delay)`) and `ownerId`. `detonate()` walks four directions up to `power` cells: a box is destroyed and stops the blast, a wall stops it, other cells continue. A blasted portal spawn (when portals are enabled) gets a portal if it has none yet. Otherwise a destroyed box may get a spoil (`SPOIL_CHANCE` 50 %), and any other blasted cell deletes the spoil on it.
- Client `Bomb`: sprite at the cell centre. The prediction (`Playing.getSimWorld`) treats it as solid from the moment `show bomb` arrives. It knows its owner (`getPlayerId()`).
- Client `FireBlast`: one sprite per `BlastedCell`, texture `cell.type` (`explosion_center`, `explosion_up`, …), removes itself when the animation completes. It is a picture only: no overlap with it sends an event or decides a death. The server decides hits and chains from the fire cells (see [mechanics.md](mechanics.md#chain-reaction-intended)). Chain reactions by blast are intended.
- On `detonate bomb` the client also replaces destroyed boxes with tile 6 in the tilemap and adds spoils and portals from the cells.

## Spoil, portal, tombstone

- `Spoil`: `id`, `row`, `col`, `spoil_type` (`SPEED` 0, `POWER` 1, `BOMBS` 2, `DELAY` 3; `DELAY` only when `isDelaySpoilEnabled`). Client frame in `spoil_tileset`: `BOMBS` 0, `POWER` 1, `SPEED` 2, other 3. The server finds the touch in its tick, removes the spoil, applies it to the server player and broadcasts `spoil was picked`.
- `Portal`: `id`, `row`, `col`. Spawns only at the fixed cells in the map's list from `portalSpawnsFor(mapName)` (`DEFAULT_MAP_PORTAL_SPAWNS`, `ARENA_MAP_PORTAL_SPAWNS`, `SMALL_MAP_PORTAL_SPAWNS`, `BIG_MAP_PORTAL_SPAWNS` in `Bomberman-2.0-Backend/src/constants.ts`) when a blast reaches them. The server finds the entry in its tick, picks a random other portal and broadcasts `teleport player`. The server enforces the cooldown and the transit (`PORTAL_DELAY`, `PORTAL_DELAY_STEP`).
- Tombstone: the server stores `{ row, col }` under a uuid `tombId` when its simulation kills a player and broadcasts `show tombstone`; the client `Tombstone` sprite (id = `tombId`, `playerId`) replaces the dead enemy sprite.

## Shared constants

These values exist in both `Bomberman-2.0-Backend/src/constants.ts` and `Bomberman-2.0/src/utils/constants.ts` and must stay equal: `TILE_SIZE` (35), spoil types (`SPEED`/`POWER`/`BOMBS`/`DELAY`), `INITIAL_POWER`, `STEP_POWER`, `INITIAL_DELAY`, `STEP_DELAY`, `MIN_DELAY`, `INITIAL_SPEED`, `STEP_SPEED`, `MAX_SPEED`, `INITIAL_BOMBS`, `STEP_BOMBS`, `PORTAL_DELAY`, `PORTAL_DELAY_STEP`, `GAME_DURATION`, the tick constants (`TICK_RATE`, `TICK_MS`, `DT`, `msToTicks`, `FIRE_TICKS`, `INPUT_HOLD_TICKS`, `INPUT_QUEUE_CAP`), `PROTOCOL_VERSION`, `POINTS_PER_*`, and the lobby room id (`lobbyId` in `lobby.ts`, `LOBBY_ID` on the client, defined but not used). The texture pack ids are duplicated as well: `TEXTURE_PACKS` and `DEFAULT_TEXTURE_PACK` in `Bomberman-2.0-Backend/src/constants.ts` must list the same ids as `TEXTURE_PACKS` and `DEFAULT_TEXTURE_PACK_ID` in `Bomberman-2.0/src/utils/texturePacks.ts` (`"default"`, `"classic"`; default `"default"`). Map files exist in both repos too (`Bomberman-2.0-Backend/src/maps/`, `Bomberman-2.0/public/assets/maps/`). The client hard-codes the empty tile id 6 in `Playing.onDetonateBomb`. The map ids too: `MAP_NAMES` in `Bomberman-2.0-Backend/src/constants.ts` (unknown → `DEFAULT_MAP` = `default_map`, `toMapName`) and `AVAILABLE_MAPS` in `Bomberman-2.0/src/utils/constants.ts` must list the same maps; `Bomberman-2.0-Backend/test/unit/game.test.ts` checks `MAP_NAMES` against the files in `src/maps/`.

The movement step is shared as a file, not as a constant: `Bomberman-2.0-Backend/src/sim/step.ts` and `Bomberman-2.0/src/game/sim/step.ts` must be equal, apart from their `import` lines. `scripts/check-shared-sim.sh` compares them and runs first in `make ci`. Change one, change the other, and test the change in `Bomberman-2.0-Backend/test/unit/step.test.ts` (the frontend has no tests).

## Adding an entity

1. Create the server class in `Bomberman-2.0-Backend/src/entity/`, with a uuid `id` made on the server, and a registry on `Game` if it lives during a match.
2. Add the server event that announces it, and the client sprite in `Bomberman-2.0/src/game/entities/` (export it from `index.ts`) with `id` set from the payload.
3. Add a group in `Playing.createMap`, a handler in the `socketHandlers` table, and, when the entity changes game state (a pick-up, a hit), its rule in `MatchSim.step` on the server. The client never decides it.
4. Load its texture in `Preload`, and check existence with `textures.exists`.
5. Update [socket-contract.md](socket-contract.md) and this file, then run `./scripts/check-socket-contract.sh`.
