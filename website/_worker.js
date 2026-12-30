// Cloudflare Pages advanced mode: every request passes through here, then
// to the static files (env.ASSETS). Pages does not serve this file itself.
//
// - www.viberes.app answers with a permanent redirect to the apex, keeping
//   the path and query. It is done here, so the site needs no zone rule.
// - Byte ranges: Pages answers a Range request with the whole file and
//   status 200. Safari, and iOS above all, asks for video in ranges and may
//   refuse to play otherwise, so ranges are cut here.
// - *.pages.dev stays reachable but asks search engines not to index it, so
//   it does not compete with https://viberes.app/.

const APEX = "viberes.app";

export default {
  async fetch(request, env, ctx) {
    const url = new URL(request.url);

    if (url.hostname === "www." + APEX) {
      url.protocol = "https:";
      url.hostname = APEX;
      url.port = "";
      return Response.redirect(url.toString(), 301);
    }

    let response = await env.ASSETS.fetch(request);

    const range = request.headers.get("Range");
    if (range && request.method === "GET" && response.status === 200 && !response.headers.has("Content-Encoding")) {
      response = await withRange(request, response, range, ctx);
    } else if (response.status === 200 && !response.headers.has("Content-Encoding")) {
      response = new Response(response.body, response);
      response.headers.set("Accept-Ranges", "bytes");
    }

    if (url.hostname.endsWith(".pages.dev")) {
      response = new Response(response.body, response);
      response.headers.set("X-Robots-Tag", "noindex");
    }
    return response;
  },
};

// One range, "bytes=a-b", "bytes=a-" or "bytes=-n". Anything else (several
// ranges, a stale If-Range) gets the whole file, which is always allowed.
async function withRange(request, response, header, ctx) {
  const match = /^bytes=(\d*)-(\d*)$/.exec(header.trim());
  const ifRange = request.headers.get("If-Range");
  if (!match || (match[1] === "" && match[2] === "") ||
      (ifRange && ifRange !== response.headers.get("ETag"))) {
    return response;
  }

  const length = response.headers.get("Content-Length");
  const knownLength = length && /^\d+$/.test(length) && Number.isSafeInteger(Number(length));
  const buffered = knownLength && response.body ? null : await response.arrayBuffer();
  const size = buffered ? buffered.byteLength : Number(length);
  let start;
  let end;
  if (match[1] === "") {
    start = Math.max(0, size - Number(match[2]));
    end = size - 1;
  } else {
    start = Number(match[1]);
    end = match[2] === "" ? size - 1 : Math.min(Number(match[2]), size - 1);
  }

  const headers = new Headers(response.headers);
  headers.set("Accept-Ranges", "bytes");
  if (start >= size || start > end) {
    if (!buffered && response.body) await response.body.cancel();
    headers.set("Content-Range", "bytes */" + size);
    headers.delete("Content-Length");
    return new Response(null, { status: 416, headers });
  }
  headers.set("Content-Range", "bytes " + start + "-" + end + "/" + size);
  headers.set("Content-Length", String(end - start + 1));
  if (buffered) return new Response(buffered.slice(start, end + 1), { status: 206, headers });
  const reader = response.body.getReader();
  let offset = 0;
  const body = new ReadableStream({
    async pull(controller) {
      while (offset <= end) {
        const { value, done } = await reader.read();
        if (done) { controller.close(); return; }
        const chunkStart = offset;
        offset += value.byteLength;
        if (offset > start) {
          controller.enqueue(value.subarray(Math.max(0, start - chunkStart), Math.min(value.byteLength, end + 1 - chunkStart)));
          if (offset > end) { controller.close(); await reader.cancel(); }
          return;
        }
      }
    },
    cancel(reason) { return reader.cancel(reason); },
  });
  const fixed = new FixedLengthStream(end - start + 1);
  ctx.waitUntil(body.pipeTo(fixed.writable));
  return new Response(fixed.readable, { status: 206, headers });
}
