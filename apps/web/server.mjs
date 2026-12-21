import http from "node:http";
import crypto from "node:crypto";
import { readFile, stat } from "node:fs/promises";
import { dirname, extname, join, resolve, sep } from "node:path";
import { fileURLToPath } from "node:url";
import { WebSocketServer } from "ws";

const root = resolve(dirname(fileURLToPath(import.meta.url)), "public");
const port = Number(process.env.PORT || 3000);
const host = process.env.HOST || "0.0.0.0";
const version = process.env.DUODECK_VERSION || "1.5.2";
const commit = process.env.SOURCE_COMMIT || process.env.GIT_COMMIT_SHA || "unpublished";
const assetVersion = encodeURIComponent(commit === "unpublished" ? version : commit);
const mime = Object.freeze({
  ".html":"text/html; charset=utf-8",".css":"text/css; charset=utf-8",".js":"text/javascript; charset=utf-8",
  ".png":"image/png",".svg":"image/svg+xml",".webp":"image/webp",".ico":"image/x-icon",
  ".woff2":"font/woff2",".txt":"text/plain; charset=utf-8",".xml":"application/xml; charset=utf-8",
  ".json":"application/json; charset=utf-8",".webmanifest":"application/manifest+json; charset=utf-8",
});
const route = Object.freeze({
  "/": "/index.html",
  "/privacy": "/privacy.html",
  "/terms": "/terms.html",
  "/support": "/support.html",
});
// The 404 page shares the site's stylesheet, header and footer (built from index.html at start).
const errorPage = await (async () => {
  try {
    const home = (await readFile(join(root, "index.html"), "utf8")).replaceAll("__ASSET_VERSION__", assetVersion);
    const header = home.slice(home.indexOf('  <header class="site-header">'), home.indexOf("  </header>") + "  </header>".length);
    const footer = home.slice(home.indexOf('  <footer class="footer">'), home.indexOf("  </footer>") + "  </footer>".length);
    return '<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>Not found · DuoDeck</title><meta name="robots" content="noindex"><meta name="theme-color" content="#ffffff" media="(prefers-color-scheme: light)"><meta name="theme-color" content="#000000" media="(prefers-color-scheme: dark)"><link rel="stylesheet" href="/styles.css?v=' + assetVersion + '"><link rel="icon" href="/favicon.png?v=' + assetVersion + '" type="image/png"><script src="/app.js?v=' + assetVersion + '" defer></script></head><body>\n' + header + '\n  <main class="wrap not-found" id="main"><h1>That page could not be found.</h1><p>Go to the <a href="/">DuoDeck home page</a> or <a href="/support">Support</a>.</p></main>\n' + footer + '\n</body></html>';
  } catch {
    return '<!doctype html><html lang="en"><meta charset="utf-8"><title>Not found · DuoDeck</title><link rel="stylesheet" href="/styles.css"><main class="wrap not-found"><h1>That page could not be found.</h1><p><a href="/">DuoDeck</a></p></main></html>';
  }
})();
function security(res) {
  res.setHeader("X-Content-Type-Options", "nosniff");
  res.setHeader("Referrer-Policy", "strict-origin-when-cross-origin");
  res.setHeader("X-Frame-Options", "DENY");
  res.setHeader("Permissions-Policy", "camera=(), microphone=(), geolocation=()");
  res.setHeader("Content-Security-Policy", "default-src 'self'; script-src 'self' https://posthog.megawebs.com https://auth.megawebs.com; style-src 'self' 'unsafe-inline'; font-src 'self'; img-src 'self' data:; connect-src 'self' https://posthog.megawebs.com https://auth.megawebs.com; object-src 'none'; frame-ancestors 'none'; base-uri 'self'; form-action 'self'");
}

// MARK: - Outbound MCP Relay (Streamable HTTP -> Mac Host WebSocket)
// Only SHA-256(token) is stored in memory as the routing key; tokens are never logged.
const MAX_MCP_BODY = 4 * 1024 * 1024;
const AUTH_BASE = (process.env.MEGAWEBS_AUTH_BASE_URL || "https://auth.megawebs.com").replace(/\/+$/, "");
const AUTH_ISSUERS = new Set([AUTH_BASE, `${AUTH_BASE}/api/auth`]);
const PUBLIC_ORIGIN = (process.env.PUBLIC_BASE_URL || "https://duodeck.megawebs.com").replace(/\/+$/, "");
const hostsByHash = new Map();   // sha256Hex -> WebSocket
const hostsByUserId = new Map(); // auth.megawebs.com userId -> WebSocket
const pendingRPC = new Map();    // rpcId -> { resolve, timer, hash }
const rateBuckets = new Map();   // key -> { count, windowStart }

let jwksCache = { keys: [], fetchedAt: 0 };
async function getAuthJwks() {
  if (jwksCache.keys.length && Date.now() - jwksCache.fetchedAt < 3_600_000) {
    return jwksCache.keys;
  }
  const res = await fetch(`${AUTH_BASE}/api/auth/jwks`, { signal: AbortSignal.timeout(6000) });
  if (!res.ok) throw new Error(`JWKS HTTP ${res.status}`);
  const data = await res.json();
  jwksCache = { keys: Array.isArray(data?.keys) ? data.keys : [], fetchedAt: Date.now() };
  return jwksCache.keys;
}

function b64urlDecode(s) {
  return Buffer.from(String(s || "").replace(/-/g, "+").replace(/_/g, "/"), "base64");
}

async function verifyOAuthJwt(token) {
  const parts = String(token || "").split(".");
  if (parts.length !== 3) return null;
  try {
    const header = JSON.parse(b64urlDecode(parts[0]).toString("utf8"));
    const payload = JSON.parse(b64urlDecode(parts[1]).toString("utf8"));
    if (!AUTH_ISSUERS.has(payload?.iss)) return null;
    if (typeof payload?.exp === "number" && payload.exp * 1000 < Date.now()) return null;
    const keys = await getAuthJwks();
    const jwk = keys.find((k) => !header.kid || k.kid === header.kid) || keys[0];
    if (!jwk) return null;
    const keyObj = crypto.createPublicKey({ key: jwk, format: "jwk" });
    const data = Buffer.from(`${parts[0]}.${parts[1]}`, "utf8");
    const sig = b64urlDecode(parts[2]);
    const alg = header.alg === "EdDSA" ? null : "RSA-SHA256";
    const ok = crypto.verify(alg, data, keyObj, sig);
    if (!ok) return null;
    return { userId: String(payload.sub || ""), email: String(payload.email || "") };
  } catch {
    return null;
  }
}

function oauthProtectedResourceMetadata() {
  return {
    resource: `${PUBLIC_ORIGIN}/mcp`,
    authorization_servers: [`${AUTH_BASE}/api/auth`],
    scopes_supported: ["openid", "profile", "email"],
    bearer_methods_supported: ["header"],
  };
}

function oauthWwwAuthenticate(error = "invalid_token", description = "Sign in with Megawebs Account or provide your per-Mac token from DuoDeck Host.") {
  const clean = (s) => String(s).replace(/["\\]/g, "");
  return `Bearer resource_metadata="${PUBLIC_ORIGIN}/.well-known/oauth-protected-resource", scope="openid profile email", error="${clean(error)}", error_description="${clean(description)}"`;
}

function sha256Hex(value) {
  return crypto.createHash("sha256").update(value, "utf8").digest("hex");
}

function allowRate(hash) {
  const now = Date.now();
  let bucket = rateBuckets.get(hash);
  if (!bucket || now - bucket.windowStart >= 1000) {
    bucket = { count: 0, windowStart: now };
    rateBuckets.set(hash, bucket);
  }
  bucket.count += 1;
  return bucket.count <= 20;
}

function extractMcpToken(req, pathname) {
  if (pathname.startsWith("/mcp/")) {
    const raw = pathname.slice("/mcp/".length).split("/")[0];
    if (raw) return decodeURIComponent(raw);
  }
  if (pathname === "/mcp") {
    const auth = req.headers.authorization || "";
    if (auth.toLowerCase().startsWith("bearer ")) return auth.slice(7).trim();
  }
  return "";
}

function readBody(req, limit) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let total = 0;
    req.on("data", (chunk) => {
      total += chunk.length;
      if (total > limit) {
        reject(new Error("BODY_TOO_LARGE"));
        req.destroy();
        return;
      }
      chunks.push(chunk);
    });
    req.on("end", () => resolve(Buffer.concat(chunks).toString("utf8")));
    req.on("error", reject);
  });
}

function sendJson(res, status, obj) {
  const payload = Buffer.from(JSON.stringify(obj), "utf8");
  res.writeHead(status, {
    "Content-Type": "application/json; charset=utf-8",
    "Content-Length": payload.byteLength,
    "Cache-Control": "no-store",
  });
  res.end(payload);
}

async function handleMcpRequest(req, res, pathname) {
  if (req.method === "OPTIONS") {
    res.writeHead(204, {
      "Access-Control-Allow-Origin": "*",
      "Access-Control-Allow-Methods": "POST, DELETE, OPTIONS",
      "Access-Control-Allow-Headers": "Content-Type, Accept, Authorization, Mcp-Session-Id",
    });
    res.end();
    return;
  }
  if (req.method === "GET") {
    res.writeHead(405, { Allow: "POST, DELETE, OPTIONS" });
    res.end();
    return;
  }
  if (req.method === "DELETE") {
    res.writeHead(200);
    res.end();
    return;
  }
  if (req.method !== "POST") {
    res.writeHead(405, { Allow: "POST, DELETE, OPTIONS" });
    res.end();
    return;
  }

  const token = extractMcpToken(req, pathname);
  if (!token || token.length < 16 || token.length > 2048) {
    res.setHeader("WWW-Authenticate", oauthWwwAuthenticate());
    sendJson(res, 401, { jsonrpc: "2.0", id: null, error: { code: -32000, message: "Authentication required. Sign in with Megawebs Account (OAuth 2.1) or provide your private token from DuoDeck Host > Assistant > Remote Control (MCP)." } });
    return;
  }

  // OAuth 2.1 JWT from auth.megawebs.com (3-part dot token)
  let oauthUser = null;
  let routeKey = "";
  let ws = null;
  if (token.split(".").length === 3 && pathname === "/mcp") {
    oauthUser = await verifyOAuthJwt(token);
    if (!oauthUser || !oauthUser.userId) {
      res.setHeader("WWW-Authenticate", oauthWwwAuthenticate("invalid_token", "Invalid or expired Megawebs OAuth token."));
      sendJson(res, 401, { jsonrpc: "2.0", id: null, error: { code: -32000, message: "Invalid or expired Megawebs OAuth token." } });
      return;
    }
    routeKey = `user:${oauthUser.userId}`;
    ws = hostsByUserId.get(oauthUser.userId) || null;
  } else {
    if (token.length > 256) {
      res.setHeader("WWW-Authenticate", oauthWwwAuthenticate());
      sendJson(res, 401, { jsonrpc: "2.0", id: null, error: { code: -32000, message: "Missing or invalid MCP token." } });
      return;
    }
    routeKey = sha256Hex(token);
    ws = hostsByHash.get(routeKey) || null;
  }

  const hash = routeKey;
  if (!allowRate(hash)) {
    sendJson(res, 429, { jsonrpc: "2.0", id: null, error: { code: -32002, message: "Rate limit exceeded (20 req/s)." } });
    return;
  }

  let rawBody;
  try {
    rawBody = await readBody(req, MAX_MCP_BODY);
  } catch (err) {
    const status = err?.message === "BODY_TOO_LARGE" ? 413 : 400;
    sendJson(res, status, { jsonrpc: "2.0", id: null, error: { code: -32700, message: "Invalid request body." } });
    return;
  }

  let body;
  try {
    body = JSON.parse(rawBody);
  } catch {
    sendJson(res, 400, { jsonrpc: "2.0", id: null, error: { code: -32700, message: "Parse error" } });
    return;
  }

  if (!ws || ws.readyState !== 1) {
    const msg = oauthUser
      ? `No Mac host is currently linked to ${oauthUser.email || "your Megawebs account"}. Open DuoDeck Host > Assistant > Remote Control (MCP) to connect your Mac.`
      : "Your Mac is offline or DuoDeck Host is not running";
    sendJson(res, 200, {
      jsonrpc: "2.0",
      id: body?.id ?? null,
      error: { code: -32001, message: msg },
    });
    return;
  }

  const isAct = body?.method === "tools/call" && body?.params?.name === "act";
  const timeoutMs = isAct ? 180_000 : 30_000;
  const rpcId = crypto.randomUUID();

  const resultPromise = new Promise((resolve) => {
    const timer = setTimeout(() => {
      pendingRPC.delete(rpcId);
      resolve({
        jsonrpc: "2.0",
        id: body?.id ?? null,
        error: { code: -32003, message: "Mac host timed out responding to request." },
      });
    }, timeoutMs);
    pendingRPC.set(rpcId, { resolve, timer, hash });
  });

  try {
    ws.send(JSON.stringify({ type: "rpc", id: rpcId, token, body }));
  } catch {
    const pending = pendingRPC.get(rpcId);
    if (pending) {
      clearTimeout(pending.timer);
      pendingRPC.delete(rpcId);
    }
    sendJson(res, 200, {
      jsonrpc: "2.0",
      id: body?.id ?? null,
      error: { code: -32001, message: "Your Mac is offline or DuoDeck Host is not running" },
    });
    return;
  }

  const reply = await resultPromise;
  if (reply === null || reply === undefined) {
    res.writeHead(202, { "Cache-Control": "no-store" });
    res.end();
    return;
  }
  sendJson(res, 200, reply);
}

const macDownloadURL = "https://github.com/samihalawa/2026-CODEX-DuoDeck/releases/latest/download/DuoDeck-Host-macOS.dmg";
let downloadState = {status:"unknown",checkedAt:0,confirmedAt:0};
let downloadCheck;
async function currentDownloads() {
  const ttl = downloadState.status==="available" ? 300_000 : 60_000;
  if(Date.now()-downloadState.checkedAt >= ttl && !downloadCheck) {
    downloadCheck = (async()=>{
      try {
        const response = await fetch(macDownloadURL,{method:"HEAD",redirect:"follow",signal:AbortSignal.timeout(6000)});
        if(response.status===200 || response.status===404) {
          downloadState.status=response.status===200?"available":"pending";
          downloadState.confirmedAt=Date.now();
        }
      } catch { /* A failed lookup is neither a missing release nor a confirmed download. */ }
      downloadState.checkedAt=Date.now();
    })().finally(()=>{downloadCheck=undefined;});
  }
  if(downloadCheck) await downloadCheck;
  const status=Date.now()-downloadState.confirmedAt<600_000?downloadState.status:"unknown";
  const available=status==="available";
  return {mac:{available,url:available?macDownloadURL:null,status}};
}

const app = http.createServer(async (req,res)=>{
  security(res);
  let pathname;
  try{pathname=new URL(req.url || "/", "https://duodeck.megawebs.com").pathname;}catch{res.writeHead(400);res.end();return;}

  if (pathname === "/mcp" || pathname.startsWith("/mcp/")) {
    await handleMcpRequest(req, res, pathname);
    return;
  }

  if(req.method !== "GET" && req.method !== "HEAD") {
    res.writeHead(405,{"Allow":"GET, HEAD"});res.end();return;
  }
  if (pathname === "/blog" || pathname === "/blog/") {
    res.writeHead(301, { Location: "https://blog.megawebs.com/duodeck/" });
    res.end();
    return;
  }
  if (pathname === "/api/downloads") {
    const payload=Buffer.from(JSON.stringify(await currentDownloads()));
    res.writeHead(200,{"Content-Type":"application/json; charset=utf-8","Content-Length":payload.byteLength,"Cache-Control":"no-store"});
    res.end(req.method==="HEAD"?undefined:payload);return;
  }
  if (pathname === "/api/health") {
    const payload=Buffer.from(JSON.stringify({status:"ok",product:"DuoDeck",version,commit,sourceCommit:commit,uptimeSeconds:Math.round(process.uptime()),relayHostsOnline:hostsByHash.size}));
    res.writeHead(200,{"Content-Type":"application/json; charset=utf-8","Content-Length":payload.byteLength,"Cache-Control":"no-store"});
    res.end(req.method==="HEAD"?undefined:payload);return;
  }
  if (pathname === "/.well-known/oauth-protected-resource" || pathname === "/.well-known/oauth-protected-resource/mcp") {
    const payload = Buffer.from(JSON.stringify(oauthProtectedResourceMetadata()), "utf8");
    res.writeHead(200, { "Content-Type": "application/json; charset=utf-8", "Content-Length": payload.byteLength, "Cache-Control": "public, max-age=300" });
    res.end(req.method === "HEAD" ? undefined : payload);
    return;
  }
  if (pathname === "/.well-known/mcp.json") {
    const discovery = {
      name: "duodeck",
      title: "DuoDeck Remote Mac Control",
      version,
      transport: "streamable-http",
      endpoint: "https://duodeck.megawebs.com/mcp",
      auth: {
        type: "oauth",
        authorization_servers: [`${AUTH_BASE}/api/auth`],
        protected_resource_metadata: `${PUBLIC_ORIGIN}/.well-known/oauth-protected-resource`,
        note: "Sign in with Megawebs Account (OAuth 2.1 + PKCE) or connect a direct per-Mac token from DuoDeck Host > Assistant > Remote Control (MCP).",
      },
      documentation: "https://duodeck.megawebs.com/support#mcp",
      privacy: "https://duodeck.megawebs.com/privacy",
      terms: "https://duodeck.megawebs.com/terms",
      toolsCount: 14,
    };
    const payload = Buffer.from(JSON.stringify(discovery, null, 2), "utf8");
    res.writeHead(200, { "Content-Type": "application/json; charset=utf-8", "Content-Length": payload.byteLength, "Cache-Control": "public, max-age=300" });
    res.end(req.method === "HEAD" ? undefined : payload);
    return;
  }
  if (pathname === "/robots.txt") {
    res.writeHead(200, { "Content-Type": "text/plain; charset=utf-8" });
    res.end(req.method === "HEAD" ? "" : "User-agent: *\nAllow: /\nDisallow: /mcp/\nSitemap: https://duodeck.megawebs.com/sitemap.xml\n");
    return;
  }
  if (pathname === "/sitemap.xml") {
    res.writeHead(200, { "Content-Type": "application/xml; charset=utf-8" });
    res.end(req.method === "HEAD" ? "" : '<?xml version="1.0" encoding="UTF-8"?><urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9"><url><loc>https://duodeck.megawebs.com/</loc><lastmod>2026-12-21</lastmod><changefreq>weekly</changefreq><priority>1.0</priority></url><url><loc>https://duodeck.megawebs.com/support</loc><lastmod>2026-12-21</lastmod><changefreq>monthly</changefreq><priority>0.8</priority></url><url><loc>https://duodeck.megawebs.com/privacy</loc><lastmod>2026-12-21</lastmod><changefreq>monthly</changefreq><priority>0.5</priority></url><url><loc>https://duodeck.megawebs.com/terms</loc><lastmod>2026-12-21</lastmod><changefreq>monthly</changefreq><priority>0.5</priority></url></urlset>');
    return;
  }
  const mapped = route[pathname] ?? pathname;
  if(mapped.includes("\0")||mapped.includes("\\")||mapped.includes("//")||mapped.split("/").includes("..")){
    res.writeHead(400);res.end();return;
  }
  const full=resolve(root, "." + mapped);
  if(full!==root && !full.startsWith(root+sep)){
    res.writeHead(403);res.end();return;
  }
  try{
    const info=await stat(full);
    if(!info.isFile())throw new Error("not a file");
    let data=await readFile(full);
    if(full.endsWith(".html")) data=Buffer.from(data.toString("utf8").replaceAll("__ASSET_VERSION__",assetVersion));
    res.writeHead(200,{
      "Content-Type":mime[extname(full)] ?? "application/octet-stream",
      "Content-Length":data.byteLength,
      "Cache-Control":full.endsWith(".html")?"no-cache":"public, max-age=3600",
    });
    res.end(req.method==="HEAD" ? undefined:data);
  } catch (err) {
    if (err?.code !== "ENOENT") {
      console.error(JSON.stringify({ event: "duodeck-site-error", pathname, message: err?.message ?? String(err) }));
    }
    res.writeHead(404, { "Content-Type": "text/html; charset=utf-8" });
    res.end(req.method === "HEAD" ? undefined : errorPage);
  }
});

const wss = new WebSocketServer({ noServer: true, maxPayload: MAX_MCP_BODY + 65536 });

app.on("upgrade", (req, socket, head) => {
  let pathname;
  try { pathname = new URL(req.url || "/", "https://duodeck.megawebs.com").pathname; } catch { socket.destroy(); return; }
  if (pathname !== "/relay/host") {
    socket.destroy();
    return;
  }
  wss.handleUpgrade(req, socket, head, (ws) => {
    let registeredHash = null;
    let registeredUserId = null;
    ws.on("message", (data) => {
      let msg;
      try { msg = JSON.parse(data.toString("utf8")); } catch { return; }
      if (msg?.type === "hello") {
        const hash = String(msg.tokenHash || "").toLowerCase();
        if (!/^[0-9a-f]{64}$/.test(hash)) {
          ws.close(1008, "Invalid tokenHash");
          return;
        }
        const prev = hostsByHash.get(hash);
        if (prev && prev !== ws) {
          try { prev.close(4000, "Replaced by newer connection"); } catch {}
        }
        registeredHash = hash;
        hostsByHash.set(hash, ws);
        if (typeof msg.userId === "string" && msg.userId.trim()) {
          registeredUserId = msg.userId.trim();
          hostsByUserId.set(registeredUserId, ws);
        }
        return;
      }
      if (msg?.type === "rpc-result" && typeof msg.id === "string") {
        const pending = pendingRPC.get(msg.id);
        if (pending && (pending.hash === registeredHash || (registeredUserId && pending.hash === `user:${registeredUserId}`))) {
          clearTimeout(pending.timer);
          pendingRPC.delete(msg.id);
          pending.resolve(msg.body);
        }
      }
    });
    ws.on("close", () => {
      if (registeredUserId && hostsByUserId.get(registeredUserId) === ws) {
        hostsByUserId.delete(registeredUserId);
      }
      if (registeredHash && hostsByHash.get(registeredHash) === ws) {
        hostsByHash.delete(registeredHash);
        for (const [id, pending] of pendingRPC.entries()) {
          if (pending.hash === registeredHash || (registeredUserId && pending.hash === `user:${registeredUserId}`)) {
            clearTimeout(pending.timer);
            pendingRPC.delete(id);
            pending.resolve({
              jsonrpc: "2.0",
              id: null,
              error: { code: -32001, message: "Your Mac went offline during the request." },
            });
          }
        }
      }
    });
    ws.on("error", () => {});
  });
});

app.listen(port,host,()=>console.log(JSON.stringify({event:"duodeck-site-listening",host,port,version})));
const shutdown=()=>{
  for (const ws of hostsByHash.values()) { try { ws.close(); } catch {} }
  app.close(()=>process.exit(0));
};
process.on("SIGINT",shutdown);process.on("SIGTERM",shutdown);
