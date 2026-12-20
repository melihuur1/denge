# Denge

[![CI](https://github.com/melihuur1/denge/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/melihuur1/denge/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/melihuur1/denge)](https://github.com/melihuur1/denge/releases/latest)

**Two phones, one ball.** Denge (Turkish for *balance*) is a cooperative, real-time maze game
for two Android phones. Both players steer the **same** ball through a maze, but each one
controls **only one axis** by tilting their phone: the host moves it left and right, the guest
moves it up and down. Neither player can finish a level alone.

The project consists of a Flutter Android app and a server-authoritative Node.js/TypeScript game
server that talk over a versioned WebSocket protocol.

> **Project status:** a working prototype. Everything described below is implemented and covered by
> 843 automated tests (404 Flutter, 439 backend). The game server is deployed on a Linux server
> and reachable over HTTPS/WSS (see [Live deployment](#live-deployment)). Release builds of the
> app connect to it automatically. **Two physical Android phones have played each other on the
> live server** with the production-signed APK, one on mobile data and one on Wi-Fi; one person
> held both phones (see [Physical device testing](#physical-device-testing)). A capacity test with
> **100 automated players** (50 rooms) passed on the live server (see
> [Capacity test](#capacity-test)). The production-signed APK is published as
> [**v1.0.0**](https://github.com/melihuur1/denge/releases/tag/v1.0.0) on GitHub Releases (see
> [Download](#download)). See [Status and limitations](#status-and-limitations).

## Download

[**Denge v1.0.0**](https://github.com/melihuur1/denge/releases/tag/v1.0.0) is the first public
release. It is a production-signed APK for Android 7.0 or later. You need two phones, one for
each player.

- **Direct download:**
  [`denge-1.0.0.apk`](https://github.com/melihuur1/denge/releases/download/v1.0.0/denge-1.0.0.apk)
  (49.3 MB).
- **SHA-256:** `5cb636bceeecb1f9cb39fc6aa0778ef844835cb151e589e3ce1e19ad06d3c703`. The same value
  is in
  [`denge-1.0.0.apk.sha256`](https://github.com/melihuur1/denge/releases/download/v1.0.0/denge-1.0.0.apk.sha256).
- **Signing certificate:** `CN=Denge, O=melihuur1`, SHA-256 `B5:98:13:10:…:D4:48:B6:1E`. The full
  fingerprint is in the release notes and in
  [mobile/docs/android-release-signing.md](mobile/docs/android-release-signing.md).
- **Installation and known limitations** are covered in the
  [release notes](https://github.com/melihuur1/denge/releases/tag/v1.0.0). Installing from a file
  on the phone has not been verified end to end yet.

## Screenshots

The app UI is in Turkish. All images are real captures of the release build on the Android
emulator. Only the status bar and the navigation handle were cropped; in the two connection
screen captures the app bar was cropped as well.

| Main menu | Lobby: host is the X player | Gameplay: level 1 | Connection lost: round paused |
| :---: | :---: | :---: | :---: |
| <img src="docs/screenshots/main-menu.png" width="200" alt="Main menu with the Denge logo, a Play button and a how-to-play section explaining the X and Y players"> | <img src="docs/screenshots/lobby.png" width="200" alt="Waiting room showing room code CQJER3, the X player card with calibration required, a waiting Y player slot and level selection"> | <img src="docs/screenshots/gameplay.png" width="200" alt="Game screen with the maze, the ball near the start, the green goal ring, both controls active and the player's tilt indicator"> | <img src="docs/screenshots/reconnecting.png" width="200" alt="Paused game: the ball is greyed out, a 'game paused' card and a 'reconnecting, attempt 4' banner with a cancel button"> |

| Connected to the live server | No internet connection |
| :---: | :---: |
| <img src="docs/screenshots/live-connected.png" width="200" alt="Connection screen: server connection card says connected, server ready with 3 levels; create room and join-by-code cards below; no server address field"> | <img src="docs/screenshots/no-internet.png" width="200" alt="Connection screen: connection error card saying the internet cannot be reached and to check Wi-Fi or mobile data, with a Try again button; room actions disabled"> |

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
- Live server by default: release builds connect to `wss://denge.melihugur.com/ws` as soon as
  the multiplayer screen opens. Players never type a server address, and release builds refuse
  unencrypted `ws://`. TLS certificates are always verified.
- Clear Turkish messages for no internet, an unreachable server, certificate errors, a full
  server and dropped connections.
- Automatic reconnection with clear paused and reconnecting states.
- Accessibility work: layouts are checked at 320×568 dp with text scaling up to 2.0×.
- Developer tools, hidden in release builds: a single-phone local physics prototype, a sensor
  diagnostics screen and server settings (switch between the live server and a local one).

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

- **Release builds** connect to the live server (`wss://denge.melihugur.com/ws`) automatically.
  There is no server address field, and only `wss://` addresses are accepted.
- **Debug builds** keep the local development setup. On an emulator the app connects to
  `ws://10.0.2.2:8080/ws`, which points to the host machine. On a physical phone it connects to
  the live server. The "Sunucu ayarları" (*server settings*) section switches between the live
  server, the emulator's host machine and any address you type. For a local server on a phone,
  start it with `HOST=0.0.0.0`, put the phone on the same Wi-Fi network and enter
  `ws://<computer-LAN-IP>:<port>/ws`.
- **To bake in another server address**, build with
  `--dart-define=DENGE_SERVER_URL=wss://example.com/ws`. Release builds ignore `ws://` addresses.
- **Release APK signing.** Release builds are signed only with the project's production key; the
  build stops instead of falling back to the debug key, and the password is never written to a
  file in plain text. With the key in place, `mobile/tool/build_release_apk.ps1` builds one
  universal APK and verifies it
  (see [mobile/docs/android-release-signing.md](mobile/docs/android-release-signing.md)).
  Without the key, use debug or profile builds (`flutter run`, `flutter build apk --debug`).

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

There are currently **843 automated tests**: 404 Flutter and 439 backend. All of them pass locally
on Windows. The 821 tests that existed before the live-server integration (Phase 8.5) also passed
on GitHub Actions (Ubuntu) and in Linux containers; the badge at the top shows the latest CI
result on `main`.

| Suite | Area | Tests |
| --- | --- | ---: |
| Backend (439) | `network`: WebSocket server, protocol validation, rate limits, reconnection, multiplayer games over real sockets, trusted proxy | 153 |
| | `physics`: simulation, wall collision, spawn rules, Dart/TypeScript parity | 117 |
| | `game`: rounds, sessions, game loop, pause handling | 81 |
| | `levels`: loader validation, recorded win/loss playthroughs | 52 |
| | `rooms`: room codes, room manager (including a 4,000-step model-based check) | 36 |
| Mobile (404) | `screens`: widget tests for every screen, small-screen and large-text layouts, release and developer connection screens | 135 |
| | `multiplayer`: controller, reconnection, input sender, sensor bridge, notifications | 68 |
| | `network`: protocol parsing against captured server fixtures, connection, transport liveness (ping), server address policy, connection error messages, TLS policy | 79 |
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

### Two phones on the live server

On 21 December 2026 the production-signed release APK (1.0.0) was installed on two physical
phones. The phones then played each other on the live server over two different internet
connections. No bot took part.

| Phone | Android | Display | Connection |
| --- | --- | --- | --- |
| POCO X8 Pro | 16 (HyperOS 3) | 120 Hz | Mobile data (4G LTE), Wi-Fi off |
| Redmi Note 12 | 13 (MIUI 14) | 60 Hz | Wi-Fi (no SIM card) |

**One person held and tilted both phones.** The session verifies the app, the network and the
server on real hardware. It is not a playtest by two separate people; that has not been done yet.

**Installation.** Both phones had an earlier debug-signed build. Android does not update an app
signed with a different key, so that build was uninstalled first. The production APK was then
installed with `adb install`. The APK read back from each phone had the same SHA-256 as the
release file, and no Android, Play Protect or vendor security warning appeared. Installing from a
file on the phone, the way a friend would, was not tested.

| Check | Result |
| --- | --- |
| Start and connection | Cold start 0.66 s (POCO) and 0.73 s (Redmi); both connected to `wss://denge.melihugur.com/ws` on their own |
| Room, calibration, ready | Room created on one phone and joined by code on the other; calibration and ready worked on both |
| Level 1, win (POCO host/X, Redmi Y) | "You did it!" at 24.3 s on both phones |
| Level 2, loss (same roles) | Ball steered into a hole on purpose; "You lost" at 9.9 s on both phones |
| Level 3 (same roles) | Played to the end, including the mobile-data reconnect below; lost at 97.7 s |
| Host leaves the room | The other phone showed "room closed: host left" and stayed connected to the server |
| Level 1, win with roles swapped (Redmi host/X, POCO Y) | "You did it!" at 150.8 s, including the Wi-Fi reconnect below |
| Both phones in agreement | In every round both phones showed the same result, time, ball position and role labels |
| Frame rate during play (SurfaceFlinger) | POCO: 118.8–120.7 fps at 120 Hz; 2 slow frames over all rounds; longest gap 24.9 ms. Redmi: 58–59.9 fps at 60 Hz; one 67 ms hitch about 7 s after its Wi-Fi reconnect, otherwise no gap above 17.1 ms |
| Stability | Neither app process restarted during the session; the system crash log had no entries |

Times are physics time: they stop while a round is paused.

**Reconnection, both verified with the same round continuing:**
- **Mobile data cut on the POCO for 18.7 s during level 3.**
  - Within 1 s the Redmi showed "other player disconnected" with the 30-second countdown.
  - Both phones paused with the ball held in place.
  - The POCO was back in the round within 11 s of the network returning. Its screen then
    showed the next retry due about 3 s later; the exact moment of reconnection was not
    recorded.
  - The same round continued from the same ball position.
- **Wi-Fi switched off on the Redmi for 10.2 s during level 1.**
  - The app reconnected within 5 s after Wi-Fi returned, and the round continued.
  - With Wi-Fi off, the phone could not close its connection, so the server noticed the drop only
    through its 4-second heartbeat. Until then the other phone showed the X axis as "no control",
    and the ball stayed still.

The UI fixes that followed the earlier session (below) were seen working on the POCO while it
was offline:
- the status chip stayed readable;
- the maze did not move when banners appeared;
- the panel showed "no connection; control state unknown" instead of a stale "active" state.

**Feedback and observations**
- The tester found level 3 (*Kusursuz Uyum*) a bit too hard. Levels and physics were not changed.
- On the POCO, with three-button navigation, the system navigation bar is light grey instead of
  matching the dark theme. This is cosmetic.
- Android 13 logs a warning that the predictive back callback is not enabled in the manifest. It
  had no visible effect.

### Earlier session: one phone and a bot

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

The fixes were verified on the emulator and by tests. The three UI fixes were later also seen on
a physical phone in the two-phone session above. The heartbeat detection time was not measured
on a physical phone. An earlier session on the same phone, with the previous UI, measured
30.0 Hz input and 59.7–59.9 fps.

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
- **The Android app against the live server** was verified on the Android emulator (Android 16,
  release APK). A scripted Node.js client connected to the same live server as the second player.
  - The app connected over TLS by itself as soon as the multiplayer screen opened.
  - As guest, it joined by room code, calibrated, marked itself ready and played. During normal
    play the server marked its input valid in 60 of 60 snapshots per 2-second window.
  - As host, it created a room and started the game.
  - With the emulator's network switched off during play, the app showed "no internet" and the
    round paused. When the network came back, the app resumed the same round.
  - Opening the multiplayer screen without internet shows a clear message and a retry button.
- **The production-signed APK** (1.0.0) was then installed on the emulator in place of the
  debug-signed test build, which Android refused to update because the signatures differ. It
  passed the same checks against the live server:
  - automatic TLS connection;
  - creating a room that the scripted client joined, and joining the scripted client's room by
    code;
  - as host and as guest, the server marked the app's input valid in 60 of 60 snapshots per
    2-second window;
  - with the network switched off for 7–8 seconds during play, the round paused and the app
    resumed the same round. The quick follow-up reconnect when the emulator later moved from
    mobile data to Wi-Fi also recovered.
- **Two physical phones** then played each other on the live server with the production-signed
  APK, one on mobile data and one on Wi-Fi (see [Physical device testing](#physical-device-testing)).

## Capacity test

The live server was load-tested on 16 December 2026 with **automated clients, not people**. One
Windows machine opened real WSS connections and used the normal protocol: create room, join,
ready, start. Each automated player sent 30 Hz input and received 30 Hz snapshots for the whole
test. Load was increased step by step, and each level was measured for at least 120 seconds. New
connections were paced at 24 per minute, below the server's per-IP limit of 30. No limit,
resource cap or configuration was changed for the test.

| Rooms / players | Host CPU (cores, avg) | Caddy | Game server | Event-loop delay p99¹ | Physics / snapshots (avg) | Server outbound |
| --- | ---: | ---: | ---: | ---: | --- | ---: |
| 1 / 2 | 0.15 | 0.03 | 0.05 | 1.8 ms | 60.00 Hz / 30.00 Hz | 0.2 Mbit/s |
| 5 / 10 | 0.28 | 0.09 | 0.11 | 2.4 ms | 60.00 Hz / 30.00 Hz | 1.1 Mbit/s |
| 10 / 20 | 0.36 | 0.14 | 0.15 | 2.7 ms | 60.00 Hz / 30.00 Hz | 2.2 Mbit/s |
| 25 / 50 | 0.64 | 0.28 | 0.26 | 4.8 ms | 60.00 Hz / 30.00 Hz | 5.4 Mbit/s |
| **50 / 100** | **1.04** | 0.50 | 0.38 | 7.2 ms | 60.00 Hz / 30.00 Hz | 10.8 Mbit/s |

¹ Measured indirectly: the response time of `/health`, probed every 100 ms from inside the
backend network. The game server's own process was not instrumented.

- **Verified: 100 concurrent automated players in 50 rooms.**
  - They played for about 8 minutes at full load: a 120-second measurement followed by a
    5-minute sustained run.
  - There were no unexpected disconnects and no server errors.
  - In all 1.56 million snapshot intervals the physics advanced by exactly two steps, so no
    physics time was dropped.
  - The game server stayed under 125 MiB of memory and Caddy under 80 MiB. Swap was not used.
  - CPU use did not drift during the sustained run. Caddy (TLS and proxying) used more CPU than
    the game server.
- **The client side was limited by the load generator's network.** The generator ran on home
  2.4 GHz Wi-Fi, which carried about 18 Mbit/s down and 13 Mbit/s up to the server.
  - From 25 rooms on, round-trip times measured on the client had long tails (p99 0.35–3.7 s).
  - The same WebSocket round trip measured on the server itself stayed below 8 ms at p99.
  - The tails came from the generator's link, not from the server.
- **Not verified: 100 rooms with 200 players.** Downloading the snapshots for that many players
  needs about 22 Mbit/s into one client machine, more than the generator's link could carry. 100
  rooms is also the server's configured room limit. A linear extrapolation suggests the server
  would reach the VPS's sustained CPU limit (about 1.7 cores) at roughly 80–90 rooms. This is an
  estimate, not a measurement.

## Status and limitations

**Not done yet**
- **A playtest by two separate people.** Two physical phones have played each other on the live
  server, but one person held and tilted both.
- **Physical phones with Android 7–12.** Real-device testing has covered Android 13 and 16 only.
- **Installing the APK from a file.** The test phones were set up with `adb install`. The on-phone
  flow has not been verified: allowing installs from an unknown source, and any Play Protect
  prompt.
- **A Play Store listing.** The APK is published only on
  [GitHub Releases](https://github.com/melihuur1/denge/releases).

**Known limitations**
- Android only; iOS is not configured.
- The UI is Turkish only, with no localization.
- Rooms live in memory on a single server instance: a restart ends all rooms and games, and
  horizontal scaling is not possible.
- There are no accounts or authentication. Rooms are protected by their random code, and
  reconnection by the resume token.
- Local and LAN development play (debug builds) uses unencrypted `ws://`. Release builds only
  use `wss://`, which the Caddy setup provides.
- **Older Android versions and TLS.** The app supports Android 7.0 (API 24) and later. However, the
  live server's Let's Encrypt certificate chain ends at ISRG Root X1, which Android trusts only
  from 7.1.1. On Android 7.0 the secure connection may fail with a certificate error. This has not
  been tested, and certificate checks are never skipped.
- **Input bursts after a network stall.** While a connection stalls, the app keeps writing its
  30 Hz input to the socket, and the queued messages arrive together once the network recovers.
  - After a stall of more than about 1.3 s, the server's per-connection input limit rejects part
    of the burst (`RATE_LIMITED`).
  - After more than about 3 s, the server closes the connection (code 1008), and the app resumes
    its session.
  - This was seen once during the capacity test. A client-side mitigation has been designed but
    not applied.
- **No automatic reconnect outside a room.** If the connection drops on the connection screen
  (for example when a phone switches from mobile data to Wi-Fi), the player taps "Tekrar Dene"
  (*try again*). Inside a room, reconnection is automatic.
- Per-IP limits treat players behind the same carrier-grade NAT as one client.
- There are only three levels and no progression.

**Not yet verified on a real device**
- Large system font sizes, and screen sizes other than those of the two test phones.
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
