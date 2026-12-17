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

export const TEXT_LIMIT = 200; // bytes of UTF-8, within Data.payload

export function truncateUtf8(text, limit = TEXT_LIMIT) {
  if (Buffer.byteLength(text) <= limit) return text;
  let out = [...text]; // whole code points
  while (out.length && Buffer.byteLength(out.join('') + '…') > limit) out.pop();
  return out.join('') + '…';
}

export function warningText(alert) {
  const prefix = alert.test && !/^TEST/.test(alert.headline ?? '') ? 'TEST ' : '';
  const body = alert.headline ?? `${alert.event} for ${alert.areaDesc} until ${alert.expires}`;
  return truncateUtf8(`${prefix}${body}. NWS via mesh relay, unofficial.`);
}

export function cancelText(alert) {
  return truncateUtf8(`${alert.test ? 'TEST ' : ''}CANCELLED: ${alert.event} for ${alert.areaDesc}. NWS via mesh relay, unofficial.`);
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
    this.seen = new Set(); // ids already handled (including cancellations)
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
      this.seen.add(alert.id);
      for (const ref of alert.references) this.tracked.delete(ref);
      if (alert.messageType === 'Cancel') {
        log(`cancelled: ${alert.event} (${alert.id})`);
        await sender.sendText(cancelText(alert));
        continue;
      }
      if (new Date(alert.expires) <= now) continue;
      log(`${alert.messageType === 'Update' ? 'updated' : 'new'}: ${alert.event} until ${alert.expires} (${alert.id})`);
      const textId = await sender.sendText(warningText(alert));
      this.tracked.set(alert.id, { alert, textId, lastCard: null });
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
        log(`card: ${card.cells}x${card.cells}, im4 ${card.bytes.length} B, PacketMedia ${card.media.length} B, radar ${Math.round(age)} s old`);
      } catch (e) {
        log(`card failed for ${t.alert.id}: ${e.message}`);
      }
    }
  }
}
