import http from "node:http";
import crypto from "node:crypto";
import { readFile, stat } from "node:fs/promises";
import { dirname, extname, join, resolve, sep } from "node:path";
import { fileURLToPath } from "node:url";
import { WebSocketServer } from "ws";

const root = resolve(dirname(fileURLToPath(import.meta.url)), "public");
const port = Number(process.env.PORT || 3000);
const host = process.env.HOST || "0.0.0.0";
const version = process.env.DUODECK_VERSION || "1.5.5";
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
const streamLeases = new Map();  // sha256Hex(lease) -> { routeKey, token, expiresAt, hostWs }
const activeStreams = new Map(); // routeKey -> { abort, token }
const STREAM_LEASE_TTL_MS = 60_000;
const MAX_STREAM_LEASES = 64;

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

const oauthTokenCache = new Map(); // sha256(token) -> { user, exp }

async function verifyOpaqueOAuthToken(token) {
  const key = sha256Hex(token);
  const cached = oauthTokenCache.get(key);
  if (cached && cached.exp > Date.now()) return cached.user;
  try {
    const res = await fetch(`${AUTH_BASE}/api/auth/oauth2/userinfo`, {
      headers: { Authorization: `Bearer ${token}` },
      signal: AbortSignal.timeout(6000),
    });
    if (res.ok) {
      const data = await res.json();
      const userId = String(data?.sub || data?.id || "").trim();
      if (userId) {
        const user = { userId, email: String(data?.email || "") };
        oauthTokenCache.set(key, { user, exp: Date.now() + 60_000 });
        return user;
      }
    }
  } catch {}
  try {
    const res = await fetch(`${AUTH_BASE}/v1/me?app=duodeck`, {
      headers: { Authorization: `Bearer ${token}`, Accept: "application/json" },
      signal: AbortSignal.timeout(6000),
    });
    if (!res.ok) return null;
    const data = await res.json();
    const userId = data?.authenticated ? String(data?.user?.id || "").trim() : "";
    if (!userId) return null;
    const user = { userId, email: String(data?.user?.email || "") };
    oauthTokenCache.set(key, { user, exp: Date.now() + 60_000 });
    return user;
  } catch {
    return null;
  }
}

async function verifyOAuthToken(token) {
  const raw = String(token || "").trim();
  if (!raw) return null;
  if (raw.split(".").length === 3) return verifyOAuthJwt(raw);
  return verifyOpaqueOAuthToken(raw);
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
    scopes_supported: ["openid", "profile", "email", "offline_access"],
    bearer_methods_supported: ["header"],
  };
}

function oauthWwwAuthenticate(error = "invalid_token", description = "Sign in with Megawebs Account or provide your per-Mac token from DuoDeck Host.") {
  const clean = (s) => String(s).replace(/["\\]/g, "");
  return `Bearer resource_metadata="${PUBLIC_ORIGIN}/.well-known/oauth-protected-resource", scope="openid profile email", error="${clean(error)}", error_description="${clean(description)}"`;
}

const STATIC_MCP_INSTRUCTIONS = "Start with a screenshot if you need the current Mac view. Batch actions already decided in perform_steps. Its final image is the next view: read it directly and do not call screenshot, ask, or locate again for the same frame. Break a batch only when its next action depends on a new view. Tool receipts do not need a separate confirmation or chat update. Use open_desktop for a live preview in MCP Apps clients.";
const DESKTOP_UI = "ui://duodeck/desktop-v4.html";
const DESKTOP_UI_URIS = new Set([DESKTOP_UI, "ui://duodeck/desktop.html", "ui://duodeck/desktop-v2.html", "ui://duodeck/desktop-v3.html"]);
const DESKTOP_MIME = "text/html;profile=mcp-app";
const DESKTOP_RESOURCE = { uri: DESKTOP_UI, name: "DuoDeck Desktop", mimeType: DESKTOP_MIME };
const bundleOption = { type: "string", enum: ["", "com.google.antigravity", "com.apple.Safari", "com.google.Chrome", "com.openai.codex", "com.anthropic.claudefordesktop", "com.agentsai.duodeck.host"] };
const DESKTOP_TOOLS = [
  { name: "open_desktop", title: "DuoDeck Desktop", description: "Open a live read-only desktop preview beside the chat.",
    inputSchema: { type: "object", properties: {} },
    outputSchema: { type: "object", properties: { macOnline: { type: "boolean" } }, required: ["macOnline"] },
    annotations: { readOnlyHint: true },
    _meta: { ui: { resourceUri: DESKTOP_UI }, "openai/outputTemplate": DESKTOP_UI, "com.google.antigravity/ui": {
      entrypoints: [
        { type: "aux_pane", title: "DuoDeck Desktop" },
        { type: "global", title: "DuoDeck Desktop" },
      ],
    } } },
  { name: "desktop_frame", description: "Refresh the desktop preview from the paired Mac.",
    outputSchema: { type: "object", properties: { pointer: { type: "object", properties: {
      x: { type: "number", minimum: 0, maximum: 1 }, y: { type: "number", minimum: 0, maximum: 1 },
    }, required: ["x", "y"] } } },
    inputSchema: { type: "object", properties: { exclude_bundle_id: bundleOption } },
    annotations: { readOnlyHint: true },
    _meta: { ui: { visibility: ["app"] },
      "openai/widgetAccessible": true, "openai/visibility": "private" } },
  { name: "desktop_stream", description: "Start or stop a short-lived continuous desktop video stream lease.",
    outputSchema: { type: "object", properties: {
      streamUrl: { type: "string" }, lease: { type: "string" }, expiresInMs: { type: "integer" },
      active: { type: "boolean" },
    } },
    inputSchema: { type: "object", properties: {
      action: { type: "string", enum: ["start", "stop"] },
      lease: { type: "string" }, exclude_bundle_id: bundleOption,
    }, required: ["action"] },
    annotations: { readOnlyHint: true },
    _meta: { ui: { visibility: ["app"] },
      "openai/widgetAccessible": true, "openai/visibility": "private" } },
];
const STATIC_MCP_VERSIONS = new Set(["2025-06-18", "2025-11-25", "2025-03-26"]);
const BATCH_ACTIONS = ["click", "double_click", "right_click", "move", "drag", "scroll", "type_text", "press_keys", "wait", "fill_credential"];
const makeTool = (name, description, properties, required, title, readOnly, destructive, idempotent, openWorld) => ({
  name,
  title,
  description,
  inputSchema: { type: "object", properties: BATCH_ACTIONS.includes(name) ? {
    ...properties, screenshot: { type: "boolean", description: "Include the next screenshot in the same response." },
  } : properties, required },
  annotations: { title, readOnlyHint: readOnly, destructiveHint: destructive, idempotentHint: idempotent, openWorldHint: openWorld },
});
const STATIC_MCP_TOOLS = [
  makeTool("get_playbook", "Read the authorized profile’s procedures and saved credential aliases.", {}, [], "Read Assistant Playbook", true, false, true, false),
  makeTool("fill_credential", "Fill an approved focused password field using a saved playbook alias.", {
    alias: { type: "string" },
  }, ["alias"], "Fill Saved Credential", false, false, false, false),
  makeTool("perform_steps", "Run ordered GUI actions in one request. Use only for steps that can be chosen from the current view. Stops on failure. Returns a fresh screenshot by default.", {
    steps: { type: "array", minItems: 1, maxItems: 32, items: { type: "object", required: ["action"], properties: {
      action: { type: "string", enum: BATCH_ACTIONS },
      x: { type: "number" }, y: { type: "number" },
      from_x: { type: "number" }, from_y: { type: "number" },
      to_x: { type: "number" }, to_y: { type: "number" },
      dx: { type: "number" }, dy: { type: "number" },
      button: { type: "string", enum: ["left", "right"] }, count: { type: "integer" },
      alias: { type: "string" }, text: { type: "string" }, keys: { type: "string" }, seconds: { type: "number" },
    } } },
    frontmost_bundle_id: { type: "string", description: "Abort before any step if this app is not in the foreground." },
    require_secure_field: { type: "boolean", description: "Require a focused secure text field before each step. Requires frontmost_bundle_id." },
    screenshot: { type: "boolean", default: true },
    display_id: { type: "integer" },
    settle_seconds: { type: "number", minimum: 0.05, maximum: 2 },
  }, ["steps"], "Run Ordered Mac UI Steps", false, true, false, true),
  makeTool("screenshot", "Capture the Mac screen as JPEG and return its pixel dimensions.", {
    display_id: { type: "integer", description: "Optional display ID from screen_info." },
  }, [], "Capture Mac Screenshot", true, false, true, false),
  makeTool("click", "Left-click or right-click at screenshot pixel coordinates.", {
    x: { type: "number", description: "Horizontal pixel coordinate in the latest screenshot." },
    y: { type: "number", description: "Vertical pixel coordinate in the latest screenshot." },
    button: { type: "string", enum: ["left", "right"], description: "Mouse button (default: left)." },
    count: { type: "integer", minimum: 1, maximum: 3, description: "Click count (1-3)." },
  }, ["x", "y"], "Click Screen Coordinates", false, true, false, true),
  makeTool("double_click", "Double-click at screenshot pixel coordinates.", {
    x: { type: "number", description: "Horizontal pixel coordinate." },
    y: { type: "number", description: "Vertical pixel coordinate." },
  }, ["x", "y"], "Double-Click Coordinates", false, true, false, true),
  makeTool("right_click", "Right-click at screenshot pixel coordinates to open a context menu.", {
    x: { type: "number", description: "Horizontal pixel coordinate." },
    y: { type: "number", description: "Vertical pixel coordinate." },
  }, ["x", "y"], "Right-Click Coordinates", false, true, false, true),
  makeTool("move", "Move the pointer to screenshot pixel coordinates without clicking.", {
    x: { type: "number", description: "Horizontal pixel coordinate." },
    y: { type: "number", description: "Vertical pixel coordinate." },
  }, ["x", "y"], "Move Pointer", false, false, true, false),
  makeTool("drag", "Drag smoothly from (from_x, from_y) to (to_x, to_y) in screenshot pixels.", {
    from_x: { type: "number", description: "Start X pixel coordinate." },
    from_y: { type: "number", description: "Start Y pixel coordinate." },
    to_x: { type: "number", description: "End X pixel coordinate." },
    to_y: { type: "number", description: "End Y pixel coordinate." },
  }, ["from_x", "from_y", "to_x", "to_y"], "Drag Between Coordinates", false, true, false, true),
  makeTool("scroll", "Scroll at optional screenshot pixel coordinates.", {
    x: { type: "number", description: "Optional X pixel coordinate to scroll at." },
    y: { type: "number", description: "Optional Y pixel coordinate to scroll at." },
    dx: { type: "number", description: "Horizontal scroll delta." },
    dy: { type: "number", description: "Vertical scroll delta (negative scrolls down)." },
  }, ["dy"], "Scroll Screen", false, false, false, false),
  makeTool("type_text", "Type Unicode text into the focused field. For secure fields that reject Unicode events, use physical key chords in perform_steps.", {
    text: { type: "string", description: "Unicode text to type." },
  }, ["text"], "Type Text", false, true, false, true),
  makeTool("press_keys", "Press a key chord such as 'cmd+space', 'enter', 'cmd+shift+4', or 'esc'.", {
    keys: { type: "string", description: "Key name or '+'-joined chord." },
  }, ["keys"], "Press Key Chord", false, true, false, true),
  makeTool("wait", "Pause briefly in seconds (0.05 to 30) while the UI updates.", {
    seconds: { type: "number", minimum: 0.05, maximum: 30, description: "Seconds to wait." },
  }, ["seconds"], "Wait for UI", true, false, true, false),
  makeTool("screen_info", "Inspect online displays, lock state, frontmost app, and Accessibility status.", {}, [], "Get Screen & Host Info", true, false, true, false),
  makeTool("act", "Run the built-in visual GUI agent loop to achieve a natural-language goal on this Mac.", {
    instruction: { type: "string", description: "Clear goal for the Mac visual agent." },
  }, ["instruction"], "Run Visual GUI Goal", false, true, false, true),
  makeTool("ask", "Answer a question about what is currently visible on the Mac screen.", {
    display_id: { type: "integer", description: "Optional online display ID from screenshot or screen_info." },
    question: { type: "string", description: "Question about the current screen." },
  }, ["question"], "Ask About Screen", true, false, true, false),
  makeTool("locate", "Locate a UI element on the current Mac screen and return its pixel center (x, y).", {
    display_id: { type: "integer", description: "Optional online display ID from screenshot or screen_info." },
    description: { type: "string", description: "Visual description of the target element." },
  }, ["description"], "Locate UI Element", true, false, true, false),
];

function handleStaticOAuthDiscovery(body, res) {
  const id = body?.id ?? null;
  const method = body?.method;
  if (method === "initialize") {
    const requested = body?.params?.protocolVersion || "2025-06-18";
    const protocolVersion = STATIC_MCP_VERSIONS.has(requested) ? requested : "2025-06-18";
    sendJson(res, 200, {
      jsonrpc: "2.0",
      id,
      result: {
        protocolVersion,
        capabilities: { tools: { listChanged: false }, resources: {} },
        serverInfo: { name: "duodeck-host", version },
        instructions: STATIC_MCP_INSTRUCTIONS,
      },
    });
    return true;
  }
  if (method === "notifications/initialized" || method === "notifications/cancelled") {
    res.writeHead(202, { "Cache-Control": "no-store" });
    res.end();
    return true;
  }
  if (method === "ping") {
    sendJson(res, 200, { jsonrpc: "2.0", id, result: {} });
    return true;
  }
  if (method === "tools/list") {
    sendJson(res, 200, { jsonrpc: "2.0", id, result: { tools: [...STATIC_MCP_TOOLS, ...DESKTOP_TOOLS] } });
    return true;
  }
  return false;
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
    if (!ws && pathname === "/mcp") {
      oauthUser = await verifyOpaqueOAuthToken(token);
      if (oauthUser?.userId) {
        routeKey = `user:${oauthUser.userId}`;
        ws = hostsByUserId.get(oauthUser.userId) || null;
      }
    }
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

  if (ws?.readyState === 1 || oauthUser?.userId) {
    const id = body?.id ?? null;
    const complete = result => sendJson(res, 200, { jsonrpc: "2.0", id, result });
    if (body?.method === "resources/list") {
      complete({ resources: [DESKTOP_RESOURCE] });
      return;
    }
    if (body?.method === "resources/read") {
      const uri = body.params?.uri;
      if (!DESKTOP_UI_URIS.has(uri)) {
        sendJson(res, 200, { jsonrpc: "2.0", id, error: { code: -32002, message: "Resource not found." } });
        return;
      }
      const html = await readFile(join(root, "desktop-view.html"), "utf8");
      complete({ contents: [{ ...DESKTOP_RESOURCE, uri, text: html,
        _meta: { ui: { csp: { resourceDomains: [PUBLIC_ORIGIN], connectDomains: [PUBLIC_ORIGIN] } } } }] });
      return;
    }
    if (body?.method === "tools/call" && body.params?.name === "open_desktop") {
      const macOnline = ws?.readyState === 1;
      complete({
        structuredContent: { macOnline },
        ...(macOnline ? { _meta: { desktopPlayback: issueDesktopLease(req, hash, token, ws, "") } } : {}),
        content: [{ type: "text", text: macOnline ? "Desktop view opened." : "Waiting for the paired Mac." }],
      });
      return;
    }
  }

  // The relay has already authenticated the OAuth client. Discovery describes
  // this HTTP endpoint and must not depend on the host accepting a desktop call.
  if (oauthUser && handleStaticOAuthDiscovery(body, res)) return;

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

  const tool = body?.method === "tools/call" ? body?.params?.name : null;
  const requestedBundle = body?.params?.arguments?.exclude_bundle_id;
  const excludedBundle = bundleOption.enum.includes(requestedBundle) ? requestedBundle : "";
  if (tool === "desktop_stream") {
    const args = body?.params?.arguments || {};
    const action = args.action;
    const id = body?.id ?? null;
    if (action === "stop") {
      const lHash = typeof args.lease === "string" && args.lease ? sha256Hex(args.lease) : null;
      if (lHash) {
        const entry = streamLeases.get(lHash);
        if (entry?.routeKey === hash) streamLeases.delete(lHash);
      }
      const active = activeStreams.get(hash);
      if (lHash && active?.leaseHash === lHash) active.abort();
      sendJson(res, 200, {
        jsonrpc: "2.0",
        id,
        result: { content: [{ type: "text", text: "Stream stopped." }], structuredContent: { active: false } },
      });
      return;
    }
    if (action === "start") {
      const startReply = await requestHostRpc(ws, hash, token, {
        jsonrpc: "2.0", id, method: "tools/call", params: { name: "preview_stream_start", arguments: { exclude_bundle_id: excludedBundle } },
      }, 15_000);
      if (!startReply || startReply.error || startReply.result?.isError) {
        sendJson(res, 200, startReply || {
          jsonrpc: "2.0", id, error: { code: -32001, message: "Could not start preview stream." },
        });
        return;
      }
      sendJson(res, 200, {
        jsonrpc: "2.0",
        id,
        result: {
          content: [{ type: "text", text: "Stream lease issued." }],
          structuredContent: issueDesktopLease(req, hash, token, ws, excludedBundle),
        },
      });
      return;
    }
    sendJson(res, 200, { jsonrpc: "2.0", id, error: { code: -32602, message: "Invalid desktop_stream action." } });
    return;
  }

  // These tools can wait for a local model to start and then process a screen image.
  const timeoutMs = tool === "act" ? 180_000 : (tool === "ask" || tool === "locate") ? 120_000 : 30_000;
  const forwarded = tool === "desktop_frame" ? { ...body, params: { name: "preview_frame", arguments: excludedBundle ? { exclude_bundle_id: excludedBundle } : {} } } : body;
  const reply = await requestHostRpc(ws, hash, token, forwarded, timeoutMs);
  if (reply === null || reply === undefined) {
    res.writeHead(202, { "Cache-Control": "no-store" });
    res.end();
    return;
  }
  if (body?.method === "initialize" && reply.result) {
    reply.result.capabilities = { ...reply.result.capabilities, resources: {} };
  } else if (body?.method === "tools/list" && Array.isArray(reply.result?.tools)) {
    reply.result.tools.push(...DESKTOP_TOOLS);
  }
  sendJson(res, 200, reply);
}

function requestOrigin(req) {
  const hostHeader = String(req.headers.host || "").trim();
  if (/^(127\.0\.0\.1|localhost)(:\d+)?$/i.test(hostHeader)) {
    return `http://${hostHeader}`;
  }
  return PUBLIC_ORIGIN;
}

function issueDesktopLease(req, hash, token, hostWs, excludedBundle) {
  pruneStreamLeases();
  const lease = crypto.randomBytes(24).toString("base64url");
  streamLeases.set(sha256Hex(lease), {
    routeKey: hash,
    token,
    expiresAt: Date.now() + STREAM_LEASE_TTL_MS,
    hostWs,
    excludedBundle,
  });
  return { streamUrl: `${requestOrigin(req)}/mcp/stream`, lease, expiresInMs: STREAM_LEASE_TTL_MS };
}

function pruneStreamLeases() {
  const now = Date.now();
  for (const [k, entry] of streamLeases.entries()) {
    if (entry.expiresAt <= now || entry.hostWs?.readyState !== 1) {
      streamLeases.delete(k);
    }
  }
  while (streamLeases.size >= MAX_STREAM_LEASES) {
    const oldestKey = streamLeases.keys().next().value;
    if (!oldestKey) break;
    streamLeases.delete(oldestKey);
  }
}

function requestHostRpc(ws, hash, token, body, timeoutMs) {
  const rpcId = crypto.randomUUID();
  return new Promise((resolve) => {
    const timer = setTimeout(() => {
      pendingRPC.delete(rpcId);
      resolve({
        jsonrpc: "2.0",
        id: body?.id ?? null,
        error: { code: -32003, message: "Mac host timed out responding to request." },
      });
    }, timeoutMs);
    pendingRPC.set(rpcId, { resolve, timer, hash });
    try {
      ws.send(JSON.stringify({ type: "rpc", id: rpcId, token, body }));
    } catch {
      clearTimeout(timer);
      pendingRPC.delete(rpcId);
      resolve({
        jsonrpc: "2.0",
        id: body?.id ?? null,
        error: { code: -32001, message: "Your Mac is offline or DuoDeck Host is not running" },
      });
    }
  });
}

function isRouteHostActive(routeKey, ws) {
  if (!ws || ws.readyState !== 1) return false;
  if (routeKey.startsWith("user:")) {
    return hostsByUserId.get(routeKey.slice(5)) === ws;
  }
  return hostsByHash.get(routeKey) === ws;
}

function cleanupHostStreams(routeKey) {
  const active = activeStreams.get(routeKey);
  if (active) active.abort();
  for (const [k, entry] of streamLeases.entries()) {
    if (entry.routeKey === routeKey) streamLeases.delete(k);
  }
}

async function handleDesktopStreamRequest(req, res) {
  if (req.method === "OPTIONS") {
    res.writeHead(204, {
      "Access-Control-Allow-Origin": "*",
      "Access-Control-Allow-Methods": "POST, OPTIONS",
      "Access-Control-Allow-Headers": "Content-Type, X-DuoDeck-Stream-Lease",
      "Cache-Control": "no-store",
    });
    res.end();
    return;
  }
  if (req.method !== "POST") {
    res.writeHead(405, { Allow: "POST, OPTIONS", "Cache-Control": "no-store" });
    res.end();
    return;
  }

  const lease = String(req.headers["x-duodeck-stream-lease"] || "").trim();
  if (lease.length < 16 || lease.length > 256) {
    res.writeHead(401, { "Cache-Control": "no-store", "Access-Control-Allow-Origin": "*" });
    res.end();
    return;
  }
  const leaseHash = sha256Hex(lease);
  const entry = streamLeases.get(leaseHash);
  if (!entry || entry.expiresAt <= Date.now() || !isRouteHostActive(entry.routeKey, entry.hostWs)) {
    if (entry) streamLeases.delete(leaseHash);
    res.writeHead(401, { "Cache-Control": "no-store", "Access-Control-Allow-Origin": "*" });
    res.end();
    return;
  }

  const { routeKey, token, hostWs, excludedBundle } = entry;
  streamLeases.delete(leaseHash);
  const previous = activeStreams.get(routeKey);
  if (previous) previous.abort();

  let closed = false;
  const streamToken = Symbol("stream");
  const abort = () => {
    if (closed) return;
    closed = true;
    const current = activeStreams.get(routeKey);
    if (current?.token === streamToken) {
      activeStreams.delete(routeKey);
      if (isRouteHostActive(routeKey, hostWs)) {
        requestHostRpc(hostWs, routeKey, token, {
          jsonrpc: "2.0", id: null, method: "tools/call", params: { name: "preview_stream_stop", arguments: {} },
        }, 5000).catch(() => {});
      }
    }
    if (!res.writableEnded) {
      try { res.end(); } catch {}
    }
  };

  activeStreams.set(routeKey, { abort, token: streamToken, leaseHash });
  req.on("close", abort);
  res.on("close", abort);

  // WebKit fetch rejects multipart/x-mixed-replace bodies. The viewer parses
  // the same frame boundaries itself, so it requests the raw byte stream.
  const rawFrames = req.headers.accept === "application/octet-stream";
  res.writeHead(200, {
    "Access-Control-Allow-Origin": "*",
    "Content-Type": rawFrames ? "application/octet-stream" : "multipart/x-mixed-replace; boundary=duodeckframe",
    Vary: "Accept",
    "Cache-Control": "no-store, no-cache, must-revalidate",
    "X-Accel-Buffering": "no",
  });

  let seq = 0;
  try {
    while (!closed && isRouteHostActive(routeKey, hostWs)) {
      const reply = await requestHostRpc(hostWs, routeKey, token, {
        jsonrpc: "2.0",
        id: null,
        method: "tools/call",
        params: { name: "preview_stream_next", arguments: { after_seq: seq, timeout_ms: 2000, exclude_bundle_id: excludedBundle } },
      }, 10_000);
      if (closed || !reply || reply.error || reply.result?.isError) break;

      const sc = reply.result?.structuredContent || {};
      if (typeof sc.sequence === "number" && sc.sequence > seq) {
        seq = sc.sequence;
      }
      const img = reply.result?.content?.find(
        (item) => item?.type === "image" && item?.mimeType === "image/jpeg" && typeof item?.data === "string"
      );
      if (!img || img.data.length > 6_000_000) continue;

      const jpeg = Buffer.from(img.data, "base64");
      let partHeaders = `--duodeckframe\r\nContent-Type: image/jpeg\r\nContent-Length: ${jpeg.byteLength}\r\n`;
      if (sc.pointer && Number.isFinite(sc.pointer.x) && Number.isFinite(sc.pointer.y)) {
        partHeaders += `X-Pointer-X: ${sc.pointer.x}\r\nX-Pointer-Y: ${sc.pointer.y}\r\n`;
      }
      partHeaders += "\r\n";

      const chunk = Buffer.concat([Buffer.from(partHeaders, "utf8"), jpeg, Buffer.from("\r\n", "utf8")]);
      if (!res.write(chunk)) {
        await new Promise(resolve => {
          const finish = () => {
            res.off("drain", finish);
            res.off("close", finish);
            resolve();
          };
          res.once("drain", finish);
          res.once("close", finish);
        });
      }
    }
  } finally {
    abort();
  }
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

  if (pathname === "/mcp/stream") {
    await handleDesktopStreamRequest(req, res);
    return;
  }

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
  if (pathname === "/.well-known/openai-apps-challenge") {
    const payload = Buffer.from("V4oG222lnR--KMEoBLYw2TbGKGPZlMe6aOivw7AOjic", "utf8");
    res.writeHead(200, { "Content-Type": "text/plain; charset=utf-8", "Content-Length": payload.byteLength, "Cache-Control": "no-store" });
    res.end(req.method === "HEAD" ? undefined : payload);
    return;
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
      toolsCount: STATIC_MCP_TOOLS.length,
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
        if (typeof msg.oauthToken === "string" && msg.oauthToken.trim()) {
          verifyOAuthToken(msg.oauthToken.trim()).then((verified) => {
            if (verified?.userId && ws.readyState === 1) {
              if (registeredUserId && registeredUserId !== verified.userId && hostsByUserId.get(registeredUserId) === ws) {
                hostsByUserId.delete(registeredUserId);
              }
              registeredUserId = verified.userId;
              hostsByUserId.set(registeredUserId, ws);
            }
          }).catch(() => {});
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
        cleanupHostStreams(`user:${registeredUserId}`);
      }
      if (registeredHash && hostsByHash.get(registeredHash) === ws) {
        hostsByHash.delete(registeredHash);
        cleanupHostStreams(registeredHash);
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
  for (const active of activeStreams.values()) { try { active.abort(); } catch {} }
  for (const ws of hostsByHash.values()) { try { ws.close(); } catch {} }
  app.close(()=>process.exit(0));
};
process.on("SIGINT",shutdown);process.on("SIGTERM",shutdown);
