(() => {
  "use strict";

  const CONSENT_KEY = "duodeck.consent.v1";
  const AUTH_BASE = "https://auth.megawebs.com";
  const POSTHOG_HOST = "https://posthog.megawebs.com";
  const POSTHOG_KEY = "phc_D6o2sxKaneoKCAxp8w8oQiD86Bm77AGMboe7DMK5Y8Y6";

  // Clear what earlier versions of this site stored: the theme toggle and the preview's state.
  try {
    localStorage.removeItem("duodeck.theme.v1");
    localStorage.removeItem("duodeck.preview.v1");
  } catch {}

  window.dataLayer = window.dataLayer || [];
  function pushDataLayer() {
    window.dataLayer.push(arguments);
  }
  pushDataLayer("consent", "default", {
    analytics_storage: "denied",
    ad_storage: "denied",
    ad_user_data: "denied",
    ad_personalization: "denied",
  });

  function consented() {
    try { return localStorage.getItem(CONSENT_KEY) === "accepted"; } catch { return false; }
  }

  let posthogLoaded = false;
  function loadPostHog() {
    if (posthogLoaded || window.posthog?.__SV) {
      if (window.posthog?.opt_in_capturing) window.posthog.opt_in_capturing();
      return;
    }
    posthogLoaded = true;
    const script = document.createElement("script");
    script.src = POSTHOG_HOST + "/static/array.js";
    script.async = true;
    script.onload = () => {
      if (!window.posthog || typeof window.posthog.init !== "function") return;
      window.posthog.init(POSTHOG_KEY, {
        api_host: POSTHOG_HOST,
        ui_host: POSTHOG_HOST,
        capture_pageview: true,
        capture_pageleave: true,
        capture_exceptions: true,
        autocapture: true,
        person_profiles: "identified_only",
        persistence: "localStorage+cookie",
      });
    };
    document.head.appendChild(script);
  }

  function track(eventName, props) {
    if (!consented()) return;
    pushDataLayer("event", eventName, props || {});
    if (window.posthog && typeof window.posthog.capture === "function") {
      window.posthog.capture(eventName, props || {});
    }
  }

  window.addEventListener("error", (event) => {
    if (consented() && window.posthog?.captureException) {
      window.posthog.captureException(event.error || new Error(event.message || "Script error"));
    }
  });
  window.addEventListener("unhandledrejection", (event) => {
    if (consented() && window.posthog?.captureException) {
      window.posthog.captureException(event.reason instanceof Error ? event.reason : new Error(String(event.reason)));
    }
  });

  // ConsentBanner: nothing is measured before a choice; the choice can be changed on the Privacy page.
  const consentBanner = document.getElementById("consentBanner");
  function applyConsent(choice) {
    try { localStorage.setItem(CONSENT_KEY, choice); } catch {}
    if (consentBanner) consentBanner.hidden = true;
    if (choice === "accepted") {
      pushDataLayer("consent", "update", { analytics_storage: "granted" });
      loadPostHog();
    } else {
      pushDataLayer("consent", "update", { analytics_storage: "denied" });
      if (window.posthog?.opt_out_capturing) window.posthog.opt_out_capturing();
    }
  }
  try {
    const saved = localStorage.getItem(CONSENT_KEY);
    if (saved === "accepted") applyConsent("accepted");
    else if (!saved && consentBanner) consentBanner.hidden = false;
  } catch {
    if (consentBanner) consentBanner.hidden = false;
  }
  document.getElementById("consentAccept")?.addEventListener("click", () => applyConsent("accepted"));
  document.getElementById("consentDecline")?.addEventListener("click", () => applyConsent("declined"));
  document.getElementById("manageConsent")?.addEventListener("click", () => {
    if (consentBanner) consentBanner.hidden = false;
  });

  // WebHeader menus: the menu button under 900 px and the account menu when signed in.
  function wireMenu(button, menu) {
    if (!button || !menu) return;
    const close = (focusButton) => {
      menu.hidden = true;
      button.setAttribute("aria-expanded", "false");
      if (focusButton) button.focus();
    };
    button.addEventListener("click", (event) => {
      event.stopPropagation();
      const open = menu.hidden;
      menu.hidden = !open;
      button.setAttribute("aria-expanded", String(open));
      if (open) menu.querySelector("a, button")?.focus();
    });
    menu.addEventListener("click", (event) => {
      if (event.target.closest("a, button")) close(false);
    });
    document.addEventListener("click", (event) => {
      if (!menu.hidden && !menu.contains(event.target)) close(false);
    });
    document.addEventListener("keydown", (event) => {
      if (event.key === "Escape" && !menu.hidden) close(true);
    });
  }
  wireMenu(document.querySelector(".menu-button"), document.getElementById("siteMenu"));

  // Sign In returns to the page it started from; signed in, it becomes the account's initials.
  const returnTo = window.location.origin + window.location.pathname;
  const signInURL = `${AUTH_BASE}/authorize?app=duodeck&redirect_uri=${encodeURIComponent(returnTo)}`;
  document.querySelectorAll("[data-signin]").forEach((link) => { link.href = signInURL; });

  function initials(user) {
    const source = (user?.name || user?.email || "").trim();
    const parts = source.split(/[\s@._-]+/).filter(Boolean);
    return ((parts[0]?.[0] || "") + (parts[1]?.[0] || "")).toUpperCase() || "•";
  }

  function showSignedIn(user) {
    const accountURL = `${AUTH_BASE}/account?app=duodeck`;
    const wideSignIn = document.querySelector(".head-right > [data-signin]");
    if (wideSignIn) {
      const wrap = document.createElement("div");
      wrap.className = "head-wide";
      wrap.style.position = "relative";
      wrap.innerHTML = '<button type="button" class="btn btn-icon account-button" aria-haspopup="true" aria-expanded="false" aria-controls="accountMenu"></button>'
        + '<div class="menu" id="accountMenu" hidden><a href=""></a><button type="button" class="danger">Sign Out</button></div>';
      const button = wrap.querySelector("button");
      button.textContent = initials(user);
      button.setAttribute("aria-label", `Account: ${user?.email || user?.name || "signed in"}`);
      const accountLink = wrap.querySelector("a");
      accountLink.href = accountURL;
      accountLink.textContent = "Account";
      wideSignIn.replaceWith(wrap);
      wireMenu(button, wrap.querySelector(".menu"));
    }
    const menuSignIn = document.querySelector("#siteMenu [data-signin]");
    if (menuSignIn) {
      const account = document.createElement("a");
      account.href = accountURL;
      account.textContent = "Account";
      const signOut = document.createElement("button");
      signOut.type = "button";
      signOut.className = "danger";
      signOut.textContent = "Sign Out";
      menuSignIn.replaceWith(account, signOut);
    }
    document.querySelectorAll(".menu .danger").forEach((button) => {
      button.addEventListener("click", async () => {
        try {
          await fetch(`${AUTH_BASE}/api/auth/sign-out`, {
            method: "POST",
            credentials: "include",
            headers: { "Content-Type": "application/json" },
            body: "{}",
          });
        } catch {}
        window.location.reload();
      });
    });
  }

  if (document.querySelector("[data-signin]")) {
    fetch(`${AUTH_BASE}/v1/me?app=duodeck`, { credentials: "include", headers: { Accept: "application/json" } })
      .then((res) => (res.ok ? res.json() : null))
      .then((state) => { if (state?.authenticated) showSignedIn(state.user); })
      .catch(() => {});
  }

  // Download for Mac: the installer link, checked against the latest release.
  const macButtons = document.querySelectorAll("[data-mac-download]");
  macButtons.forEach((button) => {
    button.addEventListener("click", () => track("duodeck_mac_download_click", { source: button.closest(".hero") ? "hero" : "download" }));
  });
  const downloadStatus = document.getElementById("downloadStatus");
  if (macButtons.length && downloadStatus) {
    fetch("/api/downloads")
      .then((res) => (res.ok ? res.json() : null))
      .then((data) => {
        if (data?.mac?.available && data.mac.url) {
          macButtons.forEach((button) => { button.href = data.mac.url; });
        } else if (data?.mac?.status === "pending") {
          downloadStatus.textContent = "A new version is on its way. Try again in a few minutes.";
          downloadStatus.hidden = false;
        }
      })
      .catch(() => {});
  }

  // Interactive MCP client snippet tabs
  const mcpTabs = document.getElementById("mcpTabs");
  const mcpSnippet = document.getElementById("mcpSnippet");
  const mcpCopy = document.getElementById("mcpCopy");
  if (!mcpTabs || !mcpSnippet) return;

  const snippets = {
    claude: 'claude mcp add --transport http duodeck https://duodeck.megawebs.com/mcp/<token>',
    cursor: '{\n  "mcpServers": {\n    "duodeck": {\n      "url": "https://duodeck.megawebs.com/mcp/<token>"\n    }\n  }\n}',
    codex: '[mcp_servers.duodeck]\nurl = "https://duodeck.megawebs.com/mcp/<token>"',
    midscene: 'DUODECK_MCP_URL="https://duodeck.megawebs.com/mcp/<token>" \\\n  npx -y @midscene/connect@1.20.1 serve packages/midscene-duodeck/duodeck.device.mjs',
  };

  let activeMcp = "claude";
  const tabButtons = Array.from(mcpTabs.querySelectorAll("button[data-mcp]"));

  function selectMcp(key, focus) {
    activeMcp = key;
    tabButtons.forEach((btn) => {
      const on = btn.dataset.mcp === key;
      btn.setAttribute("aria-selected", String(on));
      btn.tabIndex = on ? 0 : -1;
      if (on && focus) btn.focus();
    });
    const code = mcpSnippet.querySelector("code");
    if (code) code.textContent = snippets[key];
  }

  mcpTabs.addEventListener("click", (event) => {
    const btn = event.target.closest("button[data-mcp]");
    if (!btn) return;
    selectMcp(btn.dataset.mcp, false);
  });
  mcpTabs.addEventListener("keydown", (event) => {
    if (!["ArrowLeft", "ArrowRight"].includes(event.key)) return;
    event.preventDefault();
    const current = tabButtons.findIndex((b) => b.getAttribute("aria-selected") === "true");
    const step = event.key === "ArrowLeft" ? -1 : 1;
    selectMcp(tabButtons[(current + step + tabButtons.length) % tabButtons.length].dataset.mcp, true);
  });
  if (mcpCopy) {
    mcpCopy.addEventListener("click", () => {
      const text = snippets[activeMcp] || "";
      navigator.clipboard?.writeText(text).then(() => {
        mcpCopy.textContent = "Copied";
        setTimeout(() => { mcpCopy.textContent = "Copy"; }, 1500);
      }).catch(() => {});
    });
  }
  selectMcp("claude", false);
})();
