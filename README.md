# Denge

[![CI](https://github.com/melihuur1/denge/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/melihuur1/denge/actions/workflows/ci.yml)

**Two phones, one ball.** Denge (Turkish for *balance*) is a cooperative, real-time maze game
for two Android phones. Both players steer the **same** ball through a maze, but each one
controls **only one axis** by tilting their phone: the host moves it left and right, the guest
moves it up and down. Neither player can finish a level alone.

The project consists of a Flutter Android app and a server-authoritative Node.js/TypeScript game
server that talk over a versioned WebSocket protocol.

> **Project status:** a working prototype. Everything described below is implemented and covered by
> automated tests; all 821 tests pass on GitHub Actions. The game server is deployed on a Linux
> server and reachable over HTTPS/WSS (see [Live deployment](#live-deployment)). The game has been
> played on one physical Android phone against a scripted second player, using a server on the
> local network. The app has **not** yet been connected to or tested against the live server, it
> has **not** been tested with two physical phones, and it is **not** signed with a production
> key. See [Status and limitations](#status-and-limitations).

## Screenshots

The app UI is in Turkish. All four images are real captures of the release build on the
Android emulator. Only the status bar and the navigation handle were cropped.

| Main menu | Lobby: host is the X player | Gameplay: level 1 | Connection lost: round paused |
| :---: | :---: | :---: | :---: |
| <img src="docs/screenshots/main-menu.png" width="200" alt="Main menu with the Denge logo, a Play button and a how-to-play section explaining the X and Y players"> | <img src="docs/screenshots/lobby.png" width="200" alt="Waiting room showing room code CQJER3, the X player card with calibration required, a waiting Y player slot and level selection"> | <img src="docs/screenshots/gameplay.png" width="200" alt="Game screen with the maze, the ball near the start, the green goal ring, both controls active and the player's tilt indicator"> | <img src="docs/screenshots/reconnecting.png" width="200" alt="Paused game: the ball is greyed out, a 'game paused' card and a 'reconnecting, attempt 4' banner with a cancel button"> |

## How the game works

- One player creates a room and becomes the **host and X player**: tilting the phone left or
  right moves the ball horizontally.
- The other player joins with a 6-character room code and becomes the **guest and Y player**:
  tilting forward or back moves the ball vertically.
- Both players calibrate their phone (held flat for about a second) and mark themselves ready.
  The host picks a level and starts a 3-second countdown.
- The ball must reach the green goal without its centre falling into a hole. The ball only
  moves while **both** players are sending fresh input. If either input is missing or stale, the
  server stops the ball in place.

Three levels ship with the server: *İlk Denge* (easy, 3 walls, no holes), *Hassas Adımlar*
(medium, 4 walls, 3 holes) and *Kusursuz Uyum* (hard, 7 walls, 5 holes).

## Features

**Android app**
- Main menu, connection screen, waiting room and game screen built on a small design system.
  The logo is drawn in code, and the Android launcher icon and splash screen are derived from
  it. There are no external fonts or image assets.
- Rooms: create, join by code, level selection (host only), per-player ready state and
  calibration status.
- Game screen:
  - a maze rendered from server geometry;
  - countdown, win and loss cards;
  - live control indicators and a tilt gauge;
  - recalibration during play;
  - a collapsible "technical info" panel with live measurements.
- Automatic reconnection with clear paused and reconnecting states.
- Accessibility work: layouts are checked at 320×568 dp with text scaling up to 2.0×.
- Developer tools, hidden in release builds: a single-phone local physics prototype and a sensor
  diagnostics screen.

**Game server**
- Rooms, roles, ready flow, countdown, win/loss detection and return to lobby.
- A single fixed-step physics loop for all rooms, with 30 Hz state snapshots.
- Reconnection with resume tokens and a 30-second grace period during which the round is paused.
- Strict message validation, per-connection and per-IP rate limits, and an origin policy.
- Optional `TRUSTED_PROXIES` support so per-IP limits keep working behind a reverse proxy.

**Delivery**
- Multi-stage Docker image: non-root user, health check, graceful shutdown.
- A local Compose file and a production Compose file with Caddy for HTTPS/WSS. The production
  stack runs either with its own Caddy or behind a central Caddy shared by several projects on
  the same server. The live deployment uses the central layout.
- A GitHub Actions workflow that analyzes, tests and builds the mobile app and the backend on every
  push to `main` and on pull requests.

## Tech stack

| Area | Technology |
| --- | --- |
| Mobile app | Flutter 3.50.1 (stable), Dart 3.14; Android only (min SDK 24, target SDK 36) |
| Mobile packages | `sensors_plus` 7.1.1 (accelerometer), `web_socket_channel` 3.0.3, `material_ui` 1.11.1 |
| Server | Node.js 26.13 (LTS), TypeScript 7.0, `ws` 8.23; no web framework, no database |
| Tests | `flutter_test`; Node's built-in `node:test` |
| Containers | Docker (multi-stage, `node:26.13.0-alpine`), Docker Compose |
| Reverse proxy | Caddy 2.11.9 (automatic HTTPS, WebSocket proxying) |
| CI | GitHub Actions (`.github/workflows/ci.yml`) |

## Architecture

```mermaid
flowchart LR
  subgraph APP["Flutter app (the same app runs on both phones)"]
    direction TB
    ACC["AccelerometerService<br/>sensors_plus, 20 ms sampling"]
    TILT["TiltProcessor<br/>1 s calibration, low-pass tau 100 ms,<br/>full scale 4.9 m/s², 8% dead zone"]
    BRIDGE["MultiplayerSensorBridge + GameAxisMapper<br/>keeps only this player's axis"]
    SEND["InputSender<br/>about 30 Hz, value -1..1 or null"]
    CTRL["MultiplayerController<br/>room and round state, reconnection"]
    CONN["DengeConnection + WebSocketChannelTransport<br/>request/response matching, 4 s client ping"]
    INTERP["SnapshotInterpolator<br/>67 ms render delay, no prediction"]
    PAINT["MazeBoardPainter + MazePainter"]
    ACC --> TILT --> BRIDGE --> SEND --> CTRL
    CTRL <--> CONN
    CTRL --> INTERP --> PAINT
  end

  subgraph SRV["Game server (Node.js, TypeScript, ws)"]
    direction TB
    WS["DengeServer<br/>/ws and /health, message validation,<br/>rate limits, client IP resolution"]
    ROOMS["RoomManager<br/>6-char codes, host = X, guest = Y"]
    RECON["ReconnectRegistry<br/>resume tokens, 30 s grace"]
    SESS["GameSessionManager / GameSession<br/>ready, countdown, inputs valid for 300 ms"]
    LOOP["GameLoop<br/>fixed 1/60 s steps, snapshots at 30 Hz"]
    ROUND["GameRound + BallSimulation<br/>walls, holes, goal"]
    LEVELS["LevelCatalog<br/>levels/*.json, validated at startup"]
    WS --> ROOMS
    WS --> RECON
    WS --> SESS
    LOOP --> SESS --> ROUND
    LEVELS --> ROUND
    LOOP -->|"snapshot and result callbacks"| WS
  end

  CADDY["Caddy (production only)<br/>TLS termination, overwrites X-Real-IP"]
  CONN -->|"lobby requests, input about 30 Hz"| WS
  WS -->|"room_state, game_snapshot 30 Hz, game_result"| CONN
  CONN -.->|"wss:// in production"| CADDY
  CADDY -.-> WS
```

### Server-authoritative simulation

- **Only the server simulates.** Clients send a single number per tick: their axis value in
  `[-1, 1]`, or `null` when the sensor is unusable. Messages that carry positions, velocities,
  roles or player IDs are rejected.
- **Fixed timestep.** One central `GameLoop` advances every active round in fixed 1/60 s steps
  using a monotonic clock and an accumulator. It catches up at most 5 steps per tick, so a stalled
  process falls behind instead of fast-forwarding. Snapshots go out at about 30 Hz; each snapshot
  is serialized once and sent to both players as the same text.
- **Physics.** `BallSimulation` uses a 320×320 field, a 16-unit ball, maximum acceleration
  650 units/s², maximum speed 260 units/s and friction 2.8. Collisions are against axis-aligned
  walls. A round is lost when the ball's centre falls into a hole and won when the ball lies
  completely inside the goal.
- **Input validity.** An input is valid for 300 ms from the moment the server receives it.
  Client timestamps are never trusted. Inputs sent during the countdown are discarded when play
  starts, so both players must actively send fresh input before the ball moves.
- **Levels and parity.** Levels are JSON files, validated at startup by building a real
  `GameRound` from them. Each level has recorded input sequences that are replayed in tests to
  prove it can be won and lost. The TypeScript physics core is also parity-tested against the
  original Dart prototype (`server/tools/parity`).

### WebSocket protocol and synchronization

- **Envelope.** Protocol version 1 uses JSON text frames: `{ v, type, requestId, payload }`.
  Direct responses echo the `requestId`; broadcast events carry none.
- **Message types.**
  - Lobby requests: `create_room`, `join_room`, `select_level`, `set_ready`, `start_game`,
    `return_to_lobby`, `leave_room`.
  - Gameplay: `input`, sent at about 30 Hz with a strictly increasing `seq` per round.
  - Server events: `game_started` (full level geometry, physics constants and timing),
    `game_snapshot` (phase, ball position and velocity, both control states, `paused` flag) and
    `game_result`.
- **Fixtures.** The mobile tests use protocol fixtures captured from the real compiled server.

### Sensor processing (client)

- **Sampling and calibration.** The accelerometer is sampled every 20 ms.
  `TiltProcessor` averages about one second of readings while the phone lies flat to calibrate.
- **Filtering and scaling.**
  - A time-constant low-pass filter with τ = 100 ms smooths each axis.
  - Tilt is normalized so that ±4.9 m/s² (≈ g·sin 30°) maps to full deflection.
  - A continuous 8% dead zone suppresses hand tremor.
  - Readings older than 500 ms count as invalid.
- **Axis mapping.** `GameAxisMapper` converts device axes into game axes (+X right, +Y down).
  Each player transmits only their own axis.
- **Sending.** `InputSender` keeps a steady ~30 Hz stream with at least 25 ms between messages
  and no burst replay after a stall. It sends `null`, which stops the ball safely, when
  calibration is missing or the sensor data is stale.

### Rendering and interpolation (client)

- **Delayed interpolation.** The ball is drawn 67 ms behind real time, interpolated linearly
  between authoritative snapshots. The client does no prediction or extrapolation. When a round
  ends, the exact final server position is pinned.
- **Two paint layers.** The static maze layer is cached behind a `RepaintBoundary`; only the ball
  is repainted each frame.
- **Stale data.** If no snapshot arrives for 1.5 s in an unpaused round, the control indicators
  switch to "no data from server" instead of showing a stale "active" state.

### Reconnection

```mermaid
sequenceDiagram
    participant A as Phone A (connection lost)
    participant S as Server
    participant B as Phone B
    Note over A,S: Wi-Fi drops without a TCP close
    S->>S: missing pong at a 4 s heartbeat (detected in about 4-8 s)
    S->>B: player_disconnected, room_state, snapshot with paused = true
    Note over S: ball stopped, physics and countdown frozen, 30 s grace period
    A->>A: own 4 s ping times out, retries after 1, 2, 3, 5 s
    A->>S: new WebSocket, welcome
    A->>S: resume_room (roomCode, resumeToken)
    S->>A: room_resumed (same player, role and round)
    S->>B: player_reconnected, room_state, snapshot with paused = false
    Note over A,B: the ball moves again once both players send fresh input
```

- **Resume tokens.** The server issues a 43-character, base64url resume token per room
  membership. The client keeps it in memory only: never on disk, in logs or in the UI.
- **What survives a drop.** The membership, role and round survive an unexpected drop for
  30 seconds. Nobody else can take the free seat in the meantime. If the grace period expires,
  the normal leave rules apply.
- **Server responses.**
  - `SESSION_ACTIVE`: the old socket is still considered alive. The server pings it, closes it
    if no pong arrives within 3 s, and the client retries after 2.5 s.
  - `RATE_LIMITED`: the client backs off for 4, 7 and then 10 s.
  - `RESUME_FAILED`: the client stops retrying.
- **Client retry budget.** The client gives up after 45 s or 20 attempts and offers "Try again"
  or "Cancel".
- **App lifecycle.** Sending the app to the background closes the socket without leaving the
  room, and recovery starts when it returns. Calibration must then be redone.

### Abuse limits and deployment security

- **Rate limits.**
  - Message token buckets per connection: 80/s total, 20/s for lobby messages, 45/s for input.
  - Room actions: 5 per 10 s per connection and 20 per 10 s per IP.
  - New connections: 30 per minute per IP. Concurrent connections: 250 in total.
- **Message limits.** Messages are capped at 8 KiB and binary frames are rejected.
- **Client IP behind a proxy.** By default the client IP is the TCP peer address, and IP headers
  are ignored. With `TRUSTED_PROXIES` set, the server accepts a single `X-Real-IP` value, and
  only from the listed proxy address.
- **Production layout.** In the production Compose file, only Caddy publishes ports (80 and 443).
  The game server sits on an internal Docker network with no published port and no outbound
  access. Caddy has a fixed address on that network, and it is the only address the server trusts.
- **Central Caddy for several projects.** One Caddy instance can serve several projects on the
  same server, each on its own subdomain. Every project gets its own internal network and a
  unique service name; Caddy reaches Denge as `denge-server`. A shared name such as `server`
  would resolve to only one project once Caddy joins several networks.

## Repository layout

```
.
├── .github/workflows/ci.yml        CI: Flutter analyze/test, backend typecheck/test/build
├── docs/screenshots/               README images (real emulator captures)
├── mobile/                         Flutter Android app
│   ├── lib/
│   │   ├── design/                 theme tokens, shared components, logo painter
│   │   ├── game/multiplayer/       maze painters, snapshot interpolator
│   │   ├── game/prototype/         local single-phone physics (developer tools)
│   │   ├── multiplayer/            controller, input sender, sensor bridge, models
│   │   ├── network/                protocol, server messages, connection, transport
│   │   ├── platform/               emulator detection (Android method channel)
│   │   ├── screens/                home, connect, lobby, game, developer screens
│   │   └── sensors/                accelerometer service, tilt processing
│   ├── test/                       widget, unit and protocol-fixture tests
│   └── android/                    Android project (icons, splash, manifest)
└── server/                         Node.js / TypeScript game server
    ├── src/
    │   ├── physics/                ball simulation and collision
    │   ├── game/                   rounds, sessions, the central game loop
    │   ├── levels/                 level loading and validation
    │   ├── rooms/                  room codes, room manager
    │   └── network/                WebSocket server, protocol, validation, rate limits,
    │                               reconnection, client address resolution, config
    ├── levels/                     level-01..03.json
    ├── test/                       unit and real-WebSocket integration tests
    ├── tools/                      physics parity and level preview tools
    ├── docs/                       protocol, Docker and deployment guides (Turkish)
    ├── deploy/                     Caddyfiles, central Caddy template, env example, local TLS test kit
    ├── Dockerfile, compose.yaml, compose.prod.yaml
    └── package.json, package-lock.json
```

## Running locally

### Prerequisites

- Node.js 26.13 or a newer 26.x release (`engines: node >= 26`)
- Flutter 3.50.1 (stable) with the Android SDK, plus an emulator or an Android 7.0+ phone
- Docker (optional)

### Game server

```sh
cd server
npm ci
npm run build
npm start                      # ws://127.0.0.1:8080/ws, health: http://127.0.0.1:8080/health
```

The server is configured through environment variables:

| Variable | Default | Meaning |
| --- | --- | --- |
| `HOST` | `127.0.0.1` | Listen address. Use `0.0.0.0` to accept phones on your LAN (plain `ws://`, no TLS). |
| `PORT` | `8080` | Listen port |
| `ALLOWED_ORIGINS` | empty | Comma-separated origins for browser clients. The mobile app sends no `Origin`. |
| `TRUSTED_PROXIES` | empty | Exact IPs of a reverse proxy whose `X-Real-IP` header is trusted |

On Windows, port 8080 may fall into a range reserved by Hyper-V or WSL. In that case use another
port, for example `PORT=18080`.

### Android app

```sh
cd mobile
flutter pub get --enforce-lockfile
flutter run
```

- **On an emulator**, the server address is pre-filled with `ws://10.0.2.2:8080/ws`, which points
  to the host machine.
- **On a physical phone**, start the server with `HOST=0.0.0.0`, put the phone on the same Wi-Fi
  network, and enter `ws://<computer-LAN-IP>:<port>/ws` under "Sunucu ayarları" (*server
  settings*).
- **To bake in a server address**, build with `--dart-define=DENGE_SERVER_URL=wss://example.com/ws`.
- **Release builds.** `flutter build apk --release` works, but the APK is signed with the debug
  key. It is suitable for testing only.

### Docker

```sh
cd server
docker compose up -d --build   # ws://127.0.0.1:18080/ws, published on loopback only
docker compose down
```

The production stack (`compose.prod.yaml`) adds Caddy with Let's Encrypt certificates and keeps
the game server on an internal network. It needs a domain name and the variables in
`deploy/.env.example`. It can also run behind a central Caddy shared with other projects
(`deploy/central-caddy/`). Step-by-step instructions for both layouts, including updates and
rollback, are in [`server/docs/deployment.md`](server/docs/deployment.md).

Both layouts are verified locally against real Caddy containers that use Caddy's internal CA.
The central layout is also running on a public server (see [Live deployment](#live-deployment)).

## Testing

```sh
# Backend: type check, then build + run every test
cd server && npm ci && npm run typecheck && npm test

# Mobile: static analysis + every test
cd mobile && flutter pub get --enforce-lockfile && flutter analyze && flutter test
```

There are currently **821 automated tests**. All of them pass on GitHub Actions (Ubuntu), on
Windows and in Linux containers.

| Suite | Area | Tests |
| --- | --- | ---: |
| Backend (439) | `network`: WebSocket server, protocol validation, rate limits, reconnection, multiplayer games over real sockets, trusted proxy | 153 |
| | `physics`: simulation, wall collision, spawn rules, Dart/TypeScript parity | 117 |
| | `game`: rounds, sessions, game loop, pause handling | 81 |
| | `levels`: loader validation, recorded win/loss playthroughs | 52 |
| | `rooms`: room codes, room manager (including a 4,000-step model-based check) | 36 |
| Mobile (382) | `screens`: widget tests for every screen, small-screen and large-text layouts | 132 |
| | `multiplayer`: controller, reconnection, input sender, sensor bridge, notifications | 65 |
| | `network`: protocol parsing against captured server fixtures, connection, transport liveness (ping), server address | 63 |
| | `sensors`: accelerometer service, tilt processing, calibration | 61 |
| | `game`: maze painting, snapshot interpolation, axis mapping, local physics prototype | 47 |
| | `design`: theme tokens | 8 |
| | Android resources (label, icons, splash) and app smoke test | 6 |

**Continuous integration.** `.github/workflows/ci.yml` defines two jobs on `ubuntu-24.04`:
- Flutter 3.50.1: `pub get --enforce-lockfile`, `analyze`, `test`.
- Node.js 26.13.0: `npm ci`, `typecheck`, `test`, `build`.

All actions are pinned to commit SHAs. The workflow runs on every push to `main`, on pull
requests and on demand; the badge at the top shows the latest result on `main`.

The [first run](https://github.com/melihuur1/denge/actions/runs/49246864956), on the initial
commit, passed **821/821** tests:
- Mobile (Flutter): 382 passed, none skipped. `flutter analyze` reported no issues.
- Backend (Node.js): 439 passed, none skipped. `npm ci`, typecheck and build succeeded.

## Physical device testing

A real-hardware session was run with **one** physical phone (Android 13, 60 Hz display) on the
same Wi-Fi network as the server. The **second player was a scripted Node.js bot**, not a second
phone.

| Check | Result |
| --- | --- |
| Full flow: menu → connect → lobby (both roles) → calibration → play | Passed |
| Win (level 1, phone as host/X) | "You did it!" card after 56.5 s, return to lobby works |
| Loss (level 2, phone as guest/Y) | "Ball fell into a hole" after 213.9 s; 13.6 s of pauses correctly excluded from the time |
| Input accepted by the server | 30.00 Hz in both rounds, 0 rejected |
| Snapshots received | 30.00 Hz and 29.97 Hz |
| Frame rate (SurfaceFlinger, ≥ 30 s continuous play) | 59.9 fps; longest frame 17.0 ms; no frame gap above 25 ms |
| Other player disconnects (bot) | Game paused at once with a countdown; bot returned after 10.6 s and play resumed in the same round |
| Own Wi-Fi switched off for about 15 s | Disconnect shown within 3 s; reconnected about 1.1 s after Wi-Fi returned; same round continued |
| Tester's subjective feedback | Maze size, control indicators and control feel fine; no perceived lag; reconnection screens clear |

This session found four issues, all followed up in a later phase:
- **The server detected a sudden Wi-Fi loss only after about 13 s.** The heartbeat was later
  shortened from 10 s to 4 s. With real WebSocket clients behind a proxy that silently drops
  traffic, detection then took 4.3–7.7 s (median 5.9 s over 16 runs). On the emulator it took
  4.1–7.8 s.
- **Three UI issues:** a truncated status chip, the maze shifting when a banner appeared, and a
  stale "active" control state while disconnected. These were fixed.

The fixes are verified on the emulator and by tests, **but not yet re-tested on a physical
phone**. An earlier session on the same phone, with the previous UI, measured 30.0 Hz input and
59.7–59.9 fps.

## Live deployment

The game server has been running on a Linux server since 16 December 2026:

| Endpoint | Address |
| --- | --- |
| Health check | https://denge.melihugur.com/health |
| Game WebSocket | `wss://denge.melihugur.com/ws` |

- **Setup.** Ubuntu 24.04 with Docker Engine, in the central Caddy layout. Caddy terminates TLS
  and is the only container that publishes ports (80 and 443). The game server has no published
  port and no outbound internet access.
- **TLS.** A Let's Encrypt certificate that Caddy manages. HTTP redirects to HTTPS, and only
  TLS 1.2 and 1.3 are accepted.
- **Verified on the live server** with real clients over the internet:
  - the health check;
  - a full two-client game (create, join, ready, start, 30 Hz snapshots);
  - reconnection with a resume token, and expiry of the 30-second grace period;
  - spoofed `X-Real-IP`, `X-Forwarded-For` and `Forwarded` headers: per-IP limits still apply
    to the real address, checked from two different source IPs;
  - only ports 22, 80 and 443 reachable from outside;
  - both containers coming back on their own after a server reboot.
- **Not yet done against the live server.** The Android app has not been pointed at it or tested
  with it, and no physical phones have played on it.

## Status and limitations

**Not done yet**
- **Two physical phones playing each other.** All real-device testing so far used one phone and
  a bot.
- **The app against the live server.** The backend is live, but the Android app has not yet been
  configured for `wss://denge.melihugur.com/ws` or tested against it. All device testing so far
  used a server on the local network.
- **A production-signed APK.** The release build is signed with the debug key; there is no upload
  key and no Play Store listing.

**Known limitations**
- Android only; iOS is not configured.
- The UI is Turkish only, with no localization.
- Rooms live in memory on a single server instance: a restart ends all rooms and games, and
  horizontal scaling is not possible.
- There are no accounts or authentication. Rooms are protected by their random code, and
  reconnection by the resume token.
- Local and LAN play use unencrypted `ws://`. TLS is only available through the Caddy setup.
- Per-IP limits treat players behind the same carrier-grade NAT as one client.
- There are only three levels and no progression.

**Not yet verified on a real device**
- Level 3, large system font sizes and other screen sizes.
- Android 7–11 launcher icons and splash screen, and themed (monochrome) icons.

## Documentation

The detailed documents are written in Turkish.

- [`server/docs/protocol.md`](server/docs/protocol.md): the full WebSocket protocol (v1). It
  covers messages, error codes, timing, rate limits and reconnection rules.
- [`server/docs/docker.md`](server/docs/docker.md): the Docker image, local Compose setup, and
  the reverse-proxy / `TRUSTED_PROXIES` design.
- [`server/docs/deployment.md`](server/docs/deployment.md): production deployment with Caddy
  (HTTPS/WSS), either self-contained or behind a central Caddy shared by several projects. It
  covers setup, updates, rollback, backups, troubleshooting and the live deployment record.
- [`mobile/README.md`](mobile/README.md): phase-by-phase notes on the app. They cover UI,
  sensors, reconnection and Android identity.
- [`server/tools/parity/README.md`](server/tools/parity/README.md): the Dart ↔ TypeScript
  physics parity references.
- [`server/tools/level-preview/README.md`](server/tools/level-preview/README.md): rendering
  level previews.

## Development approach

The project was built in small, explicitly specified phases. Each phase ended with automated
tests, a written report, and review and acceptance by the developer before the next one began.
An AI coding agent (Claude Code) did much of the implementation and testing under the
developer's direction. The developer ran the physical-device sessions.

## License

No license has been chosen yet. Until one is added, all rights are reserved.
