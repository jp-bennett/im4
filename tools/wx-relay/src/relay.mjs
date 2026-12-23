// The relay: watches alerts and decides what to send.
//
// - A new warning: a text message, then the radar card as a reply to it.
// - While it is in force: the card again every radarEvery seconds.
// - An update (NWS messageType Update): treated as a new warning; the
//   alerts it replaces stop.
// - A cancellation: a short text, then nothing more for that warning.
// - On expiry: nothing more.
// - Each warning with a polygon: its text, then an outline card (the
//   polygon alone) as a reply to the text, once.
// - One radar card for all active warnings with polygons, standing alone:
//   every radarEvery seconds, and at once when the set of warnings changes.
//   Each replaces the last, so radar is never drawn twice over one place.
// - Radar older than maxRadarAge seconds, or failing to load: no radar card.
//   Texts and outlines still go out; a card is never made from stale data.
// - A send that fails is logged and tried again at the next check: a warning
//   counts as announced only once its text has gone out.
// - snapshot() and restore() carry this state across restarts, so a restart
//   does not announce the same warnings again.

export const TEXT_LIMIT = 200; // bytes of UTF-8, within Data.payload

export function truncateUtf8(text, limit = TEXT_LIMIT) {
  if (Buffer.byteLength(text) <= limit) return text;
  let out = [...text]; // whole code points
  while (out.length && Buffer.byteLength(out.join('') + '…') > limit) out.pop();
  return out.join('') + '…';
}

const ATTRIBUTION = '. NWS via mesh relay, unofficial.';

// The attribution always survives: a long area list is shortened instead.
function withAttribution(text) {
  return truncateUtf8(text, TEXT_LIMIT - Buffer.byteLength(ATTRIBUTION)) + ATTRIBUTION;
}

export function warningText(alert) {
  const prefix = alert.test && !/^TEST/.test(alert.headline ?? '') ? 'TEST ' : '';
  // NWS headlines name the office, not the area, so the area is added.
  const area = alert.areaDesc ? ` for ${alert.areaDesc}` : '';
  const body = alert.headline ? `${alert.headline}${area}` : `${alert.event}${area} until ${alert.expires}`;
  return withAttribution(`${prefix}${body}`);
}

export function cancelText(alert) {
  return withAttribution(`${alert.test ? 'TEST ' : ''}CANCELLED: ${alert.event} for ${alert.areaDesc}`);
}

export class Relay {
  /**
   * deps: { fetchAlerts(), radarStatus(), makeOutline(alert),
   *   makeRadar(alerts, status), sender, now(), log }
   * config: { events: Set<string>, radarEvery, maxRadarAge } (seconds)
   */
  constructor(deps, config) {
    this.deps = deps;
    this.config = config;
    this.tracked = new Map(); // alert id -> { alert, textId, outlineSent }
    this.seen = new Map(); // ids already handled (cancellations too) -> expiry, ms
    this.radar = { last: null, key: null }; // last radar card: Date, warning ids it covered
  }

  /** State to save: plain JSON. */
  snapshot() {
    return {
      seen: [...this.seen],
      tracked: [...this.tracked.values()].map((t) => ({ alert: t.alert, textId: t.textId, outlineSent: t.outlineSent })),
      radar: { last: this.radar.last?.getTime() ?? null, key: this.radar.key },
    };
  }

  /** Restores a snapshot, dropping warnings that expired meanwhile. */
  restore(state, now = this.deps.now()) {
    this.seen = new Map(state?.seen ?? []);
    this.tracked = new Map();
    for (const t of state?.tracked ?? []) {
      if (new Date(t.alert.expires) <= now) continue;
      // Older state files have lastCard instead: a card then carried the outline.
      const outlineSent = t.outlineSent ?? (t.lastCard !== null && t.lastCard !== undefined);
      this.tracked.set(t.alert.id, { alert: t.alert, textId: t.textId, outlineSent });
    }
    const last = state?.radar?.last ?? null;
    this.radar = { last: last === null ? null : new Date(last), key: state?.radar?.key ?? null };
  }

  async tick(extraAlerts = []) {
    const { log, sender } = this.deps;
    const now = this.deps.now();
    let alerts;
    try {
      alerts = [...(await this.deps.fetchAlerts()), ...extraAlerts];
    } catch (e) {
      log(`alerts unavailable: ${e.message}`);
      alerts = [...extraAlerts];
    }
    alerts = alerts.filter((a) => this.config.events.has(a.event));

    for (const alert of alerts) {
      if (this.seen.has(alert.id)) continue;
      const expires = new Date(alert.expires).getTime() || now.getTime();
      if (alert.messageType !== 'Cancel' && expires <= now.getTime()) {
        this.seen.set(alert.id, expires);
        continue;
      }
      const cancel = alert.messageType === 'Cancel';
      let textId;
      try {
        if (this.config.texts !== false) textId = await sender.sendText(cancel ? cancelText(alert) : warningText(alert));
      } catch (e) {
        log(`text not sent, will retry: ${alert.event} (${alert.id}): ${e.message}`);
        continue;
      }
      this.seen.set(alert.id, expires);
      for (const ref of alert.references) this.tracked.delete(ref);
      if (cancel) {
        log(`cancelled: ${alert.event} (${alert.id})`);
        continue;
      }
      log(`${alert.messageType === 'Update' ? 'updated' : 'new'}: ${alert.event} until ${alert.expires} (${alert.id})`);
      this.tracked.set(alert.id, { alert, textId, outlineSent: false });
    }

    // Forget handled ids a day after their alerts expired.
    for (const [id, expires] of this.seen) {
      if (expires < now.getTime() - 24 * 3600 * 1000) this.seen.delete(id);
    }

    for (const [id, t] of this.tracked) {
      if (new Date(t.alert.expires) <= now) {
        log(`expired: ${t.alert.event} (${id})`);
        this.tracked.delete(id);
      }
    }

    // Outlines: once each, as a reply to the warning's text.
    const mapped = [...this.tracked.values()].filter((t) => t.alert.polygon);
    for (const t of mapped) {
      if (t.outlineSent) continue;
      try {
        const card = await this.deps.makeOutline(t.alert);
        await sender.sendMedia(card.media, t.textId, card);
        t.outlineSent = true;
        log(`outline: ${card.cells}x${card.cells}, im4 ${card.bytes.length} B, PacketMedia ${card.media.length} B (${t.alert.id})`);
      } catch (e) {
        log(`outline failed for ${t.alert.id}, will retry: ${e.message}`);
      }
    }

    // Radar: one card for every warning on the map.
    if (!mapped.length) {
      this.radar = { last: null, key: null };
      return;
    }
    const key = mapped.map((t) => t.alert.id).sort().join(' ');
    const due = this.radar.last === null || key !== this.radar.key ||
      (now - this.radar.last) / 1000 >= this.config.radarEvery;
    if (!due) return;
    let status;
    try {
      status = await this.deps.radarStatus();
    } catch (e) {
      log(`radar unavailable, no radar card: ${e.message}`);
      return;
    }
    const age = (now - status.generated) / 1000;
    if (age > this.config.maxRadarAge) {
      log(`radar is ${Math.round(age)} s old, no radar card`);
      return;
    }
    try {
      const card = await this.deps.makeRadar(mapped.map((t) => t.alert), status);
      await sender.sendMedia(card.media, undefined, card);
      this.radar = { last: now, key };
      log(`radar: ${card.cells}x${card.cells}${card.detail && card.detail !== 'full' ? ` (${card.detail})` : ''} over ${mapped.length} warning(s), im4 ${card.bytes.length} B, PacketMedia ${card.media.length} B, radar ${Math.round(age)} s old`);
    } catch (e) {
      log(`radar card failed, will retry: ${e.message}`);
    }
  }
}
