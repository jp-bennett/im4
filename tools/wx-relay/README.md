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
| `--config FILE` | | Read these settings from a JSON file (`zones`, `events`, `port`, `host`, `channel`, `python`, `userAgent`, `state`, `poll`, `radarEvery`, `maxRadarAge`, `dryRun`, `testAlertAt`); options on the command line win |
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

- New warning: the NWS headline as text (at most 200 bytes, ending
  "NWS via mesh relay, unofficial."), then the radar card with
  `Data.reply_id` set to the text.
- In force: the card again every `--radar-every` seconds.
- Update: as a new warning; the warning it replaces stops.
- Cancellation: a short "CANCELLED" text; nothing more for that warning.
- Expiry: nothing more.
- Radar stale or unavailable: the text still goes out, no card.

The card is a square area around the warning outline with a margin, at
least 0.45° of longitude wide. Radar comes from the Iowa Environmental
Mesonet's US NEXRAD base reflectivity composite, whose colours convert back
to exact dBZ. Each card cell samples 4 × 4 pixels and keeps the 4th
strongest, so storm cores keep their strength and lone bright speckles
(clutter) drop out. dBZ map to the usual radar colours at 20, 30, 40, 45, 50
and 60. The canvas is 48 × 48 cells, or 40 or 32 when the packet would not
fit 233 bytes. The outline is the warning polygon, in NWS colours.

## Limits

- Only official NWS products are relayed; nothing is invented or changed,
  apart from `--test-alert-at`. Warnings without a polygon get text only.
- US radar only; a polygon split in several parts uses its largest part.
- No base map is sent: clients draw the card over their own map tiles, or on
  its own.
- Not tested with a radio or a receiving client yet.

## Layout

- `wxrelay.mjs`: command line and polling loop
- `src/nws.mjs`: NWS alerts; `src/radar.mjs`: radar; `src/card.mjs`: the
  im4 card; `src/packet.mjs`: `PacketMedia` encoding; `src/relay.mjs`: what
  to send when; `src/senders.mjs` and `send.py`: dry run and Meshtastic
- `src/im4.mjs`: loads the im4 JavaScript build from `build/im4.js`
- `deploy/`: Raspberry Pi setup script, systemd unit, example configuration
- `fakes/`: a stand-in for `send.py` used by the tests
- `samples/2026-12-22-lawton/`: what the relay sent during a real storm
  (Severe Thunderstorm and Tornado Warnings, NWS Norman), recorded with
  `--dry-run`: texts, `PacketMedia` bytes and `log.jsonl` with each card's
  area. Test input for clients. Recorded before texts named the area.
- `test/`: `node --test`; `make_fixtures.py` writes `fixtures.json` from the
  generated protobuf code and Pillow
