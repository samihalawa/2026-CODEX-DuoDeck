import { test, before, after } from "node:test";
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import net from "node:net";
import http from "node:http";

let child;
let authFixture;
const oauthFixtureToken = "fixture-oauth-bearer-for-discovery";
let origin;
const limit = 15_000;
async function unusedPort() {
  return new Promise((resolve,reject)=>{
    const s=net.createServer();
    s.on("error",reject);
    s.listen(0,"127.0.0.1",()=> {const p=s.address().port;s.close(()=>resolve(p));});
  });
}
before(async()=>{
  authFixture = http.createServer((req, res) => {
    if (req.url !== "/api/auth/oauth2/userinfo" || req.headers.authorization !== "Bearer " + oauthFixtureToken) {
      res.writeHead(401).end();
      return;
    }
    res.writeHead(200, { "Content-Type": "application/json" });
    res.end(JSON.stringify({ sub: "oauth-discovery-account" }));
  });
  await new Promise(resolve => authFixture.listen(0, "127.0.0.1", resolve));
  const port=await unusedPort();
  origin="http://127.0.0.1:"+port;
  child=spawn(process.execPath,["server.mjs"],{cwd: new URL("..",import.meta.url),env:{...process.env,PORT:String(port),HOST:"127.0.0.1",SOURCE_COMMIT:"web-cache-test",MEGAWEBS_AUTH_BASE_URL:"http://127.0.0.1:"+authFixture.address().port},stdio:"ignore"});
  let ready=false;
  for(let i=0;i<100;i++){
    if(child.exitCode!==null)break;
    try{const r=await fetch(origin+"/api/health");if(r.ok){ready=true;break;}}catch{}
    await new Promise(done=>setTimeout(done,100));
  }
  assert.ok(ready,"DuoDeck web server must start and pass health check within 10 seconds");
},{timeout:limit});
after(()=>{ child?.kill("SIGTERM"); authFixture?.close(); });

test("health supplies actual product identity and no secrets",async()=>{
  const response=await fetch(origin+"/api/health");
  assert.equal(response.status,200);
  const body=await response.json();
  assert.equal(body.status,"ok");assert.equal(body.product,"DuoDeck");
  assert.equal(body.version,"1.5.5");assert.equal(body.commit,"web-cache-test");
  assert.equal(body.sourceCommit,"web-cache-test");
  assert.equal("token" in body,false);
  assert.equal(response.headers.get("cache-control"),"no-store");
});

test("MCP relay returns offline error, 405 on GET, 200 on DELETE, and round-trips over WebSocket",async()=>{
  const crypto = await import("node:crypto");
  const { WebSocket } = await import("ws");
  const token = "test_token_1234567890_abcdef1234567890";
  const tokenHash = crypto.createHash("sha256").update(token).digest("hex");

  // GET -> 405, DELETE -> 200
  const getRes = await fetch(origin + "/mcp/" + token);
  assert.equal(getRes.status, 405);
  const delRes = await fetch(origin + "/mcp/" + token, { method: "DELETE" });
  assert.equal(delRes.status, 200);

  // Offline Mac -> JSON-RPC -32001
  const offRes = await fetch(origin + "/mcp/" + token, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/list" }),
  });
  assert.equal(offRes.status, 200);
  const offBody = await offRes.json();
  assert.equal(offBody.error?.code, -32001);

  // Connect fake host socket
  const wsURL = origin.replace("http://", "ws://") + "/relay/host";
  const ws = new WebSocket(wsURL);
  await new Promise((resolve, reject) => {
    ws.once("open", resolve);
    ws.once("error", reject);
  });
  ws.send(JSON.stringify({ type: "hello", hostId: "test-mac", tokenHash, version: "1.5.0" }));
  await new Promise((r) => setTimeout(r, 80));

  ws.on("message", (raw) => {
    const msg = JSON.parse(raw.toString("utf8"));
    if (msg.type === "rpc") {
      assert.equal(msg.token, token);
      const toolCall = msg.body.method === "tools/call";
      if (toolCall) assert.equal(msg.body.params.name, "preview_frame");
      ws.send(JSON.stringify({
        type: "rpc-result",
        id: msg.id,
        body: { jsonrpc: "2.0", id: msg.body.id, result: toolCall ? { content: [{ type: "image", mimeType: "image/jpeg", data: "fixture" }] } : { tools: [{ name: "screenshot" }] } },
      }));
    }
  });

  // Path-token call
  const liveRes = await fetch(origin + "/mcp/" + token, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ jsonrpc: "2.0", id: 2, method: "tools/list" }),
  });
  assert.equal(liveRes.status, 200);
  const liveBody = await liveRes.json();
  assert.deepEqual(liveBody.result?.tools.map(tool => tool.name), ["screenshot", "open_desktop", "desktop_frame", "desktop_stream"]);
  const desktop = liveBody.result.tools.find(tool => tool.name === "open_desktop");
  assert.equal(desktop._meta["openai/outputTemplate"], desktop._meta.ui.resourceUri);
  assert.deepEqual(liveBody.result.tools.find(tool => tool.name === "desktop_frame")._meta.ui.visibility, ["app"]);
  for (const name of ["desktop_frame", "desktop_stream"]) {
    const viewerTool = liveBody.result.tools.find(tool => tool.name === name);
    assert.deepEqual(viewerTool._meta.ui, { visibility: ["app"] });
    assert.equal(viewerTool._meta["openai/widgetAccessible"], true);
    assert.equal(viewerTool._meta["openai/visibility"], "private");
    assert.equal(viewerTool.outputSchema.type, "object");
  }
  async function rpc(method, params) {
    const response = await fetch(origin + "/mcp/" + token, {
      method: "POST",
      body: JSON.stringify({ jsonrpc: "2.0", id: 8, method, params }),
    });
    return (await response.json()).result;
  }
  const resource = await rpc("resources/read", { uri: desktop._meta.ui.resourceUri });
  assert.equal(resource.contents[0].mimeType, "text/html;profile=mcp-app");
  assert.match(resource.contents[0].text, /ui\/initialize/);
  assert.match(resource.contents[0].text, /desktop_frame/);
  assert.match(resource.contents[0].text, /desktop_stream/);
  assert.match(resource.contents[0].text, /startInitialPlayback/);
  assert.match(resource.contents[0].text, /openai:set_globals/);
  const legacyViewer = await rpc("resources/read", { uri: "ui://duodeck/desktop.html" });
  assert.equal(legacyViewer.contents[0].uri, "ui://duodeck/desktop.html");
  assert.deepEqual(resource.contents[0]._meta.ui.csp.connectDomains, ["https://duodeck.megawebs.com"]);
  assert.deepEqual(resource.contents[0]._meta.ui.csp.resourceDomains, ["https://duodeck.megawebs.com"]);
  assert.equal((await rpc("tools/call", { name: "desktop_frame" })).content[0].mimeType, "image/jpeg");

  // Bearer token call
  const bearerRes = await fetch(origin + "/mcp", {
    method: "POST",
    headers: { "Content-Type": "application/json", Authorization: "Bearer " + token },
    body: JSON.stringify({ jsonrpc: "2.0", id: 3, method: "tools/list" }),
  });
  assert.equal(bearerRes.status, 200);
  const bearerBody = await bearerRes.json();
  assert.equal(bearerBody.id, 3);

  ws.close();
});
test("homepage has distinct brand and real claims",async()=>{
  const r=await fetch(origin+"/");
  assert.equal(r.status,200);
  assert.match(r.headers.get("content-type"),/text\/html/);
  const body=await r.text();
  assert.match(body,/<title>DuoDeck/);
  assert.match(body,/Control your Mac from your iPhone or iPad/);
  assert.match(body,/>Download for Mac</);
  assert.match(body,/>Get the iPhone and iPad App</);
  assert.match(body,/https:\/\/apps\.apple\.com\/app\/id6816359860/);
  assert.match(body,/Get DuoDeck on both devices/);
  assert.match(body,/AI agents &amp; MCP/);
  assert.match(body,/href="\/styles\.css\?v=web-cache-test"/);
  assert.match(body,/src="\/app\.js\?v=web-cache-test"/);
  assert.match(body,/application\/ld\+json/);
  assert.match(body,/og-image\.png/);
  assert.equal(r.headers.get("cache-control"),"no-cache");
  assert.equal(body.includes("__ASSET_VERSION__"),false);
  assert.match(body,/releases\/latest\/download\/DuoDeck-Host-macOS\.dmg/);
  assert.match(body,/auth\.megawebs\.com\/authorize\?app=duodeck/);
  assert.match(body,/<meta name="theme-color" content="#ffffff" media="\(prefers-color-scheme: light\)">/);
  assert.match(body,/<meta name="theme-color" content="#000000" media="\(prefers-color-scheme: dark\)">/);
  for (const banned of [/Floating Keyboard/i,/\bPro\b/,/themeToggle/,/id="plans"/,/SwiftUI/,/466.678/,/40 pt/,/120Hz/i,/Remote Access/i,/Speed</,/Reset preview/i])
    assert.doesNotMatch(body,banned);
});
test("real published icon and og image are available",async()=>{
  for (const asset of ["/icon.png", "/og-image.png"]) {
    const r=await fetch(origin+asset);
    assert.equal(r.status,200);
    assert.equal(r.headers.get("content-type"),"image/png");
    const b=Buffer.from(await r.arrayBuffer());
    assert.equal(b.subarray(1,4).toString(),"PNG");
  }
});
test("web controls are real runnable JavaScript",async()=>{
  const r=await fetch(origin+"/app.js");assert.equal(r.status,200);
  const text=await r.text();
  assert.match(text,/aria-selected/);
  assert.match(text,/mcpTabs\.addEventListener/);
  assert.match(text,/aria-expanded/);
});
test("stylesheet uses the design tokens, its breakpoints and no stray effects",async()=>{
  const r=await fetch(origin+"/styles.css");assert.equal(r.status,200);
  const css=await r.text();
  for (const bp of ["640px","900px","1024px"]) assert.match(css,new RegExp("@media \\(min-width: "+bp+"\\)"));
  assert.match(css,/--layout-web-max: 1200px/);
  assert.match(css,/@media \(prefers-color-scheme: dark\)/);
  assert.match(css,/@media \(prefers-reduced-motion: reduce\)/);
  assert.match(css,/--ng-separator-opaque/);
  assert.doesNotMatch(css,/box-shadow/);
  assert.doesNotMatch(css,/transform/);
  assert.doesNotMatch(css,/data-theme/);
  const blurRules=css.match(/[^{}]+\{[^}]*backdrop-filter:\s*blur[^}]*\}/g)||[];
  assert.ok(blurRules.length>0);
  for (const rule of blurRules) assert.match(rule.split("{")[0],/\.menu|\.consent-banner/);
});
test("not found page uses the site stylesheet",async()=>{
  const r=await fetch(origin+"/no-such-page");
  assert.equal(r.status,404);
  const body=await r.text();
  assert.match(body,/href="\/styles\.css\?v=web-cache-test"/);
  assert.match(body,/class="site-header"/);
  assert.doesNotMatch(body,/style="/);
});
test("privacy, terms and support are readable, accurate and linked",async()=>{
  for(const path of ["/privacy","/terms","/support"]){
    const r=await fetch(origin+path);assert.equal(r.status,200);
    const body=await r.text();
    assert.match(body,/DuoDeck/);
    assert.match(body,/Agents AI Ltd/);
    assert.match(body,/href="\/"/);
    assert.equal(body.includes("__ASSET_VERSION__"),false);
  }
});
test("security response headers prevent embedding and sniffing",async()=>{
  const r=await fetch(origin+"/");
  assert.equal(r.headers.get("x-frame-options"),"DENY");
  assert.equal(r.headers.get("x-content-type-options"),"nosniff");
  assert.match(r.headers.get("content-security-policy"),/frame-ancestors 'none'/);
  assert.match(r.headers.get("content-security-policy"),/https:\/\/auth\.megawebs\.com/);
});
test("rejects writes and unknown assets",async()=>{
  assert.equal((await fetch(origin+"/",{method:"POST"})).status,405);
  assert.equal((await fetch(origin+"/does-not-exist.js")).status,404);
});
test("HEAD requests return metadata without payload",async()=>{
  const r=await fetch(origin+"/",{method:"HEAD"});
  assert.equal(r.status,200);
  assert.equal((await r.text()).length,0);
});
test("robots and sitemap routes use correct origin",async()=>{
  const robots=await (await fetch(origin+"/robots.txt")).text();
  assert.match(robots,/duodeck\.megawebs\.com\/sitemap\.xml/);
  const sitemap=await (await fetch(origin+"/sitemap.xml")).text();
  assert.match(sitemap,/https:\/\/duodeck\.megawebs\.com\//);
  assert.match(sitemap,/https:\/\/duodeck\.megawebs\.com\/support/);
});
test("manifest and MCP discovery endpoints return valid JSON",async()=>{
  const manifest=await fetch(origin+"/site.webmanifest");
  assert.equal(manifest.status,200);
  const m=await manifest.json();
  assert.equal(m.name,"DuoDeck");
  const disc=await fetch(origin+"/.well-known/mcp.json");
  assert.equal(disc.status,200);
  const d=await disc.json();
  assert.equal(d.name,"duodeck");
  assert.equal(d.transport,"streamable-http");
  const prm=await fetch(origin+"/.well-known/oauth-protected-resource");
  assert.equal(prm.status,200);
  const p=await prm.json();
  assert.equal(p.resource,"https://duodeck.megawebs.com/mcp");
  assert.deepEqual(p.authorization_servers,["http://127.0.0.1:"+authFixture.address().port+"/api/auth"]);
  assert.deepEqual(p.scopes_supported,["openid","profile","email","offline_access"]);
  const unauth=await fetch(origin+"/mcp",{method:"POST",headers:{"Content-Type":"application/json"},body:JSON.stringify({jsonrpc:"2.0",id:1,method:"ping"})});
  assert.equal(unauth.status,401);
  assert.match(unauth.headers.get("www-authenticate")||"",/oauth-protected-resource/);
});

test("OAuth clients receive relay discovery even with their Mac online", async () => {
  const { WebSocket } = await import("ws");
  const { createHash } = await import("node:crypto");
  const ws = new WebSocket(origin.replace("http:", "ws:") + "/relay/host");
  await new Promise((resolve, reject) => { ws.once("open", resolve); ws.once("error", reject); });
  let forwarded = 0;
  ws.on("message", raw => {
    const rpc = JSON.parse(raw);
    forwarded += 1;
    ws.send(JSON.stringify({ type: "rpc-result", id: rpc.id,
      body: { jsonrpc: "2.0", id: null, error: { code: -32000, message: "Unauthorized" } } }));
  });
  ws.send(JSON.stringify({
    type: "hello", hostId: "oauth-discovery-fixture", oauthToken: oauthFixtureToken,
    tokenHash: createHash("sha256").update("oauth-discovery-mac-token").digest("hex"),
  }));
  await new Promise(resolve => setTimeout(resolve, 100));
  const call = (id, method, params = {}) => fetch(origin + "/mcp", {
    method: "POST", headers: { "Content-Type": "application/json", Authorization: "Bearer " + oauthFixtureToken },
    body: JSON.stringify({ jsonrpc: "2.0", id, method, params }),
  });
  try {
    const opened = await (await call(1, "tools/call", { name: "open_desktop" })).json();
    assert.equal(opened.result.content[0].text, "Desktop view opened.");
    assert.deepEqual(opened.result.structuredContent, { macOnline: true });
    const init = await (await call("oauth-init", "initialize", { protocolVersion: "2025-11-25" })).json();
    assert.equal(init.id, "oauth-init");
    assert.equal(init.result.protocolVersion, "2025-11-25");
    assert.deepEqual(init.result.capabilities.resources, {});
    assert.equal((await call(undefined, "notifications/initialized")).status, 202);
    const tools = await (await call(2, "tools/list")).json();
    assert.ok(tools.result.tools.some(tool => tool.name === "open_desktop"));
    assert.equal(forwarded, 0);
  } finally {
    ws.close();
  }
});

test("desktop_stream issues short-lived lease and streams continuous MJPEG frames with cancellation",async()=>{
  const crypto = await import("node:crypto");
  const { WebSocket } = await import("ws");
  const token = "stream_test_token_1234567890_abcdef";
  const tokenHash = crypto.createHash("sha256").update(token).digest("hex");

  // Unauthenticated stream request must be rejected
  assert.equal((await fetch(origin + "/mcp/stream", { method: "POST" })).status, 401);
  assert.equal((await fetch(origin + "/mcp/stream", { method: "POST", headers: { "X-DuoDeck-Stream-Lease": "invalid_lease_value_12345" } })).status, 401);

  const wsURL = origin.replace("http://", "ws://") + "/relay/host";
  const ws = new WebSocket(wsURL);
  await new Promise((resolve, reject) => { ws.once("open", resolve); ws.once("error", reject); });
  ws.send(JSON.stringify({ type: "hello", hostId: "stream-mac", tokenHash, version: "1.5.5" }));
  await new Promise((r) => setTimeout(r, 80));

  let seq = 0;
  let stoppedOnHost = false;
  const fakeJpeg = Buffer.from([0xff, 0xd8, 0xff, 0xe0, 0x00, 0x10, 0x4a, 0x46, 0x49, 0x46, 0xff, 0xd9]);
  ws.on("message", (raw) => {
    const msg = JSON.parse(raw.toString("utf8"));
    if (msg.type !== "rpc") return;
    const name = msg.body?.params?.name;
    if (name === "preview_stream_start") {
      ws.send(JSON.stringify({ type: "rpc-result", id: msg.id, body: {
        jsonrpc: "2.0", id: msg.body.id, result: { content: [{ type: "text", text: "ok" }], structuredContent: { active: true, sequence: seq }, isError: false },
      } }));
    } else if (name === "preview_stream_next") {
      seq += 1;
      ws.send(JSON.stringify({ type: "rpc-result", id: msg.id, body: {
        jsonrpc: "2.0", id: msg.body.id, result: {
          content: [{ type: "image", mimeType: "image/jpeg", data: fakeJpeg.toString("base64") }],
          structuredContent: { sequence: seq, width: 1280, height: 800, pointer: { x: 0.25 * seq, y: 0.5 } },
          isError: false,
        },
      } }));
    } else if (name === "preview_stream_stop") {
      stoppedOnHost = true;
      ws.send(JSON.stringify({ type: "rpc-result", id: msg.id, body: {
        jsonrpc: "2.0", id: msg.body.id, result: { content: [{ type: "text", text: "stopped" }], structuredContent: { active: false }, isError: false },
      } }));
    }
  });

  const startRes = await fetch(origin + "/mcp/" + token, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ jsonrpc: "2.0", id: 10, method: "tools/call", params: { name: "desktop_stream", arguments: { action: "start" } } }),
  });
  assert.equal(startRes.status, 200);
  const startBody = await startRes.json();
  const openRes = await fetch(origin + "/mcp/" + token, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ jsonrpc: "2.0", id: 11, method: "tools/call", params: { name: "open_desktop" } }),
  });
  const openBody = await openRes.json();
  assert.deepEqual(openBody.result.structuredContent, { macOnline: true });
  const { streamUrl, lease } = openBody.result._meta.desktopPlayback;
  assert.notEqual(lease, startBody.result.structuredContent.lease);
  assert.equal(JSON.stringify(openBody.result.content).includes(lease), false);
  assert.ok(lease && lease.length >= 16);
  assert.equal(streamUrl, origin + "/mcp/stream");
  assert.equal(streamUrl.includes(lease), false);
  assert.equal(streamUrl.includes(token), false);

  const ac = new AbortController();
  const streamRes = await fetch(streamUrl, {
    method: "POST",
    headers: { Accept: "application/octet-stream", "X-DuoDeck-Stream-Lease": lease },
    signal: ac.signal,
  });
  assert.equal(streamRes.status, 200);
  assert.equal(streamRes.headers.get("content-type"), "application/octet-stream");

  const reader = streamRes.body.getReader();
  let collected = "";
  let framesRead = 0;
  while (framesRead < 2) {
    const { value, done } = await reader.read();
    if (done) break;
    collected += Buffer.from(value).toString("latin1");
    framesRead = (collected.match(/--duodeckframe/g) || []).length;
  }
  assert.ok(framesRead >= 2, "Expected at least 2 continuous MJPEG frames");
  assert.match(collected, /Content-Type: image\/jpeg/);
  assert.match(collected, /X-Pointer-X: 0\.25/);

  ac.abort();
  await new Promise((r) => setTimeout(r, 120));
  assert.equal(stoppedOnHost, true, "Aborting stream must cancel capture on the Mac host");
  ws.close();
});
