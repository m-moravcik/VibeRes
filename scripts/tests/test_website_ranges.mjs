import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createReadStream, statSync, readFileSync } from 'node:fs';
import { Readable } from 'node:stream';
import worker from '../../website/_worker.js';

const video = new URL('../../website/assets/media/viberes-presentation-v3.mp4', import.meta.url);
const size = statSync(video).size;
const bytes = readFileSync(video);

function assets() {
  let read = 0;
  return {
    get bytesRead() { return read; },
    async fetch() {
      const stream = createReadStream(video, { highWaterMark: 65536 });
      stream.on('data', chunk => { read += chunk.length; });
      return new Response(Readable.toWeb(stream), { headers: { 'Content-Length': String(size), 'Content-Type': 'video/mp4', ETag: '"v3"' } });
    },
  };
}

test('presentation review: serves a small range without buffering the film', async () => {
  const source = assets();
  const response = await worker.fetch(new Request('https://viberes.app/assets/media/viberes-presentation-v3.mp4', { headers: { Range: 'bytes=1000-1999' } }), { ASSETS: source });
  assert.equal(response.status, 206);
  assert.equal(response.headers.get('Content-Range'), `bytes 1000-1999/${size}`);
  assert.equal(response.headers.get('Content-Length'), '1000');
  assert.deepEqual(Buffer.from(await response.arrayBuffer()), bytes.subarray(1000, 2000));
  assert.ok(source.bytesRead < size, `read ${source.bytesRead} of ${size} bytes`);
});

test('serves a suffix and rejects an unsatisfiable range', async () => {
  const source = assets();
  const url = 'https://viberes.app/assets/media/viberes-presentation-v3.mp4';
  const suffix = await worker.fetch(new Request(url, { headers: { Range: 'bytes=-512' } }), { ASSETS: source });
  assert.equal(suffix.status, 206);
  assert.deepEqual(Buffer.from(await suffix.arrayBuffer()), bytes.subarray(size - 512));
  const invalid = await worker.fetch(new Request(url, { headers: { Range: `bytes=${size}-` } }), { ASSETS: assets() });
  assert.equal(invalid.status, 416);
  assert.equal(invalid.headers.get('Content-Range'), `bytes */${size}`);
});

test('keeps the full response for a stale If-Range validator', async () => {
  const source = assets();
  const response = await worker.fetch(new Request('https://viberes.app/assets/media/viberes-presentation-v3.mp4', { headers: { Range: 'bytes=1000-1999', 'If-Range': '"old"' } }), { ASSETS: source });
  assert.equal(response.status, 200);
  assert.deepEqual(Buffer.from(await response.arrayBuffer()), bytes);
});
