// Browser definitions, tuning flags, console parsers, and Wisp relay defaults
// adapted from michidk/sidebyside (MIT OR Apache-2.0, Copyright (c) 2026 Michael Lohr).

const FLAG_FORMS = {
  pref: { pattern: /^[\w.-]+=(.+)$/, example: 'name=value (true, 1 or "text")' },
  switch: { pattern: /^--[\w-]+(=.+)?$/, example: "--switch or --switch=value" },
  env: { pattern: /^[A-Za-z_]\w*=.*$/, example: "NAME=value" },
};

export const flagExample = (kind) => FLAG_FORMS[kind].example;

export const flagLines = (text) =>
  String(text || "")
    .split("\n")
    .map((l) => l.trim())
    .filter((l) => l && !l.startsWith("#"));

export function flagError(kind, line) {
  const form = FLAG_FORMS[kind];
  if (!form) return `unknown flag kind "${kind}"`;
  const m = line.match(form.pattern);
  if (!m) return `"${line}" is not ${form.example}`;
  if (kind !== "pref") return null;
  try {
    if (["boolean", "number", "string"].includes(typeof JSON.parse(m[1]))) return null;
  } catch {
    // invalid JSON value
  }
  return `"${line}": the value must be true, false, a number or a "quoted string"`;
}

const userPrefs = (lines) =>
  lines.map((l) => {
    const at = l.indexOf("=");
    return `user_pref(${JSON.stringify(l.slice(0, at))}, ${JSON.stringify(JSON.parse(l.slice(at + 1)))});`;
  });

export const DEFAULT_RELAYS = ["wss://wisp.mercurywork.shop/", "wss://anura.pro/"];
export const COMMON_PACKAGES = ["dejavu_fonts", "cacert"];
export const REMOTE_PORT = 9222;

const MOBILE_UA = {
  firefox: "Mozilla/5.0 (Android 15; Mobile; rv:160.0) Gecko/160.0 Firefox/160.0",
  chromium: "Mozilla/5.0 (Linux; Android 15; Pixel 9) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Mobile Safari/537.36",
  epiphany: "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1",
};

const levelOf = (word) => {
  const w = word.toLowerCase();
  if (w.startsWith("warn")) return "warn";
  if (w.startsWith("err")) return "error";
  if (w === "info" || w === "debug") return w;
  return "log";
};

function gecko(id, label, attr, binary, byDefault, startupMiB) {
  return {
    id,
    label,
    engine: "Gecko",
    byDefault,
    packages: [attr],
    startupReferences: ["firefox-unwrapped", "firefox-esr-unwrapped"],
    startupMiB,
    flags: {
      kind: "pref",
      defaults: [
        "fission.autostart=false",
        "dom.ipc.processCount=1",
        "dom.ipc.processPrelaunch.enabled=false",
        "app.update.auto=false",
        "app.normandy.enabled=false",
        "extensions.update.enabled=false",
        "extensions.getAddons.cache.enabled=false",
        "media.gmp-manager.updateEnabled=false",
        "browser.search.update=false",
        "browser.region.update.enabled=false",
        'services.settings.server="data:,remote-settings-off/v1"',
        "browser.safebrowsing.malware.enabled=false",
        "browser.safebrowsing.phishing.enabled=false",
        "browser.safebrowsing.downloads.enabled=false",
        "network.captive-portal-service.enabled=false",
        "network.connectivity-service.enabled=false",
        "browser.places.speculativeConnect.enabled=false",
        "browser.urlbar.speculativeConnect.enabled=false",
        "toolkit.telemetry.enabled=false",
        "datareporting.healthreport.uploadEnabled=false",
        "datareporting.policy.dataSubmissionEnabled=false",
        "browser.ml.enable=false",
        "browser.translations.enable=false",
        "extensions.pocket.enabled=false",
        "identity.fxaccounts.enabled=false",
        "browser.newtabpage.enabled=false",
        "browser.shell.checkDefaultBrowser=false",
        "browser.sessionstore.resume_from_crash=false",
        "accessibility.force_disabled=1",
        "browser.cache.disk.enable=false",
      ],
    },
    remote: { protocol: "bidi", mobileUA: MOBILE_UA.firefox },
    launch: (url, s, { mobile, flags }) => ({
      program: `${s[attr]}/bin/${binary}`,
      args: ["--new-instance", "--profile", "/root/firefox", "--remote-debugging-port", String(REMOTE_PORT), url],
      env: { NO_AT_BRIDGE: "1", MOZ_CRASHREPORTER_DISABLE: "1" },
      setup: `mkdir -p /root/firefox && cat > /root/firefox/user.js <<'EOF'
user_pref("network.manage-offline-status", false);
user_pref("network.offline-mirrors-connectivity", false);
user_pref("datareporting.policy.firstRunURL", "");
user_pref("datareporting.policy.dataSubmissionPolicyBypassNotification", true);
user_pref("toolkit.telemetry.reportingpolicy.firstRun", false);
user_pref("browser.startup.homepage_override.mstone", "ignore");
user_pref("browser.aboutwelcome.enabled", false);
user_pref("devtools.console.stdout.content", true);
user_pref("security.data_uri.block_toplevel_data_uri_navigations", false);
user_pref("remote.prefs.recommended", false);
${userPrefs(flags).join("\n")}
${mobile ? `user_pref("general.useragent.override", "${MOBILE_UA.firefox}");` : ""}
EOF`,
    }),
    console(line) {
      const m = line.match(/^console\.(\w+): (.*)$/) ?? line.match(/^JavaScript (error|warning): (.*)$/);
      return m ? { level: levelOf(m[1]), text: m[2] } : null;
    },
  };
}

export const BROWSERS = [
  gecko("firefox", "Firefox", "firefox", "firefox", true, 260),
  {
    id: "chromium",
    label: "Chromium",
    engine: "Blink",
    byDefault: true,
    packages: ["chromium"],
    startupReferences: ["chromium-unwrapped"],
    startupMiB: 290,
    flags: {
      kind: "switch",
      defaults: [
        "--disable-background-networking",
        "--disable-component-update",
        "--disable-sync",
        "--disable-domain-reliability",
        "--disable-client-side-phishing-detection",
        "--metrics-recording-only",
        "--no-pings",
        "--disable-extensions",
        "--disable-default-apps",
        "--disable-breakpad",
        "--no-default-browser-check",
        "--mute-audio",
        "--password-store=basic",
        "--disable-features=Translate,OptimizationHints,MediaRouter,AutofillServerCommunication,IsolateOrigins,site-per-process",
      ],
    },
    remote: { protocol: "cdp", mobileUA: MOBILE_UA.chromium },
    launch: (url, s, { mobile, flags }) => ({
      program: `${s.chromium}/bin/chromium`,
      args: [
        "--no-sandbox", "--no-zygote", "--disable-gpu", "--ozone-platform=wayland", "--no-first-run", "--test-type",
        "--enable-logging=stderr", "--log-level=0",
        `--remote-debugging-port=${REMOTE_PORT}`, "--user-data-dir=/root/chromium",
        ...flags,
        ...(mobile ? [`--user-agent=${MOBILE_UA.chromium}`] : []),
        url,
      ],
    }),
    console(line) {
      const m = line.match(/:(\w+):CONSOLE[^\]]*\] "(.*)", source: (.*)$/);
      if (!m) return null;
      const level = m[1] === "ERROR" || m[2].startsWith("Uncaught ") ? "error" : m[1] === "WARNING" ? "warn" : "log";
      return { level, text: m[3] ? `${m[2]}  (${m[3]})` : m[2] };
    },
  },
  {
    id: "epiphany",
    label: "Epiphany",
    engine: "WebKit",
    byDefault: true,
    packages: ["epiphany", "dbus"],
    startupReferences: ["webkitgtk"],
    startupMiB: 250,
    flags: {
      kind: "env",
      defaults: [
        "GSK_RENDERER=cairo",
        "GTK_A11Y=none",
      ],
    },
    launch: (url, s, { mobile, flags }) => ({
      program: `${s.dbus}/bin/dbus-run-session`,
      args: [`--config-file=${s.dbus}/share/dbus-1/session.conf`, `--dbus-daemon=${s.dbus}/bin/dbus-daemon`, "--", `${s.epiphany}/bin/epiphany`, url],
      env: {
        GSETTINGS_BACKEND: "keyfile",
        WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS: "1",
        ...Object.fromEntries(flags.map((f) => [f.slice(0, f.indexOf("=")), f.slice(f.indexOf("=") + 1)])),
      },
      setup: `mkdir -p "$HOME/.config/glib-2.0/settings" && cat > "$HOME/.config/glib-2.0/settings/keyfile" <<'EOF'
[org/gnome/epiphany]
ask-for-default=false
restore-session-policy='never'
content-filters=@as []
${mobile ? `[org/gnome/epiphany/web]\nuser-agent='${MOBILE_UA.epiphany}'` : ""}
EOF`,
    }),
  },
  gecko("firefox-esr", "Firefox ESR", "firefox-esr", "firefox-esr", false, 260),
  {
    id: "netsurf",
    label: "NetSurf",
    engine: "NetSurf",
    byDefault: false,
    packages: ["netsurf-browser"],
    startupMiB: 60,
    flags: { kind: "env", defaults: [] },
    launch: (url, s, { flags }) => ({
      program: `${s["netsurf-browser"]}/bin/netsurf-gtk3`,
      args: [url],
      env: { NO_AT_BRIDGE: "1", ...Object.fromEntries(flags.map((f) => [f.slice(0, f.indexOf("=")), f.slice(f.indexOf("=") + 1)])) },
    }),
  },
];

export const DEFAULT_BROWSER_IDS = BROWSERS.filter((b) => b.byDefault).map((b) => b.id);
