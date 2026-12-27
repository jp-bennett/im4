// The relay: watches alerts and decides what to send.
//
// - A new warning: a text message, then the radar card as a reply to it.
// - While it is in force: the card again every radarEvery seconds.
// - An update (NWS messageType Update): treated as a new warning; the
//   alerts it replaces stop.
// - A cancellation: a short text, then nothing more for that warning.
// - On expiry: nothing more, but see outlines below.
// - Each warning with a polygon: its text, then an outline card (the
//   polygon alone) as a reply to the text, once.
// - An update to a warning already announced sends no text: its outline
//   card replies to the original text, so it replaces the old outline. NWS
//   updates warnings often during a storm; a text for each would flood
//   every phone on the channel.
// - When a warning with an outline card expires or is cancelled: an empty
//   outline card as a reply to its text, so it replaces the outline and the
//   client's map clears. Kept across restarts until sent.
// - One radar card for all active warnings with polygons, standing alone:
//   every radarEvery seconds, and at once when the set of warnings changes.
//   Each replaces the last, so radar is never drawn twice over one place.
//   When the last warning ends, an empty card clears the map.
// - Radar older than maxRadarAge seconds, or failing to load: no radar card.
//   Texts and outlines still go out; a card is never made from stale data.
// - texts: false sends no texts and no outline cards; the radar card carries
//   the outlines instead, so each card is the whole picture. Without fresh
//   radar it carries the outlines alone.
// - A send that fails is logged and tried again at the next check: a warning
//   counts as announced only once its text has gone out.
// - snapshot() and restore() carry this state across restarts, so a restart
//   does not announce the same warnings again.

import { alertIdOf } from './alerts.mjs';

export const TEXT_LIMIT = 200; // bytes of UTF-8, at most; less on a signed channel (see textLimit)

export function truncateUtf8(text, limit = TEXT_LIMIT) {
  if (Buffer.byteLength(text) <= limit) return text;
  let out = [...text]; // whole code points
  while (out.length && Buffer.byteLength(out.join('') + '…') > limit) out.pop();
  return out.join('') + '…';
}

const ATTRIBUTION = '. NWS via mesh relay, unofficial.';

// The attribution always survives: a long area list is shortened instead.
function withAttribution(text, limit) {
  return truncateUtf8(text, limit - Buffer.byteLength(ATTRIBUTION)) + ATTRIBUTION;
}

export function warningText(alert, limit = TEXT_LIMIT) {
  const prefix = alert.test && !/^TEST/.test(alert.headline ?? '') ? 'TEST ' : '';
  // NWS headlines name the office, not the area, so the area is added.
  const area = alert.areaDesc ? ` for ${alert.areaDesc}` : '';
  const body = alert.headline ? `${alert.headline}${area}` : `${alert.event}${area} until ${alert.expires}`;
  return withAttribution(`${prefix}${body}`, limit);
}

export function cancelText(alert, limit = TEXT_LIMIT) {
  return withAttribution(`${alert.test ? 'TEST ' : ''}CANCELLED: ${alert.event} for ${alert.areaDesc}`, limit);
}

export class Relay {
  /**
   * deps: { fetchAlerts(), radarStatus(), makeOutline(alert),
   *   makeRadar(alerts, status, options), makeAlert(alert, options), sender, now(), log }
   * config: { events: Set<string>, radarEvery, maxRadarAge, texts, textLimit, protocol } (seconds)
   *
   * protocol 'media' (the default) sends outline and radar cards as
   * PacketMedia. 'alerts' sends WeatherAndAlerts (draft, protobufs PR #1245):
   * a PublicAlert for each new alert, update and cancellation, carrying its
   * polygon, and radar as a MapLayer; no outline cards. Texts, when on, go
   * out only for new alerts and cancellations, linked by text_id.
   */
  constructor(deps, config) {
    this.deps = deps;
    this.config = config;
    this.tracked = new Map(); // alert id -> { alert, textId, outlineSent, alertId, idSource, issued }
    this.outbox = []; // alerts protocol: { alert, alertId, idSource, issued, cancelled, textId } still to send
    this.clearing = []; // { alert, textId }: outlines still to be cleared
    this.seen = new Map(); // ids already handled (cancellations too) -> expiry, ms
    this.radar = { last: null, key: null, area: null }; // last radar card: Date (null: no radar in it), warning ids, area
  }

  get alerts() {
    return this.config.protocol === 'alerts';
  }

  /** State to save: plain JSON. */
  snapshot() {
    return {
      seen: [...this.seen],
      tracked: [...this.tracked.values()].map((t) => ({
        alert: t.alert, textId: t.textId, outlineSent: t.outlineSent, alertId: t.alertId, idSource: t.idSource, issued: t.issued,
      })),
      clearing: this.clearing,
      outbox: this.outbox,
      radar: { last: this.radar.last?.getTime() ?? null, key: this.radar.key, area: this.radar.area },
    };
  }

  /** Restores a snapshot, dropping warnings that expired meanwhile. */
  restore(state, now = this.deps.now()) {
    this.seen = new Map(state?.seen ?? []);
    this.tracked = new Map();
    this.clearing = [...(state?.clearing ?? [])];
    this.outbox = [...(state?.outbox ?? [])];
    for (const t of state?.tracked ?? []) {
      // Older state files have lastCard instead: a card then carried the outline.
      const outlineSent = t.outlineSent ?? (t.lastCard !== null && t.lastCard !== undefined);
      if (new Date(t.alert.expires) <= now) {
        this.#clearOutline({ alert: t.alert, textId: t.textId, outlineSent });
        continue;
      }
      this.tracked.set(t.alert.id, { alert: t.alert, textId: t.textId, outlineSent, alertId: t.alertId, idSource: t.idSource, issued: t.issued });
    }
    const last = state?.radar?.last ?? null;
    this.radar = { last: last === null ? null : new Date(last), key: state?.radar?.key ?? null, area: state?.radar?.area ?? null };
  }

  // An outline that went out as a reply to a text is cleared the same way.
  #clearOutline(t) {
    if (t.outlineSent && t.textId !== undefined && t.textId !== null) this.clearing.push({ alert: t.alert, textId: t.textId });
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
      // The warning this one updates, if it was announced.
      const updated = alert.messageType === 'Update' ? alert.references.map((r) => this.tracked.get(r)).find(Boolean) : undefined;
      let textId;
      try {
        if (updated) textId = updated.textId;
        else if (this.config.texts !== false) {
          const limit = this.config.textLimit ?? TEXT_LIMIT;
          textId = await sender.sendText(cancel ? cancelText(alert, limit) : warningText(alert, limit));
        }
      } catch (e) {
        log(`text not sent, will retry: ${alert.event} (${alert.id}): ${e.message}`);
        continue;
      }
      this.seen.set(alert.id, expires);
      // The alert's id, kept across its updates and cancellation.
      const earlier = updated ?? alert.references.map((r) => this.tracked.get(r)).find(Boolean);
      const ids = earlier?.alertId !== undefined
        ? { alertId: earlier.alertId, idSource: earlier.idSource, issued: earlier.issued }
        : { ...alertIdOf(alert), issued: Math.floor(new Date(alert.sent).getTime() / 1000) };
      if (this.alerts) this.outbox.push({ alert, ...ids, cancelled: cancel, textId: updated ? undefined : textId });
      for (const ref of alert.references) {
        if (cancel && this.tracked.has(ref)) this.#clearOutline(this.tracked.get(ref));
        this.tracked.delete(ref);
      }
      if (cancel) {
        log(`cancelled: ${alert.event} (${alert.id})`);
        continue;
      }
      log(`${updated ? 'updated, no text' : alert.messageType === 'Update' ? 'updated' : 'new'}: ${alert.event} until ${alert.expires} (${alert.id})`);
      this.tracked.set(alert.id, { alert, textId, outlineSent: false, ...ids });
    }

    // Forget handled ids a day after their alerts expired.
    for (const [id, expires] of this.seen) {
      if (expires < now.getTime() - 24 * 3600 * 1000) this.seen.delete(id);
    }

    for (const [id, t] of this.tracked) {
      if (new Date(t.alert.expires) <= now) {
        log(`expired: ${t.alert.event} (${id})`);
        this.#clearOutline(t);
        this.tracked.delete(id);
      }
    }

    // Alerts protocol: each new alert, update and cancellation, in order.
    while (this.outbox.length) {
      const m = this.outbox[0];
      try {
        const card = await this.deps.makeAlert(m.alert, m);
        await sender.sendMedia(card.media, undefined, card);
        this.outbox.shift();
        log(`alert: ${m.cancelled ? 'cancelled' : 'revision'} ${card.fields.revision} of 0x${(m.alertId >>> 0).toString(16).padStart(8, '0')}, ${card.media.length} B (${m.alert.id})`);
      } catch (e) {
        log(`alert not sent, will retry: ${m.alert.id}: ${e.message}`);
        break;
      }
    }

    // Outlines: once each, as a reply to the warning's text. Alerts carry
    // their own polygons in the alerts protocol, so no outline cards there.
    const cardsOnly = this.config.texts === false;
    const mapped = [...this.tracked.values()].filter((t) => t.alert.polygon);
    for (const t of mapped) {
      if (t.outlineSent || cardsOnly || this.alerts) continue;
      try {
        const card = await this.deps.makeOutline(t.alert);
        await sender.sendMedia(card.media, t.textId, card);
        t.outlineSent = true;
        log(`outline: ${card.cells}x${card.cells}, im4 ${card.bytes.length} B, PacketMedia ${card.media.length} B (${t.alert.id})`);
      } catch (e) {
        log(`outline failed for ${t.alert.id}, will retry: ${e.message}`);
      }
    }

    // Outlines of warnings that ended: an empty card replaces each.
    for (const c of [...this.clearing]) {
      try {
        const card = await this.deps.makeOutline(c.alert, { cleared: true });
        await sender.sendMedia(card.media, c.textId, card);
        this.clearing.splice(this.clearing.indexOf(c), 1);
        log(`outline: cleared (${c.alert.id})`);
      } catch (e) {
        log(`outline clear failed for ${c.alert.id}, will retry: ${e.message}`);
      }
    }

    // Radar: one card for every warning on the map.
    if (!mapped.length) {
      if (this.radar.key !== null && this.radar.area) {
        try {
          const card = await this.deps.makeRadar([], null, { area: this.radar.area });
          await sender.sendMedia(card.media, undefined, card);
          log('radar: cleared, no warning left');
        } catch (e) {
          log(`radar clear failed, will retry: ${e.message}`);
          return;
        }
      }
      this.radar = { last: null, key: null, area: null };
      return;
    }
    const key = mapped.map((t) => t.alert.id).sort().join(' ');
    const changed = key !== this.radar.key;
    const due = changed || this.radar.last === null || (now - this.radar.last) / 1000 >= this.config.radarEvery;
    if (!due) return;
    let status = null;
    try {
      status = await this.deps.radarStatus();
      const age = (now - status.generated) / 1000;
      if (age > this.config.maxRadarAge) {
        log(`radar is ${Math.round(age)} s old, no radar`);
        status = null;
      }
    } catch (e) {
      log(`radar unavailable, no radar: ${e.message}`);
    }
    // Without radar, cards-only mode still owes clients the new outlines;
    // in the alerts protocol the alerts carry them.
    const outlines = cardsOnly && !this.alerts;
    if (!status && !(outlines && changed)) return;
    try {
      const card = await this.deps.makeRadar(mapped.map((t) => t.alert), status, { outlines, alertIds: mapped.map((t) => t.alertId) });
      await sender.sendMedia(card.media, undefined, card);
      this.radar = { last: status ? now : null, key, area: card.area };
      const what = [status ? 'radar' : 'no radar', cardsOnly ? `${mapped.length} outline(s)` : `over ${mapped.length} warning(s)`].join(', ');
      log(`radar card: ${card.cells}x${card.cells}${card.detail && card.detail !== 'full' ? ` (${card.detail})` : ''}, ${what}, im4 ${card.bytes.length} B, ${this.alerts ? 'MapLayer' : 'PacketMedia'} ${card.media.length} B${status ? `, radar ${Math.round((now - status.generated) / 1000)} s old` : ''}`);
    } catch (e) {
      log(`radar card failed, will retry: ${e.message}`);
    }
  }
}
