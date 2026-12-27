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
    let preview;
    if (card.bytes?.length && card.cells) {
      preview = file.replace(/media\.bin$/, 'preview.png');
      writeFileSync(preview, this.Im4.renderPng(card.bytes, { scale: Math.max(1, Math.round(384 / card.cells)) }));
    }
    this.#log({
      kind: 'media', card: card.kind, id: this.n, portnum: card.portnum ?? PORTNUM, replyId, file, preview, bytes: media.length,
      area: card.area, edges: card.edges, ...(card.fields ? { alert: { ...card.fields, polygon: undefined } } : {}),
    });
    return this.n;
  }
}

/**
 * Sends through a node, using send.py and the Meshtastic Python library. The
 * bridge is started on the first send and again after it exits (a node
 * unplugged, a serial error); a call that takes longer than timeoutMs kills
 * it, so a stuck radio fails the send instead of stalling the relay.
 */
export class MeshtasticSender {
  constructor({ python = 'python3', port, host, channel = 0, timeoutMs = 90000, script, log = () => {} }) {
    this.python = python;
    this.script = script ?? join(dirname(fileURLToPath(import.meta.url)), '..', 'send.py');
    this.args = ['--channel', String(channel), ...(host ? ['--host', host] : port ? ['--port', port] : [])];
    this.timeoutMs = timeoutMs;
    this.log = log;
    this.child = null;
    this.pending = null;
  }

  #start() {
    const child = spawn(this.python, [this.script, ...this.args], { stdio: ['pipe', 'pipe', 'inherit'] });
    this.child = child;
    createInterface({ input: child.stdout }).on('line', (line) => {
      const p = this.pending;
      this.pending = null;
      p?.resolve(line);
    });
    child.on('error', (e) => this.#gone(child, `send.py could not start: ${e.message}`));
    child.on('exit', (code, signal) => this.#gone(child, `send.py exited (${signal ?? code})`));
    child.stdin.on('error', () => {}); // a write after exit; reported through exit
  }

  #gone(child, message) {
    if (this.child !== child) return;
    this.child = null;
    this.log(message);
    const p = this.pending;
    this.pending = null;
    p?.reject(new Error(message));
  }

  #call(request) {
    if (!this.child) this.#start();
    const child = this.child;
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        this.#gone(child, `send.py did not answer in ${this.timeoutMs / 1000} s`);
        child.kill('SIGKILL');
      }, this.timeoutMs);
      this.pending = {
        resolve: (line) => {
          clearTimeout(timer);
          let reply;
          try { reply = JSON.parse(line); } catch { return reject(new Error(`send.py said: ${line}`)); }
          if (reply.error) reject(new Error(reply.error));
          else resolve(reply.id);
        },
        reject: (e) => { clearTimeout(timer); reject(e); },
      };
      child.stdin.write(JSON.stringify(request) + '\n');
    });
  }

  sendText(text) { return this.#call({ text }); }
  sendMedia(media, replyId, card) { return this.#call({ media: Buffer.from(media).toString('base64'), portnum: card?.portnum ?? PORTNUM, replyId }); }
  close() { this.child?.stdin.end(); }
}
