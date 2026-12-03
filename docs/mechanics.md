# Mechanics

The game rules as the code implements them on `dev`: what a bomb does, how long things take, what spoils change, and how a match is won. Values come from `Bomberman-2.0-Backend/src/constants.ts` (server) and `Bomberman-2.0/src/utils/constants.ts` (client). Which side owns each value is in [entities.md](entities.md); the events named here are in [socket-contract.md](socket-contract.md); the match lifecycle is in [architecture.md](architecture.md#lifecycle-of-a-match).

## Grid

- One cell is `TILE_SIZE` = 35 px on both sides. `arena_map` is 28 × 18 cells, `default_map` and `small_map` are 32 × 21, `big_map` is 40 × 24. The game view is capped at 1120 × 735 px (32 × 21 cells) by `Bomberman-2.0/src/routes/game/Game.tsx`; on a bigger map the camera follows the local player, and after its death a living enemy (see [maps.md](maps.md#invariants) and Spectating below).
- Cell of a sprite: `col = floor(x / 35)`, `row = floor(y / 35)` (`currentCol` / `currentRow` in `Bomberman-2.0/src/game/entities/player.ts`). Shared entities sit at the cell centre: `col * 35 + 17.5`.
- The server keeps a `shadow_map` per game: wall (1), box (5), empty (6). Bombs, spoils and players are not in it. See [maps.md](maps.md).

## Movement

The server moves every player. It runs one step each tick (`TICK_RATE` 30 Hz, `dt` = 1 / 30 s) with `stepPlayer` in `Bomberman-2.0-Backend/src/sim/step.ts`, from the keys of the `input` event. The client runs the same function (`Bomberman-2.0/src/game/sim/step.ts`) to predict its own avatar. The two files must match: `scripts/check-shared-sim.sh`. The tick order and the input queue are in [socket-contract.md › Tick and snapshots](socket-contract.md#tick-and-snapshots).

| Value | Constant | Amount |
| --- | --- | --- |
| Start speed (px/s) | `INITIAL_SPEED` | 150 |
| Per `SPEED` spoil | `STEP_SPEED` | +25 |
| Max speed | `MAX_SPEED` | 400 (10 pick-ups) |
| Tick rate | `TICK_RATE` | 30 Hz |

- Arrow keys move; a diagonal is allowed. Each pressed axis moves the player by `speed × dt`, so a diagonal is about 1.41 times faster. With opposite keys, down wins over up and right wins over left.
- The body is a box of `BODY_SIZE` = 32 px (`TILE_SIZE − 3`) around the position. The step moves X first and then Y, and stops the body at the edge of what it hits, so the player slides along a wall.
- Solid: every cell of `shadow_map` that is not empty (walls and boxes), the map edge, and bombs (a box of 27 px, `CELL_BOX`, at the cell centre). Players pass through each other.
- Bomb walk-off: a bomb is not solid for a player whose body overlaps it when the bomb appears, until that body has left it. `show bomb` lists these players in `exempt`.
- The position of a player is the server value. The client draws its own avatar from the prediction and corrects it on each `state`.

## Bombs and fuse

1. **Place.** The bomb bit (space) in an `input` asks for a bomb on the cell of the player (`floor(x / 35)`, `floor(y / 35)`). The server places it only when `activeBombs < bombs` (`bombs` starts at `INITIAL_BOMBS` 1, +1 per `BOMBS` spoil), no bomb is on that cell, and the cooldown has passed. Cooldown = `100 + ((MAX_SPEED − speed) / STEP_SPEED) × 10` ms, in ticks: 200 ms at start speed, 100 ms at max speed. A player in portal transit places no bomb.
2. **Create.** The server copies the owner's current `power` and `delay` into the `Bomb`, stores it in `Game.bombs`, and broadcasts `show bomb`.
3. **Fuse.** The fuse is counted in ticks: `msToTicks(delay)` = `ceil(delay × 30 / 1000)`. A bomb detonates in the tick `placedTick + fuseTicks`, so its fuse is exact to one tick (33 ms) on every screen. Each game has its own simulation, so a bomb still explodes after its owner leaves or disconnects. Fuse `delay` starts at `INITIAL_DELAY` 2000 ms; each `DELAY` spoil subtracts `STEP_DELAY` 200 ms while the value is above `MIN_DELAY` 200 ms (minimum reached after 9 pick-ups). A bomb keeps the delay it had when placed.
4. **Visual fuse.** The client bomb sprite scales to 1.2× over the server fuse `delay` (ms) from `show bomb`. If the payload has no `delay`, it uses `EXPLOSION_TIME` (2000 ms). The 14-frame animation loops at 6 fps. If the `fuseWarning` player setting is on, the bomb flashes (white/red FILL tint pulse) in the last 500 ms of the fuse. On the Canvas renderer, the bomb blinks its alpha (0.4 and 1) instead. If `delay` is 500 ms or less, the flash starts at once. The sprite is removed only on `detonate bomb`.
5. **Detonate.** The server computes the blast (below), deletes the bomb from `Game.bombs` and broadcasts `detonate bomb`. The owner's `activeBombs` goes down by one on the server.

A bomb is solid for the players as described in [Movement](#movement). The server keeps no bomb cells in `shadow_map`.

## Blast

`Bomb.detonate()` in `Bomberman-2.0-Backend/src/entity/bomb.ts`:

- The bomb cell (`explosion_center`) is always blasted.
- In each of the four directions the blast walks up to `power` cells. `power` starts at `INITIAL_POWER` 1 and each `POWER` spoil adds `STEP_POWER` 1, with no cap.
- An **empty** cell is blasted and the walk continues (sprite `explosion_vertical` / `explosion_horizontal`). Bombs and players do not stop a blast.
- A **box** cell is blasted, becomes empty (`destroyed: true`) and stops the walk (sprite `explosion_up` / `_right` / `_down` / `_left`).
- A **wall** cell is also put in `blastedCells` (end sprite drawn over the wall, `destroyed: false`) and stops the walk.
- The end sprites are used only where a box or wall stops the blast. A blast that reaches its full range in open space ends with a straight piece.

On the server each blasted cell is a **fire cell** for `FIRE_TICKS` = `ceil(250 ms × 30 / 1000)` = 8 ticks. The fire cell is a box of 27 px (`CELL_BOX`) at the cell centre. On the client each blasted cell becomes a `FireBlast` sprite (5 frames at 20 fps, so about 250 ms), which is only a picture: it decides nothing. Destroyed boxes become tile 6 in the tilemap.

### Chain reaction (intended)

When a bomb detonates, every bomb that already lies in one of its blasted cells detonates in the **same tick**. This repeats until a detonation reaches no new bomb, so a chain of any length runs in one tick. The server decides it at the moment of the detonation and nowhere else. Fire that still burns does not set off a bomb that is placed into it later: that bomb keeps its own fuse. No client event can detonate a bomb. This is a game mechanic. Do not "fix" it with a grace period or by ignoring early detonations. A chain makes a bomb explode before its fuse ends, which players can read as "bombs got faster"; the real past bugs of that kind were listener ghosting (see [known-traps.md](known-traps.md#event-ghosting-from-a-listener-leak)) and a stale client overlap (see [known-traps.md](known-traps.md#instant-bomb-from-a-stale-client-blast)).

## Death and tombstones

- The server decides every death. In each tick, after the fire cells are updated, a living player dies when the overlap area of its 32 × 32 body with a fire cell (27 × 27) is at least 10 % of the body area (`BODY_SIZE² / 10`, 102.4 px²). Each fire cell is checked alone; the areas of several cells are not added. A 1 px graze does not kill.
- A player in the 500 ms portal transit (below) and a dead player cannot be hit.
- The killer is the owner of the fire cell. If several fire cells hit in one tick, the one that started earliest wins; on a tie, the bomb placed first wins. Your own blast kills you. The server records the death but gives no kill for it (`Player.kill` ignores its own id).
- There is no grace period and no rewind: if the server has not yet got the `input` that moves a player out of the fire, the player dies.
- The server marks the player dead, credits the kill to `killerId`, stores a tombstone at the cell of the player and broadcasts `show tombstone`. All deaths of a tick are applied before the result is judged, so players who die in the same tick can end the match in a draw. Clients draw a `Tombstone` sprite and remove that enemy sprite. The local player hides itself on its own `show tombstone`. Dead players stay in `Game.players`.
- On the client of the dead player only, the view dips to black for ~300 ms (camera fade) and then stays grey (camera ColorMatrix grayscale, WebGL only) until the match scene stops. The board stays visible. This is `deathEffect` in `Bomberman-2.0/src/game/effects.ts`; it is always on.
- **Spectating.** On the same client the camera then follows a living enemy: the killer from `show tombstone.killerId` while it is alive, else the first enemy left (a self-kill has no enemy killer) (`Spectator` in `Bomberman-2.0/src/game/spectator.ts`, created in `Playing.onShowTombstone` on the local player's own `show tombstone`, after the sprites of the players who died in the same tick are destroyed). The followed sprite moves with the snapshot interpolation (`EnemyPlayer.showAt` from `Playing.renderRemotePlayers`). A label fixed to the top of the view reads `Spectating <name>`, with `◀ ▶` while more than one enemy is alive. Left / Right (keys or the thumbstick) switch to the previous or next living enemy. When the followed enemy dies or disconnects (its sprite is destroyed), the first living enemy left takes over; with none left the camera stops following and the label hides. On a map that fits the view the board does not move; on a bigger map (`big_map`) this is how a dead player keeps watching the match. Client only: the server is not told.

## Spoils (power-ups)

Drop: for every destroyed box that is not a portal cell, the server rolls `SPOIL_CHANCE` 50 % and creates a `Spoil` with a uniform random type. The type is one of `SPEED`, `POWER`, `BOMBS`, plus `DELAY` when the game has `isDelaySpoilEnabled`.

Display: the client draws a spoil only when the cell has `destroyed: true` (a box was broken). A blast through a cell that already shows a spoil removes that sprite on every client, and the server deletes that spoil from `Game.spoils`.

Pick-up: in a tick, a living player whose body overlaps the cell box of a spoil (35 × 35 px) picks it up. The server deletes the spoil, applies it to its `Player` and broadcasts `spoil was picked`. Each client removes the sprite, and the picker's client applies it to its local copy for the prediction and the HUD. A player in portal transit picks up nothing.

| Type (value) | Effect | Applied on |
| --- | --- | --- |
| `SPEED` (0) | speed +25 px/s, max 400 | server (counts for the movement) and client copy (prediction) |
| `POWER` (1) | blast range +1 cell, no cap | server (counts for the blast) and client copy |
| `BOMBS` (2) | bombs at the same time +1, no cap | server (counts for the limit) |
| `DELAY` (3) | fuse −200 ms, min 200 ms | server (counts for the fuse) and client copy |

`usePlayerInfo` (`Bomberman-2.0/src/routes/game/hooks/usePlayerInfo.ts`) counts the local player's pick-ups and `Bomberman-2.0/src/routes/game/components/PlayerStats.tsx` shows them in the HUD. Values reset at match end.

## Portals

Only when the game has `isPortalsEnabled`.

- Portal cells are fixed per map: `DEFAULT_MAP_PORTAL_SPAWNS`, `ARENA_MAP_PORTAL_SPAWNS`, `SMALL_MAP_PORTAL_SPAWNS`, `BIG_MAP_PORTAL_SPAWNS` in `Bomberman-2.0-Backend/src/constants.ts` (four cells each, all covered by boxes). `Bomb` gets the list from `portalSpawnsFor(mapName)`; an unknown map name gets the default list.
- A blast on a portal cell creates a `Portal` there instead of a spoil. A cell gets one portal: a later blast on it adds no second one.
- Entering a portal: a living player whose body overlaps a portal box (27 × 27 px) in a tick, and whose last teleport was at least `PORTAL_DELAY` 3000 ms ago, enters it. The server needs at least two portals. It moves the player to the centre of a random other portal and broadcasts `teleport player`.
- Transit: for `PORTAL_DELAY_STEP` 500 ms (15 ticks) the player is in transit. The server applies no input, and the player cannot die, pick up a spoil, enter a portal or place a bomb. `teleport player` carries `until`, the tick when the transit ends, so every client hides the player and its name for the same time.
- Cooldown: `PORTAL_DELAY` 3000 ms (in ticks) counts from the last teleport. The server enforces it.

## Starting, ending and winning

- **Players:** a game starts with at least 2 players (`players.length > 1` in `Pending.tsx` and `EndGameModal.tsx`). The maximum is the map's `max_players`: 12 on `arena_map`, 14 on `default_map`, 8 on `small_map`, 20 on `big_map`.
- **Start countdown:** 3 s, run on each client after `start timer`.
- **Time limit:** `GAME_DURATION` 180 s. The client shows its own countdown (`CountdownTimer.tsx`), which is not synced to the server.
- **End conditions** and their delays (5 s after a win, 2 s when nobody is left, 0 s when a leave or disconnect leaves at most one living player, 180 s time limit) are in [architecture.md › Lifecycle](architecture.md#lifecycle-of-a-match). Stats are processed only for the two death-based endings. After the outcome, the players are frozen until `end game`: they do not move and cannot die, but bombs still explode.

### Points

| Result | Constant | Points |
| --- | --- | --- |
| Kill | `POINTS_PER_KILL` | 1 per victim |
| Win (last alive) | `POINTS_PER_WIN` | 3 |
| Top 3 | `POINTS_PER_TOP3` | 1 |

Top 3: when a death leaves exactly 3 players alive, the server marks those 3 living players (`Game.markTop3`), and they get the top-3 point. In a game that starts with 3 players, nobody gets it.

## Game modes

Chosen by the host on `/map` (`Bomberman-2.0/src/routes/map/SelectMap.tsx` and its `MapForm`) and sent in `create game`:

| Option | Values | Effect |
| --- | --- | --- |
| `mapName` | `arena_map` ("Default map"), `default_map` ("Classic map"), `small_map`, `big_map` | grid, spawns, max players, portal cells |
| `isPortalsEnabled` | default off | portals can appear |
| `isDelaySpoilEnabled` | default off | `DELAY` joins the spoil pool |
| `texturePack` | `default` (default), `classic` | the art every player of the room sees; no effect on play ([assets.md › Texture packs](assets.md#texture-packs)) |

After a match the server creates the next pending game with the same four options. There is no singleplayer or bot mode on `dev`.
