// Where messages go: files (dry run) or a Meshtastic node through the
// Meshtastic Python library (send.py).
import { mkdirSync, writeFileSync, appendFileSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { spawn } from 'node:child_process';
import { createInterface } from 'node:readline';
import { fileURLToPath } from 'node:url';
import { PORTNUM } from './packet.mjs';

/** Writes each message to a numbered file, with a PNG preview of each card. */
export class DryRunSender {
  constructor(dir, Im4) {
    this.dir = dir; this.Im4 = Im4; this.n = 0;
    mkdirSync(dir, { recursive: true });
  }
  #name(kind) { return join(this.dir, `${String(++this.n).padStart(3, '0')}-${kind}`); }
  #log(entry) { appendFileSync(join(this.dir, 'log.jsonl'), JSON.stringify({ time: new Date().toISOString(), ...entry }) + '\n'); }
  async sendText(text) {
    const file = this.#name('text.txt'); writeFileSync(file, text + '\n');
    this.#log({ kind: 'text', id: this.n, file, bytes: Buffer.byteLength(text), text });
    return this.n;
  }
  async sendMedia(media, replyId, card) {
    const file = this.#name('media.bin'); writeFileSync(file, media);
    const preview = file.replace(/media\.bin$/, 'preview.png');
    writeFileSync(preview, this.Im4.renderPng(card.bytes, { scale: 8 }));
    this.#log({ kind: 'media', id: this.n, portnum: PORTNUM, replyId, file, preview, bytes: media.length, area: card.area, edges: card.edges });
    return this.n;
  }
}

/** Sends through a node, using send.py and the Meshtastic Python library. */
export class MeshtasticSender {
  constructor({ python = 'python3', port, host, channel = 0 }) {
    const script = join(dirname(fileURLToPath(import.meta.url)), '..', 'send.py');
    const args = [script, '--channel', String(channel), ...(host ? ['--host', host] : port ? ['--port', port] : [])];
    this.child = spawn(python, args, { stdio: ['pipe', 'pipe', 'inherit'] });
    this.replies = createInterface({ input: this.child.stdout })[Symbol.asyncIterator]();
  }
  async #call(request) {
    this.child.stdin.write(JSON.stringify(request) + '\n');
    const { value, done } = await this.replies.next();
    if (done) throw new Error('send.py exited');
    const reply = JSON.parse(value);
    if (reply.error) throw new Error(reply.error);
    return reply.id;
  }
  sendText(text) { return this.#call({ text }); }
  sendMedia(media, replyId) { return this.#call({ media: Buffer.from(media).toString('base64'), portnum: PORTNUM, replyId }); }
  close() { this.child.stdin.end(); }
}
