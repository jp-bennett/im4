// The relay: watches alerts and decides what to send.
//
// - A new warning: a text message, then the radar card as a reply to it.
// - While it is in force: the card again every radarEvery seconds.
// - An update (NWS messageType Update): treated as a new warning; the
//   alerts it replaces stop.
// - A cancellation: a short text, then nothing more for that warning.
// - On expiry: nothing more.
// - Radar older than maxRadarAge seconds, or failing to load: no card.
//   Texts still go out; a card is never made from stale data.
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
   * deps: { fetchAlerts(), radarStatus(), makeCard(alert), sender, now(), log }
   * config: { events: Set<string>, radarEvery, maxRadarAge } (seconds)
   */
  constructor(deps, config) {
    this.deps = deps;
    this.config = config;
    this.tracked = new Map(); // alert id -> { alert, textId, lastCard }
    this.seen = new Map(); // ids already handled (cancellations too) -> expiry, ms
  }

  /** State to save: plain JSON. */
  snapshot() {
    return {
      seen: [...this.seen],
      tracked: [...this.tracked.values()].map((t) => ({ alert: t.alert, textId: t.textId, lastCard: t.lastCard?.getTime() ?? null })),
    };
  }

  /** Restores a snapshot, dropping warnings that expired meanwhile. */
  restore(state, now = this.deps.now()) {
    this.seen = new Map(state?.seen ?? []);
    this.tracked = new Map();
    for (const t of state?.tracked ?? []) {
      if (new Date(t.alert.expires) <= now) continue;
      this.tracked.set(t.alert.id, { alert: t.alert, textId: t.textId, lastCard: t.lastCard === null ? null : new Date(t.lastCard) });
    }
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
        textId = await sender.sendText(cancel ? cancelText(alert) : warningText(alert));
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
      this.tracked.set(alert.id, { alert, textId, lastCard: null });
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

    const due = [...this.tracked.values()].filter(
      (t) => t.alert.polygon && (t.lastCard === null || (now - t.lastCard) / 1000 >= this.config.radarEvery),
    );
    if (!due.length) return;
    let status;
    try {
      status = await this.deps.radarStatus();
    } catch (e) {
      log(`radar unavailable, no cards: ${e.message}`);
      return;
    }
    const age = (now - status.generated) / 1000;
    if (age > this.config.maxRadarAge) {
      log(`radar is ${Math.round(age)} s old, no cards`);
      return;
    }
    for (const t of due) {
      try {
        const card = await this.deps.makeCard(t.alert, status);
        await sender.sendMedia(card.media, t.textId, card);
        t.lastCard = now;
        log(`card: ${card.cells}x${card.cells}${card.detail && card.detail !== 'full' ? ` (${card.detail})` : ''}, im4 ${card.bytes.length} B, PacketMedia ${card.media.length} B, radar ${Math.round(age)} s old`);
      } catch (e) {
        log(`card failed for ${t.alert.id}: ${e.message}`);
      }
    }
  }
}
