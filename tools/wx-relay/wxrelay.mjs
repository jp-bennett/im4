#!/usr/bin/env node
// wx-relay: relays NWS storm warnings for chosen counties over Meshtastic as a
// text message plus an im4 radar card pinned to the map (PacketMedia on
// portnum 80). A prototype: see README.md.
import { parseArgs } from 'node:util';
import { readFileSync, writeFileSync, renameSync, mkdirSync, existsSync } from 'node:fs';
import { dirname } from 'node:path';
import { fetchAlerts, testAlert } from './src/nws.mjs';
import { radarStatus, fetchReflectivity } from './src/radar.mjs';
import { chooseArea, buildOutlineCard, buildClearedOutlineCard, buildRadarCard } from './src/card.mjs';
import { Relay, TEXT_LIMIT } from './src/relay.mjs';
import { DryRunSender, MeshtasticSender } from './src/senders.mjs';
import { Im4 } from './src/im4.mjs';
import { payloadLimit, SECURITY } from './src/packet.mjs';
import { ALERTS_PORTNUM, encodeMapLayer, publicAlertFor } from './src/alerts.mjs';

const DEFAULT_EVENTS = ['Tornado Warning', 'Severe Thunderstorm Warning', 'Flash Flood Warning'];
const DEFAULT_USER_AGENT = 'wx-relay prototype';

const { values: cli } = parseArgs({
  options: {
    config: { type: 'string' },
    zone: { type: 'string', multiple: true },
    events: { type: 'string' },
    poll: { type: 'string' },
    'radar-every': { type: 'string' },
    'max-radar-age': { type: 'string' },
    'dry-run': { type: 'string' },
    port: { type: 'string' },
    host: { type: 'string' },
    channel: { type: 'string' },
    python: { type: 'string' },
    'user-agent': { type: 'string' },
    state: { type: 'string' },
    'test-alert-at': { type: 'string' },
    once: { type: 'boolean' },
    security: { type: 'string' },
    protocol: { type: 'string' },
    'no-aead': { type: 'boolean' }, // older name for --security plain
  },
});

// Settings: the command line, then the --config file, then defaults.
const file = cli.config ? JSON.parse(readFileSync(cli.config, 'utf8')) : {};
const list = (v) => (Array.isArray(v) ? v : String(v).split(',')).map((e) => e.trim()).filter(Boolean);
const o = {
  zones: cli.zone ?? file.zones ?? [],
  events: list(cli.events ?? file.events ?? DEFAULT_EVENTS),
  poll: Number(cli.poll ?? file.poll ?? 60),
  radarEvery: Number(cli['radar-every'] ?? file.radarEvery ?? 600),
  maxRadarAge: Number(cli['max-radar-age'] ?? file.maxRadarAge ?? 600),
  dryRun: cli['dry-run'] ?? file.dryRun,
  port: cli.port ?? file.port,
  host: cli.host ?? file.host,
  channel: Number(cli.channel ?? file.channel ?? 0),
  python: cli.python ?? file.python ?? 'python3',
  userAgent: cli['user-agent'] ?? file.userAgent ?? DEFAULT_USER_AGENT,
  state: cli.state ?? file.state,
  testAlertAt: cli['test-alert-at'] ?? file.testAlertAt,
  texts: file.texts ?? true, // false: cards only, no text messages
  // media: PacketMedia cards (port 80). alerts: WeatherAndAlerts (port 14), a draft.
  protocol: cli.protocol ?? file.protocol ?? 'media',
  // Packets fit any channel, signed ones too, unless told what the channel is.
  security: cli.security ?? (cli['no-aead'] ? 'plain' : undefined) ?? file.security ?? (file.aead === false ? 'plain' : 'any'),
  once: cli.once ?? false,
};

if (!['media', 'alerts'].includes(o.protocol)) {
  console.error('--protocol must be media or alerts');
  process.exit(2);
}
if (!SECURITY.includes(o.security)) {
  console.error(`--security must be one of ${SECURITY.join(', ')}`);
  process.exit(2);
}
if (!o.zones.length && !o.testAlertAt) {
  console.error('usage: wxrelay.mjs --zone OKC031 [--zone ...] (--dry-run DIR | --port DEV | --host HOST) [options], or --config FILE');
  process.exit(2);
}
if (!o.dryRun && !o.port && !o.host) {
  console.error('choose --dry-run DIR, --port DEV or --host HOST');
  process.exit(2);
}

const log = (m) => console.log(`${new Date().toISOString()} ${m}`);
if (o.userAgent === DEFAULT_USER_AGENT) {
  log('note: NWS asks for a User-Agent naming the app and a contact; set userAgent');
}
const sender = o.dryRun
  ? new DryRunSender(o.dryRun, Im4)
  : new MeshtasticSender({ python: o.python, port: o.port, host: o.host, channel: o.channel, log });

const testAlerts = o.testAlertAt ? [testAlert(...o.testAlertAt.split(',').map(Number), new Date())] : [];

// Radar as a WeatherAndAlerts MapLayer, for the alerts protocol: stale after
// three radar periods, listing the alerts it covers.
function mapLayer(status, alertIds) {
  return (im4, area, limit) => {
    const media = encodeMapLayer({
      observed: Math.floor(status.generated.getTime() / 1000), staleAfter: 3 * o.radarEvery,
      alertIds, area, im4, source: 'NEXRAD',
    });
    if (media.length > limit) throw new Error(`MapLayer is ${media.length} bytes, over ${limit}`);
    return { media, portnum: ALERTS_PORTNUM };
  };
}

const relay = new Relay(
  {
    fetchAlerts: () => (o.zones.length ? fetchAlerts({ zones: o.zones, userAgent: o.userAgent }) : Promise.resolve([])),
    radarStatus: () => radarStatus({ userAgent: o.userAgent }),
    makeOutline: (alert, { cleared = false } = {}) =>
      (cleared ? buildClearedOutlineCard : buildOutlineCard)({ Im4, alert, area: chooseArea(alert.polygon), security: o.security }),
    makeAlert: (alert, m) => {
      const { bytes, fields } = publicAlertFor(alert, { ...m, limit: payloadLimit({ security: o.security }) });
      return { kind: 'alert', media: bytes, portnum: ALERTS_PORTNUM, fields, alertId: m.alertId };
    },
    makeRadar: (alerts, status, { outlines = false, area, alertIds = [] } = {}) => {
      if (o.protocol === 'alerts' && !alerts.length) {
        // No warning left: an empty layer clears clients' radar.
        const e7 = { northI: Math.round(area.north * 1e7), westI: Math.round(area.west * 1e7), eastI: Math.round(area.east * 1e7) };
        return { kind: 'radar', media: encodeMapLayer({ observed: Math.floor(Date.now() / 1000), area: e7 }), portnum: ALERTS_PORTNUM, area, cells: 0, bytes: new Uint8Array() };
      }
      return buildRadarCard({
        Im4,
        security: o.security,
        wrap: o.protocol === 'alerts' ? mapLayer(status, alertIds) : undefined,
        // A smaller margin than an outline's: the area already spans every warning.
        area: area ?? chooseArea(alerts.flatMap((a) => a.polygon), { margin: 0.15 }),
        outlines: outlines ? alerts : [],
        radarFor: status ? (edges, cells) => fetchReflectivity({ edges, cells, status, userAgent: o.userAgent }) : null,
      });
    },
    sender,
    now: () => new Date(),
    log,
  },
  {
    events: new Set([...o.events, ...(testAlerts.length ? ['Severe Thunderstorm Warning'] : [])]),
    radarEvery: o.radarEvery,
    maxRadarAge: o.maxRadarAge,
    texts: o.texts,
    protocol: o.protocol,
    textLimit: Math.min(TEXT_LIMIT, payloadLimit({ security: o.security })),
  },
);

// State survives restarts, so a restart does not announce warnings again.
if (o.state && existsSync(o.state)) {
  try {
    relay.restore(JSON.parse(readFileSync(o.state, 'utf8')));
    log(`restored ${relay.tracked.size} active warning(s) from ${o.state}`);
  } catch (e) {
    log(`state file unreadable, starting fresh: ${e.message}`);
  }
}
function saveState() {
  if (!o.state) return;
  try {
    mkdirSync(dirname(o.state), { recursive: true });
    writeFileSync(`${o.state}.tmp`, JSON.stringify(relay.snapshot()));
    renameSync(`${o.state}.tmp`, o.state); // atomic: never a half-written file
  } catch (e) {
    log(`state not saved: ${e.message}`);
  }
}

let stopping = false;
let wake = () => {};
for (const signal of ['SIGTERM', 'SIGINT']) {
  process.on(signal, () => {
    log(`${signal}: stopping`);
    stopping = true;
    wake();
  });
}

log(`watching ${o.zones.join(', ') || '(no zones)'} for ${o.events.join(', ')}${testAlerts.length ? ' + a TEST warning' : ''}`);
while (!stopping) {
  try {
    await relay.tick(testAlerts);
  } catch (e) {
    log(`check failed: ${e.stack ?? e.message}`);
  }
  saveState();
  if (o.once) break;
  await new Promise((r) => {
    const timer = setTimeout(r, o.poll * 1000);
    wake = () => { clearTimeout(timer); r(); };
  });
}
if (o.once && relay.tracked.size === 0) log('no active warnings');
sender.close?.();
