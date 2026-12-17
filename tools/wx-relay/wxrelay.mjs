#!/usr/bin/env node
// wx-relay: relays NWS storm warnings for chosen counties over Meshtastic as a
// text message plus an im4 radar card pinned to the map (PacketMedia on
// portnum 80). A prototype: see README.md.
import { parseArgs } from 'node:util';
import { fetchAlerts, testAlert } from './src/nws.mjs';
import { radarStatus, fetchReflectivity } from './src/radar.mjs';
import { chooseArea, buildCard } from './src/card.mjs';
import { Relay } from './src/relay.mjs';
import { DryRunSender, MeshtasticSender } from './src/senders.mjs';
import { Im4 } from './src/im4.mjs';


const { values: o } = parseArgs({
  options: {
    zone: { type: 'string', multiple: true, default: [] },
    events: { type: 'string', default: 'Tornado Warning,Severe Thunderstorm Warning,Flash Flood Warning' },
    poll: { type: 'string', default: '60' },
    'radar-every': { type: 'string', default: '600' },
    'max-radar-age': { type: 'string', default: '600' },
    'dry-run': { type: 'string' },
    port: { type: 'string' },
    host: { type: 'string' },
    channel: { type: 'string', default: '0' },
    python: { type: 'string', default: 'python3' },
    'user-agent': { type: 'string', default: 'wx-relay prototype' },
    'test-alert-at': { type: 'string' },
    once: { type: 'boolean', default: false },
  },
});

if (!o.zone.length && !o['test-alert-at']) {
  console.error('usage: wxrelay.mjs --zone OKC031 [--zone ...] (--dry-run DIR | --port DEV | --host HOST) [options]');
  process.exit(2);
}
if (!o['dry-run'] && !o.port && !o.host) {
  console.error('choose --dry-run DIR, --port DEV or --host HOST');
  process.exit(2);
}

const userAgent = o['user-agent'];
const log = (m) => console.log(`${new Date().toISOString()} ${m}`);
const sender = o['dry-run']
  ? new DryRunSender(o['dry-run'], Im4)
  : new MeshtasticSender({ python: o.python, port: o.port, host: o.host, channel: Number(o.channel) });

const testAlerts = [];
if (o['test-alert-at']) {
  const [lat, lon] = o['test-alert-at'].split(',').map(Number);
  testAlerts.push(testAlert(lat, lon, new Date()));
}

const relay = new Relay(
  {
    fetchAlerts: () => (o.zone.length ? fetchAlerts({ zones: o.zone, userAgent }) : Promise.resolve([])),
    radarStatus: () => radarStatus({ userAgent }),
    makeCard: (alert, status) =>
      buildCard({
        Im4,
        alert,
        area: chooseArea(alert.polygon),
        radarFor: (edges, cells) => fetchReflectivity({ edges, cells, status, userAgent }),
      }),
    sender,
    now: () => new Date(),
    log,
  },
  {
    events: new Set([...o.events.split(',').map((e) => e.trim()), ...(testAlerts.length ? ['Severe Thunderstorm Warning'] : [])]),
    radarEvery: Number(o['radar-every']),
    maxRadarAge: Number(o['max-radar-age']),
  },
);

log(`watching ${o.zone.join(', ') || '(no zones)'} for ${o.events}${testAlerts.length ? ' + a TEST warning' : ''}`);
for (;;) {
  await relay.tick(testAlerts);
  if (o.once) break;
  await new Promise((r) => setTimeout(r, Number(o.poll) * 1000));
}
if (relay.tracked.size === 0) log('no active warnings');
sender.close?.();
