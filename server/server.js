// server.js — Performance & Energy Lab server (Week 12)
// Only Node.js built-ins. Run with:  node server.js
//
// The server holds 60 items and counts everything it sends, so the app can
// compare a NAIVE client with an OPTIMIZED client using real byte counts.
//
// Endpoints
//   GET  /items?fields=id,title&offset=0&limit=10   list (all params optional)
//   GET  /image/:id?size=64                         generated PNG picture
//   POST /like        body {"ids":[1,2,3]}          record likes (1 or many)
//   GET  /stats                                     the counters (not counted)
//   POST /reset                                     zero the counters (not counted)
//
// Techniques the client can switch on (each one changes the byte counts):
//   fields       -> ?fields=id,title,category  (otherwise every field is sent)
//   gzip         -> request header  Accept-Encoding: gzip  (JSON only)
//   pagination   -> ?offset=..&limit=..        (otherwise all 60 items)
//   image size   -> ?size=64 vs ?size=400
//   batched likes-> POST /like with several ids in ONE request

const http = require('http');
const zlib = require('zlib');

const PORT = 8080;
const TOTAL_ITEMS = 60;

// ── Small deterministic random generator (same data on every run) ───────────
function makeRandom(seed) {
  let a = seed >>> 0;
  return function () {
    a = (a + 0x6d2b79f5) >>> 0;
    let t = a;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

// ── The 60 items ─────────────────────────────────────────────────────────────
const WORDS = (
  'mobile network battery radio signal packet latency bandwidth cache request ' +
  'response server client payload header compress batch page scroll image ' +
  'thumbnail energy power wake idle tail polling push notify sync offline ' +
  'online secure device screen memory storage render layout widget stream ' +
  'queue retry timeout cursor offset field format binary text'
).split(' ');
const ADJECTIVES = ['Quick', 'Bright', 'Quiet', 'Bold', 'Calm', 'Sharp', 'Warm', 'Fresh'];
const NOUNS = ['Journey', 'Recipe', 'Melody', 'Match', 'Gadget', 'Canvas', 'Trail', 'Story'];
const CATEGORIES = ['Travel', 'Food', 'Music', 'Sports', 'Tech', 'Art'];
const AUTHORS = ['Amira', 'Omar', 'Layla', 'Youssef', 'Nour', 'Karim'];

function pick(rand, list) {
  return list[Math.floor(rand() * list.length)];
}

function paragraph(rand, wordCount) {
  const out = [];
  for (let i = 0; i < wordCount; i++) out.push(pick(rand, WORDS));
  const text = out.join(' ');
  return text.charAt(0).toUpperCase() + text.slice(1) + '.';
}

const items = [];
for (let id = 1; id <= TOTAL_ITEMS; id++) {
  const rand = makeRandom(id * 7919);
  items.push({
    id,
    title: `Item ${id}: ${pick(rand, ADJECTIVES)} ${pick(rand, NOUNS)}`,
    category: CATEGORIES[id % CATEGORIES.length],
    description: paragraph(rand, 90), // the LONG field the list does not need
    author: pick(rand, AUTHORS),
    createdAt: new Date(Date.UTC(2026, 0, 1) + id * 86400000).toISOString(),
    tags: [pick(rand, WORDS), pick(rand, WORDS), pick(rand, WORDS), pick(rand, WORDS)],
    rating: Math.round(rand() * 40 + 10) / 10,
    price: Math.round(rand() * 9000 + 500) / 100,
  });
}

// ── Pictures: a real PNG made with built-in zlib (no packages) ──────────────
// A gentle gradient plus noise, so a 400x400 picture is big and a 64x64
// thumbnail is small (about 39 times fewer pixels).
const crcTable = (() => {
  const table = new Uint32Array(256);
  for (let n = 0; n < 256; n++) {
    let c = n;
    for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
    table[n] = c >>> 0;
  }
  return table;
})();

function crc32(buf) {
  let c = 0xffffffff;
  for (const b of buf) c = crcTable[(c ^ b) & 0xff] ^ (c >>> 8);
  return (c ^ 0xffffffff) >>> 0;
}

function pngChunk(type, data) {
  const length = Buffer.alloc(4);
  length.writeUInt32BE(data.length);
  const typeAndData = Buffer.concat([Buffer.from(type, 'ascii'), data]);
  const crc = Buffer.alloc(4);
  crc.writeUInt32BE(crc32(typeAndData));
  return Buffer.concat([length, typeAndData, crc]);
}

function makePng(id, size) {
  const rand = makeRandom(id * 1000 + size);
  const base = [60 + ((id * 37) % 140), 60 + ((id * 91) % 140), 60 + ((id * 53) % 140)];
  const raw = Buffer.alloc(size * (size * 3 + 1));
  let p = 0;
  for (let y = 0; y < size; y++) {
    raw[p++] = 0; // filter type "none" for this row
    for (let x = 0; x < size; x++) {
      const noise = (rand() - 0.5) * 24;
      const fade = ((x + y) / (2 * size)) * 60;
      for (let c = 0; c < 3; c++) {
        raw[p++] = Math.max(0, Math.min(255, Math.round(base[c] + fade + noise)));
      }
    }
  }
  const header = Buffer.alloc(13);
  header.writeUInt32BE(size, 0); // width
  header.writeUInt32BE(size, 4); // height
  header[8] = 8; // bit depth
  header[9] = 2; // colour type: RGB
  return Buffer.concat([
    Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
    pngChunk('IHDR', header),
    pngChunk('IDAT', zlib.deflateSync(raw)),
    pngChunk('IEND', Buffer.alloc(0)),
  ]);
}

const pngCache = new Map(); // build each picture once
function getPng(id, size) {
  const key = `${id}-${size}`;
  if (!pngCache.has(key)) pngCache.set(key, makePng(id, size));
  return pngCache.get(key);
}

// ── Counters ─────────────────────────────────────────────────────────────────
function freshStats() {
  return {
    requests: 0,
    itemRequests: 0,
    imageRequests: 0,
    likeRequests: 0,
    totalBytes: 0, // bytes the server actually sent (after gzip)
    imageBytes: 0,
    jsonBytes: 0, // the item lists
    likeBytes: 0,
    likesReceived: 0, // how many likes arrived (not requests)
  };
}
let stats = freshStats();

function count(kind, bytes) {
  stats.requests++;
  stats.totalBytes += bytes;
  if (kind === 'items') { stats.itemRequests++; stats.jsonBytes += bytes; }
  if (kind === 'image') { stats.imageRequests++; stats.imageBytes += bytes; }
  if (kind === 'like') { stats.likeRequests++; stats.likeBytes += bytes; }
}

function log(req, status, bytes, note) {
  const kb = (bytes / 1024).toFixed(1);
  console.log(`${req.method} ${req.url} -> ${status}, ${kb} KB${note ? ' (' + note + ')' : ''}`);
}

// ── Reply helpers ────────────────────────────────────────────────────────────
function clientAcceptsGzip(req) {
  return String(req.headers['accept-encoding'] || '').includes('gzip');
}

// kind = which counter to add to (null = do not count, e.g. /stats)
// canGzip = only the item lists are compressed (images are already compressed)
function sendJson(req, res, status, object, kind, canGzip) {
  let body = Buffer.from(JSON.stringify(object), 'utf8');
  const headers = { 'Content-Type': 'application/json', Vary: 'Accept-Encoding' };
  let note = '';
  if (canGzip && clientAcceptsGzip(req)) {
    body = zlib.gzipSync(body);
    headers['Content-Encoding'] = 'gzip';
    note = 'gzip';
  }
  headers['Content-Length'] = body.length;
  res.writeHead(status, headers);
  res.end(body);
  if (kind) count(kind, body.length);
  log(req, status, body.length, note);
}

function sendPng(req, res, png) {
  res.writeHead(200, {
    'Content-Type': 'image/png',
    'Content-Length': png.length,
    'Cache-Control': 'public, max-age=3600',
  });
  res.end(png);
  count('image', png.length);
  log(req, 200, png.length, 'image');
}

// ── Routes ───────────────────────────────────────────────────────────────────
const server = http.createServer((req, res) => {
  try {
    const url = new URL(req.url, 'http://localhost');
    const path = url.pathname;

    // GET /items
    if (req.method === 'GET' && path === '/items') {
      const offset = Math.max(0, parseInt(url.searchParams.get('offset') || '0', 10) || 0);
      const limitParam = parseInt(url.searchParams.get('limit') || '', 10);
      const limit = limitParam > 0 ? Math.min(limitParam, TOTAL_ITEMS) : TOTAL_ITEMS;
      const fieldsParam = url.searchParams.get('fields');
      const fields = fieldsParam ? fieldsParam.split(',') : null;

      let page = items.slice(offset, offset + limit);
      if (fields) {
        page = page.map((item) => {
          const slim = {};
          for (const f of fields) if (f in item) slim[f] = item[f];
          return slim;
        });
      }
      return sendJson(req, res, 200,
        { total: TOTAL_ITEMS, offset, limit, items: page }, 'items', true);
    }

    // GET /image/:id?size=64
    const imageMatch = path.match(/^\/image\/(\d+)$/);
    if (req.method === 'GET' && imageMatch) {
      const id = parseInt(imageMatch[1], 10);
      const size = Math.max(16, Math.min(800, parseInt(url.searchParams.get('size') || '400', 10) || 400));
      if (id < 1 || id > TOTAL_ITEMS) {
        return sendJson(req, res, 404, { error: 'No such image' }, null, false);
      }
      return sendPng(req, res, getPng(id, size));
    }

    // POST /like   body: {"ids":[1,2,3]}
    if (req.method === 'POST' && path === '/like') {
      let data = '';
      req.on('data', (chunk) => (data += chunk));
      req.on('end', () => {
        let ids;
        try {
          ids = JSON.parse(data).ids;
          if (!Array.isArray(ids)) throw new Error('ids must be a list');
        } catch (_) {
          return sendJson(req, res, 400, { error: 'Send {"ids":[...]}' }, null, false);
        }
        stats.likesReceived += ids.length;
        sendJson(req, res, 200, { ok: true, received: ids.length }, 'like', false);
      });
      return;
    }

    // GET /stats   (not counted)
    if (req.method === 'GET' && path === '/stats') {
      return sendJson(req, res, 200, stats, null, false);
    }

    // POST /reset  (not counted)
    if (req.method === 'POST' && path === '/reset') {
      stats = freshStats();
      console.log('--- counters reset ---');
      return sendJson(req, res, 200, { ok: true }, null, false);
    }

    sendJson(req, res, 404, { error: 'Not Found' }, null, false);
  } catch (err) {
    console.error('Internal error:', err);
    try {
      sendJson(req, res, 500, { error: 'Internal Server Error' }, null, false);
    } catch (_) {}
  }
});

server.listen(PORT, '0.0.0.0', () => {
  console.log('Performance Lab server running on http://0.0.0.0:' + PORT);
  console.log(`Serving ${TOTAL_ITEMS} items. Every response is counted (except /stats, /reset).`);
});
