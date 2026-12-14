import http from "node:http";
import { readFile, stat } from "node:fs/promises";
import { dirname, extname, join, resolve, sep } from "node:path";
import { fileURLToPath } from "node:url";

const root = resolve(dirname(fileURLToPath(import.meta.url)), "public");
const port = Number(process.env.PORT || 3000);
const host = process.env.HOST || "0.0.0.0";
const version = process.env.DUODECK_VERSION || "1.1.0";
const commit = process.env.SOURCE_COMMIT || process.env.GIT_COMMIT_SHA || "unpublished";
const assetVersion = encodeURIComponent(commit === "unpublished" ? version : commit);
const mime = Object.freeze({
  ".html":"text/html; charset=utf-8",".css":"text/css; charset=utf-8",".js":"text/javascript; charset=utf-8",
  ".png":"image/png",".svg":"image/svg+xml",".webp":"image/webp",".ico":"image/x-icon",
  ".woff2":"font/woff2",".txt":"text/plain; charset=utf-8",".xml":"application/xml; charset=utf-8",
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
  if(req.method !== "GET" && req.method !== "HEAD") {
    res.writeHead(405,{"Allow":"GET, HEAD"});res.end();return;
  }
  let pathname;
  try{pathname=new URL(req.url || "/", "https://duodeck.megawebs.com").pathname;}catch{res.writeHead(400);res.end();return;}
  if (pathname === "/blog" || pathname === "/blog/") {
    res.writeHead(302, { Location: "https://blog.megawebs.com/duodeck/", "Cache-Control": "no-cache" });
    res.end();
    return;
  }
  if(pathname==="/api/downloads"){
    const downloads=await currentDownloads();
    res.writeHead(200,{"Content-Type":"application/json; charset=utf-8","Cache-Control":"no-store"});
    res.end(req.method==="HEAD"?undefined:JSON.stringify(downloads));return;
  }
  if (pathname === "/api/health") {
    res.writeHead(200, { "Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store" });
    if (req.method !== "HEAD") {
      res.end(JSON.stringify({
        status: "ok",
        product: "DuoDeck",
        version,
        commit,
        sourceCommit: commit,
        uptimeSeconds: Math.round(process.uptime()),
      }));
    } else {
      res.end();
    }
    return;
  }
  if (pathname === "/robots.txt") {
    res.writeHead(200, { "Content-Type": "text/plain; charset=utf-8" });
    res.end(req.method === "HEAD" ? "" : "User-agent: *\nAllow: /\nSitemap: https://duodeck.megawebs.com/sitemap.xml\n");
    return;
  }
  if (pathname === "/sitemap.xml") {
    res.writeHead(200, { "Content-Type": "application/xml; charset=utf-8" });
    res.end(req.method === "HEAD" ? "" : '<?xml version="1.0" encoding="UTF-8"?><urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9"><url><loc>https://duodeck.megawebs.com/</loc><changefreq>weekly</changefreq><priority>1.0</priority></url><url><loc>https://duodeck.megawebs.com/support</loc><changefreq>monthly</changefreq><priority>0.8</priority></url><url><loc>https://duodeck.megawebs.com/privacy</loc><changefreq>monthly</changefreq><priority>0.5</priority></url><url><loc>https://duodeck.megawebs.com/terms</loc><changefreq>monthly</changefreq><priority>0.5</priority></url></urlset>');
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
app.listen(port,host,()=>console.log(JSON.stringify({event:"duodeck-site-listening",host,port,version})));
const shutdown=()=>app.close(()=>process.exit(0));
process.on("SIGINT",shutdown);process.on("SIGTERM",shutdown);
