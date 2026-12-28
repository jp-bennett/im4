# wx-relay (prototype)

Relays NWS storm warnings for chosen counties over Meshtastic: a text message,
then a radar card as a reply to it. The card is an im4 image of current radar
reflectivity with the warning outline, pinned to the map
(`PacketMedia.im4_area`), sent on portnum 80 (`PACKET_MEDIA_APP`).

Prototype status: tested against the live NWS and radar services in dry-run
mode, not against a radio. `PacketMedia.im4_area` is from an open protobufs
pull request ([meshtastic/protobufs#1213](https://github.com/meshtastic/protobufs/pull/1213)), so receiving clients need that change.

## Run

Node 22 or later, and the im4 JavaScript build: run `bash tool/build_js.sh` in
the repository root first. Sending needs Python 3 with `pip install meshtastic`.

```sh
node wxrelay.mjs --zone OKC031 --dry-run out/            # write what would be sent
node wxrelay.mjs --zone OKC031 --port /dev/ttyUSB0 --channel 1
node wxrelay.mjs --test-alert-at 40.02,-88.99 --once --dry-run out/
npm test
```

| Option | Default | |
| --- | --- | --- |
| `--zone` | | NWS county zone, repeatable: state, `C`, county FIPS (`OKC031` is Comanche County, OK) |
| `--events` | Tornado, Severe Thunderstorm, Flash Flood Warning | Comma-separated NWS event names |
| `--dry-run DIR` | | Write messages to `DIR` (text, `PacketMedia` bytes, PNG preview, `log.jsonl`) |
| `--port`, `--host` | | Send through a node on a serial port or over TCP |
| `--channel` | 0 | Channel index to send on |
| `--poll` | 60 | Seconds between alert checks |
| `--radar-every` | 600 | Seconds between radar cards for a warning in force |
| `--max-radar-age` | 600 | Radar older than this many seconds makes no card |
| `--user-agent` | `wx-relay prototype` | NWS asks for an app name and a contact |
| `--test-alert-at LAT,LON` | | Add a made-up warning there, labelled TEST in everything sent |
| `--state FILE` | | Keep what was sent here, so a restart does not send it again |
| `--config FILE` | | Read these settings from a JSON file (`zones`, `events`, `port`, `host`, `channel`, `python`, `userAgent`, `state`, `poll`, `radarEvery`, `maxRadarAge`, `dryRun`, `testAlertAt`, `texts`, `security`); options on the command line win |
| `--protocol` | `media` | `media`: outline and radar cards as `PacketMedia` (port 80). `alerts`: the draft WeatherAndAlerts protocol (port 14), see below (`"protocol"` in the config file) |
| `--security` | `any` | What the channel adds to each packet, which sets how big texts and cards may be: `any` fits every channel, `aead` for a channel with AEAD encryption, `plain` for one with neither AEAD nor signing (`--no-aead` is an older name for `plain`) |
| `--once` | | One check, then exit |

A text that fails to send is tried again at the next check, and a warning
counts as sent only once its text has gone out; a card that fails is tried
again too. The Python bridge to the node is restarted if it exits, and killed
and restarted if a send takes over 90 seconds.

## Raspberry Pi service

For a stationary relay, such as a Raspberry Pi 5 with a node on USB:

1. Raspberry Pi OS (Bookworm, 64-bit) with Node 22 or later (the packaged one
   is older: use the linux-arm64 build from nodejs.org or NodeSource).
2. A checkout of this repository that the service user can read, such as
   `/opt/im4`, with `build/im4.js` built. The setup script builds it if the
   Dart SDK is installed; otherwise build it on another machine and copy it.
3. `sudo tools/wx-relay/deploy/setup-pi.sh`. It makes a `wxrelay` user in the
   `dialout` group, installs the Meshtastic library in `/opt/wx-relay/venv`,
   writes `/etc/wx-relay.json` from `deploy/wx-relay.json.example` (kept if it
   exists) and enables the `wx-relay` systemd service without starting it.
4. Edit `/etc/wx-relay.json`: zones, the node's `port` (`/dev/ttyACM0` or
   `/dev/ttyUSB0`) or `host`, `channel`, and a contact in `userAgent`.
5. Try it without the radio, then start it:

   ```sh
   sudo -u wxrelay node tools/wx-relay/wxrelay.mjs --config /etc/wx-relay.json --dry-run /tmp/wx-test --once
   sudo systemctl start wx-relay
   journalctl -u wx-relay -f
   ```

The service restarts on failure, keeps its state in
`/var/lib/wx-relay/state.json`, and stops cleanly on `systemctl stop`. To
update: `git pull`, rebuild `build/im4.js` if the library changed, and
`sudo systemctl restart wx-relay`.

## What it sends

- New warning: the NWS headline and the counties as text (at most 200
  bytes, ending "NWS via mesh relay, unofficial."), then its **outline
  card** with `Data.reply_id` set to the text. Once.
- Radar: one **radar card** for all active warnings with a polygon, with no
  `reply_id`. Every `--radar-every` seconds, and at once when a warning
  starts, changes or ends. Each one replaces the last.
- Update: no text. Its new outline card replies to the original warning's
  text, so it replaces the old outline. NWS updates warnings often during a
  storm, and a text for each floods every phone on the channel. An update to
  a warning the relay never announced is sent as a new warning.
- Cancellation: a short "CANCELLED" text, then an empty outline card as a
  reply to the warning's text, which clears its outline; the radar card that
  follows leaves that warning out.
- Expiry: an empty outline card as a reply to the warning's text, which
  clears its outline; then nothing more for that warning. If the relay was
  stopped when the warning expired, this is sent after it starts again.
- No warning left: one empty radar card, which clears the map; then nothing.
- Radar stale or unavailable: texts and outlines still go out, no radar card.

**Cards only** (`"texts": false` in the config file), for a channel where
only the map is wanted: no texts and no outline cards. The radar card
carries every warning's outline over the radar, so each card is the whole
picture, and updates and cancellations show in the next one. Without fresh
radar, a change in warnings still sends a card with the outlines alone.
Clients that do not draw `PacketMedia` show nothing.

Both cards are `PacketMedia` with `im4_area` set, so clients draw them over
their own map. Clients should keep one radar card per sending node, the
newest, drawn under the outlines; and each outline with the warning text it
replies to, replacing it with a later outline card that replies to the same
text. An outline card with no figures (about 22 bytes) means the warning has
ended: remove its outline. Sending radar once for all warnings keeps it from being drawn
twice where warning areas overlap, and costs less airtime.

**Outline card**: the warning polygon alone, as an im4 vector path in NWS
colours, on a square area around it with a margin, at least 0.45° of
longitude wide. The grid is 128 × 128 cells, or coarser if the packet would
not fit; a typical outline is 35–50 bytes.

Packet size: the firmware refuses a packet whose encoded `Data` and 16-byte
header exceed the 255-byte LoRa frame. On a channel with AEAD encryption the
tag takes 12 bytes. On a channel without it, the firmware signs broadcasts
unless the node's packet signature policy is Compatible; the signature takes
66 bytes, and a packet too big to sign goes out unsigned, which nodes in
Strict mode drop. So `PacketMedia` can be at most:

| `--security` | Card | Card as a reply | Text |
| --- | --- | --- | --- |
| `any` (signed) | 166 | 161 | 166 |
| `aead` | 220 | 215 | 200 |
| `plain` | 232 | 227 | 200 |

Texts are kept to 200 bytes in any case. A card that does not fit is made
smaller, as described above.

**Radar card**: a raster layer over a square area around every warning
polygon. Radar comes from the Iowa Environmental Mesonet's US NEXRAD base
reflectivity composite, whose colours convert back to exact dBZ. Each cell
samples 4 × 4 pixels and keeps the 4th strongest, so storm cores keep their
strength and lone bright speckles (clutter) drop out. dBZ map to the usual
radar colours at 20, 30, 40, 45, 50 and 60. The canvas is 48 × 48 cells, or
40 or 32 when the packet would not fit; when even 32 does not fit, light rain
(under 30 dBZ) is left out, then everything under 45 dBZ, down to 16 cells.
A colour always means the same reflectivity. A picture with no echo is still
sent, to replace the last one.

## WeatherAndAlerts (draft)

`--protocol alerts` sends the draft `WeatherAndAlerts` message of
[meshtastic/protobufs#1245](https://github.com/meshtastic/protobufs/pull/1245)
on its draft portnum, 14 (`WEATHER_AND_ALERTS_APP`). Until that is merged,
no released firmware or app knows the port: use it only to test clients
built against the draft.

- Each new warning, update and cancellation is a `PublicAlert`: CAP status,
  SAME event code, severity, urgency and certainty, issue and expiry time,
  the polygon at 0.01 degree, SAME county codes and an area description when
  they fit, and the issuer as `NWS` and the office. A TEST warning has status
  `TEST`.
- Hazards from NWS's tags: the strongest wind gust (km/h) and largest hail
  (mm), how a tornado is known (possible, radar indicated, observed), and
  the highest damage threat. No headline: clients build it from the fields.
- `text`: the leading sentences of the NWS instructions, up to 160 bytes
  ("Move to higher ground now!"). When the alert does not fit, the county
  codes go first if there is a polygon (it already gives the area), then the
  area description; only then does the text lose sentences, and last it is
  dropped. Real tornado warnings showed why: the instructions ("TAKE COVER
  NOW!") matter most when the alert is most urgent.
- `alert_id` is derived from the NWS VTEC event (`id_source` `NWS_VTEC`), so
  every relay of a warning sends the same id; `revision` is the CAP sent
  time. Alerts without VTEC get an id from the first message the relay saw.
- No outline cards: the alert carries its polygon. Radar is a `MapLayer`
  with the alert ids it covers, stale after three radar periods; when no
  warning is left, an empty layer clears it.
- Texts, when on, go out only for a new warning and a cancellation, and the
  alert gives the text's packet id in `text_id`. Updates send no text.
- Alerts that fail to send are retried in order, also after a restart.
- Requests for radar (`MapLayerRequest`) are not answered yet.

## Limits

- Only official NWS products are relayed; nothing is invented or changed,
  apart from `--test-alert-at`. Warnings without a polygon get text only.
- US radar only; a polygon split in several parts uses its largest part.
- No base map is sent: clients draw the cards over their own map tiles.
- Warnings far apart share one radar card, so its cells get coarser.
- Not tested with a radio or a receiving client yet.

## Layout

- `wxrelay.mjs`: command line and polling loop
- `src/nws.mjs`: NWS alerts; `src/radar.mjs`: radar; `src/card.mjs`: the
  im4 card; `src/packet.mjs`: `PacketMedia` encoding; `src/alerts.mjs`:
  `WeatherAndAlerts` encoding and alert ids; `src/relay.mjs`: what to send
  when; `src/senders.mjs` and `send.py`: dry run and Meshtastic
- `src/im4.mjs`: loads the im4 JavaScript build from `build/im4.js`
- `deploy/`: Raspberry Pi setup script, systemd unit, example configuration
- `fakes/`: a stand-in for `send.py` used by the tests
- `samples/2026-12-22-lawton/`: what the relay sent during a real storm
  (Severe Thunderstorm Warnings, NWS Norman, 00:39–01:15Z), recorded with
  `--dry-run`, as test input for clients: texts, outline and radar cards
  (`PacketMedia` bytes), and `log.jsonl` with each card's kind, area and
  `reply_id`. `cards-only/` has a radar card carrying an outline, and a
  generated empty card that clears the map. Recorded just before updates
  stopped sending texts and before the AEAD size limit, so some radar cards
  are up to 230 bytes.
- `samples/2024-04-30-lawton-replay/`: the evening of April 30, 2024 in
  Lawton (17 NWS Norman warnings for Comanche County, 23:53–04:26Z: 6
  tornado, 7 severe thunderstorm, 4 flash flood) replayed through
  `--protocol alerts` in 5-minute steps: 26 alerts with updates, hazards
  and instructions, one cancellation, and 39 radar layers from historical
  radar. `source/` holds the NWS warnings and statements as archived by the
  Iowa Environmental Mesonet; `make.mjs` regenerates the packets, fetching
  the radar from IEM's archive. Every alert has status `EXERCISE`.
- `samples/alerts-test-sequence/`: what `--protocol alerts` sends through
  a scripted TEST sequence (a tornado warning, its update, a second warning,
  the first one's cancellation, then the last one expiring), with synthetic
  radar; `make.mjs` regenerates it. Every alert has status `TEST`.
- `test/`: `node --test`; `make_fixtures.py` writes `fixtures.json` from the
  generated protobuf code and Pillow, and `make_alert_fixtures.py` writes
  `alert_fixtures.json` from code generated from the draft
  `weather_and_alerts.proto`
