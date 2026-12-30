import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createReadStream, statSync, readFileSync, readdirSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { join } from 'node:path';
import { Readable } from 'node:stream';
const workerSource = readFileSync(new URL('../../website/_worker.js', import.meta.url));
const { default: worker } = await import(`data:text/javascript;base64,${workerSource.toString('base64')}`);

// Node lacks the Workers stream type; Wrangler exercises the real implementation.
globalThis.FixedLengthStream = class {
  constructor(length) {
    let written = 0;
    const stream = new TransformStream({
      transform(chunk, controller) {
        written += chunk.byteLength;
        if (written > length) throw new RangeError('too many bytes');
        controller.enqueue(chunk);
      },
      flush() {
        if (written !== length) throw new RangeError('too few bytes');
      },
    });
    this.readable = stream.readable;
    this.writable = stream.writable;
  }
};

const media = fileURLToPath(new URL('../../website/assets/media/', import.meta.url));
const video = readdirSync(media).filter(name => name.endsWith('.mp4'))
  .map(name => join(media, name)).sort((a, b) => statSync(b).size - statSync(a).size)[0];
const size = statSync(video).size;
const bytes = readFileSync(video);

function assets(includeLength = true) {
  let read = 0;
  return {
    pending: [],
    waitUntil(promise) { this.pending.push(promise); },
    get bytesRead() { return read; },
    async fetch() {
      const stream = createReadStream(video, { highWaterMark: 65536 });
      stream.on('data', chunk => { read += chunk.length; });
      const headers = { 'Content-Type': 'video/mp4', ETag: '"fixture"' };
      if (includeLength) headers['Content-Length'] = String(size);
      return new Response(Readable.toWeb(stream), { headers });
    },
  };
}

test('presentation review: serves a small range without buffering the film', async () => {
  const source = assets();
  const response = await worker.fetch(new Request('https://viberes.app/assets/media/example.mp4', { headers: { Range: 'bytes=1000-1999' } }), { ASSETS: source }, source);
  assert.equal(response.status, 206);
  assert.equal(response.headers.get('Content-Range'), `bytes 1000-1999/${size}`);
  assert.equal(response.headers.get('Content-Length'), '1000');
  assert.deepEqual(Buffer.from(await response.arrayBuffer()), bytes.subarray(1000, 2000));
  await Promise.all(source.pending);
  assert.ok(source.bytesRead < size, `read ${source.bytesRead} of ${size} bytes`);
});

test('serves a suffix and rejects an unsatisfiable range', async () => {
  const source = assets();
  const url = 'https://viberes.app/assets/media/example.mp4';
  const suffix = await worker.fetch(new Request(url, { headers: { Range: 'bytes=-512' } }), { ASSETS: source }, source);
  assert.equal(suffix.status, 206);
  assert.deepEqual(Buffer.from(await suffix.arrayBuffer()), bytes.subarray(size - 512));
  await Promise.all(source.pending);
  const invalidSource = assets();
  const invalid = await worker.fetch(new Request(url, { headers: { Range: `bytes=${size}-` } }), { ASSETS: invalidSource }, invalidSource);
  assert.equal(invalid.status, 416);
  assert.equal(invalid.headers.get('Content-Range'), `bytes */${size}`);
});

test('keeps the full response for a stale If-Range validator', async () => {
  const source = assets();
  const response = await worker.fetch(new Request('https://viberes.app/assets/media/example.mp4', { headers: { Range: 'bytes=1000-1999', 'If-Range': '"old"' } }), { ASSETS: source }, source);
  assert.equal(response.status, 200);
  assert.deepEqual(Buffer.from(await response.arrayBuffer()), bytes);
});


test('review: keeps range responses when the asset has no length', async () => {
  const source = assets(false);
  const request = new Request('https://viberes.app/assets/media/example.mp4', { headers: { Range: 'bytes=1000-1999' } });
  const response = await worker.fetch(request, { ASSETS: source }, source);
  assert.equal(response.status, 206);
  assert.equal(response.headers.get('Content-Range'), `bytes 1000-1999/${size}`);
  assert.deepEqual(Buffer.from(await response.arrayBuffer()), bytes.subarray(1000, 2000));
});
