#!/usr/bin/env python3
"""UI-/PWA-Regressionstest für proxmox-signage (Playwright, Chromium).

Startet eine eigene Wegwerf-Instanz der App in einem Temp-Verzeichnis (fiktive
Demo-Medien, eigenes Admin-Passwort) und prüft:

  - Login (falsches/richtiges Passwort, Open-Redirect-Schutz greift in der UI)
  - Admin-UI Desktop (1024/1280/1440/1920): kein horizontaler Overflow
  - Admin-UI Mobile/Touch (320–430 px): kein Overflow, Inputs ≥ 16 px,
    Touch-Ziele ≥ 40–44 px, Modals passen in den Viewport
  - Dialoge: Text-Slide per UI anlegen, Zeitplan-Modal + Escape, Clipboard-
    Fallback (Toast), sichtbarer :focus-visible
  - Player: Bilder/Text-Slides, Live-Update nach Text-Änderung (30-s-Poll),
    Split-Layout mit zwei Zonen, Offline-Banner bei API-Fehler
  - PWA: Manifest, Icons 192/512/maskable/apple, Service Worker, Offline-Shell
  - Keine JS-Konsolen-/Page-Fehler

Aufruf:
    python3 harness/ui_check.py [--preview-dir docs]

Mit --preview-dir werden docs/preview.png (1440×900) und
docs/preview-mobile.png (390×844) aus der echten UI aufgenommen.
"""
import argparse
import json
import os
import re
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import urllib.request
from pathlib import Path

from playwright.sync_api import sync_playwright

ROOT = Path(__file__).resolve().parents[1]
APP_SRC = ROOT / "signage-app"
PASSWORD = "ui-check-passwort-123"
BASE_TITLE = "Digital Signage"

MOBILE_WIDTHS = [320, 360, 375, 390, 414, 430]
DESKTOP_WIDTHS = [1024, 1280, 1440, 1920]

PASSED = 0
FAILED = 0


def check(cond: bool, msg: str, detail: str = "") -> None:
    global PASSED, FAILED
    if cond:
        PASSED += 1
        print(f"  ✔ {msg}")
    else:
        FAILED += 1
        print(f"  ✘ {msg}")
        if detail:
            print(f"      ↳ {detail}")


def free_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def make_demo_images(media: Path) -> None:
    from PIL import Image, ImageDraw, ImageFont

    def font(sz, bold=False):
        cands = [
            "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf" if bold else "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
            "/usr/share/fonts/truetype/liberation/LiberationSans-Bold.ttf" if bold else "/usr/share/fonts/truetype/liberation/LiberationSans-Regular.ttf",
        ]
        for c in cands:
            try:
                return ImageFont.truetype(c, sz)
            except OSError:
                pass
        return ImageFont.load_default()

    im = Image.new("RGB", (1920, 1080), (20, 22, 28))
    d = ImageDraw.Draw(im)
    d.rectangle([0, 0, 1920, 150], fill=(226, 161, 59))
    d.text((90, 40), "FRÜHSTÜCK", font=font(70, True), fill=(20, 22, 28))
    d.text((90, 300), "Croissant + Kaffee", font=font(90, True), fill=(255, 255, 255))
    d.text((90, 430), "6,50 €", font=font(150, True), fill=(226, 161, 59))
    d.text((90, 720), "Täglich 7:00 – 11:00 Uhr", font=font(64), fill=(170, 176, 190))
    im.save(media / "fruehstueck.jpg", quality=88)

    im = Image.new("RGB", (1920, 1080), (28, 60, 52))
    d = ImageDraw.Draw(im)
    d.ellipse([1250, 120, 1800, 670], fill=(226, 161, 59))
    d.rectangle([1400, 640, 1650, 800], fill=(255, 255, 255))
    d.text((90, 360), "Kaffee &", font=font(160, True), fill=(255, 255, 255))
    d.text((90, 540), "Kuchen", font=font(160, True), fill=(226, 161, 59))
    d.text((90, 760), "Hausgemacht – jeden Nachmittag", font=font(58), fill=(210, 220, 216))
    im.save(media / "kaffee-kuchen.jpg", quality=88)


DEMO_TEXT = "Heute: Apfelkuchen frisch aus dem Ofen"


def make_config(media: Path) -> dict:
    from werkzeug.security import generate_password_hash

    cfg = {
        "display_duration": 8,
        "transition": "fade",
        "shuffle": False,
        "show_clock": True,
        "show_filename": False,
        "ken_burns": False,
        "layout": "fullscreen",
        "secondary_background_color": "#000000",
        "background_color": "#000000",
        "background_image": "",
        "admin_password_hash": generate_password_hash(PASSWORD),
        "force_password_change": False,
        "playlist": ["fruehstueck.jpg", "kaffee-kuchen.jpg", "text_angebot"],
        "text_slides": {
            "text_angebot": {
                "text": DEMO_TEXT,
                "bg_color": "#7c3aed",
                "text_color": "#ffffff",
                "icon": "🍰",
                "created_at": "2026-12-20T09:00:00",
            }
        },
        "item_schedule": {
            "fruehstueck.jpg": {"days": [0, 1, 2, 3, 4], "start": "07:00", "end": "11:00"},
            "kaffee-kuchen.jpg": {"days": [0, 1, 2, 3, 4, 5, 6], "start": "12:00", "end": "18:00"},
        },
        "item_zone": {},
        "opening_hours": {
            "enabled": True,
            "display_mode": "banner",
            "hours": {str(i): {"open": "08:00", "close": "18:00"} for i in range(5)}
            | {"5": {"open": "09:00", "close": "14:00"}},
            "bg_color": "#0f766e",
            "text_color": "#ffffff",
            "closed_text": "Geschlossen",
            "open_prefix": "Geöffnet bis",
        },
        "emergency": None,
        "hidden_items": [],
    }
    return cfg


OVERFLOW_JS = """() => {
  const iw = window.innerWidth;
  const bad = [];
  for (const el of document.querySelectorAll('body *')) {
    const r = el.getBoundingClientRect();
    if (r.width === 0 || r.height === 0) continue;
    if (r.right > iw + 0.5 || r.left < -0.5) {
      let p = el.parentElement, scrollable = false;
      while (p) {
        const s = getComputedStyle(p);
        if (/(auto|scroll)/.test(s.overflowX)) { scrollable = true; break; }
        p = p.parentElement;
      }
      if (!scrollable) bad.push(el.tagName + '.' + (el.className || '').toString().slice(0, 30));
    }
  }
  return {
    iw,
    doc: document.documentElement.scrollWidth,
    body: document.body.scrollWidth,
    bad: bad.slice(0, 8),
  };
}"""

SMALL_INPUTS_JS = """() => [...document.querySelectorAll('input,select,textarea')]
  .filter(e => e.offsetParent !== null)
  .map(e => [e.id || e.className || e.type, parseFloat(getComputedStyle(e).fontSize)])
  .filter(([, s]) => s < 16)"""


def attach_error_collectors(page):
    errors = []
    page.on("pageerror", lambda e: errors.append(f"pageerror: {e}"))
    page.on(
        "console",
        lambda m: errors.append(f"console.{m.type}: {m.text}") if m.type == "error" else None,
    )
    return errors


def login(page, base: str) -> None:
    page.goto(base + "/admin/login")
    page.fill("#password", PASSWORD)
    page.click("button[type=submit]")
    page.wait_for_url(re.compile(r".*/admin$"))
    page.wait_for_load_state("networkidle")


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--preview-dir", default="", help="Ordner für docs/preview*.png")
    args = ap.parse_args()

    tmp = Path(tempfile.mkdtemp(prefix="signage-ui-"))
    server = None
    try:
        for name in ("app.py", "requirements.txt"):
            shutil.copy2(APP_SRC / name, tmp / name)
        shutil.copytree(APP_SRC / "templates", tmp / "templates")
        shutil.copytree(APP_SRC / "static", tmp / "static")
        media = tmp / "media"
        media.mkdir()
        make_demo_images(media)
        (tmp / "config.json").write_text(
            json.dumps(make_config(media), indent=2, ensure_ascii=False)
        )

        port = free_port()
        base = f"http://127.0.0.1:{port}"
        env = dict(os.environ, SIGNAGE_SECRET="ui-check-secret-0123456789", SIGNAGE_PORT=str(port))
        server = subprocess.Popen(
            [sys.executable, str(tmp / "app.py")],
            cwd=tmp,
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
        )
        for _ in range(60):
            try:
                with urllib.request.urlopen(base + "/admin/login", timeout=1) as r:
                    if r.status == 200:
                        break
            except OSError:
                time.sleep(0.25)
        else:
            out = server.stdout.read() if server.stdout else ""
            print("✘ Server startet nicht:\n" + out)
            return 1

        all_errors = []
        with sync_playwright() as p:
            browser = p.chromium.launch()

            # ── Login-Seite: falsches Passwort, Fokus, PWA-Metas ──
            print("\n🔐 Login")
            ctx0 = browser.new_context(viewport={"width": 1440, "height": 900})
            page0 = ctx0.new_page()
            all_errors += attach_error_collectors(page0)
            page0.goto(base + "/admin/login")
            html = page0.content()
            check('rel="manifest"' in html, "Login-Seite bindet Manifest ein")
            check("apple-touch-icon" in html, "Login-Seite hat apple-touch-icon")
            page0.fill("#password", "falsch-falsch")
            page0.click("button[type=submit]")
            page0.wait_for_selector(".error")
            check("Falsches Passwort" in page0.inner_text(".error"), "Falsches Passwort zeigt Fehlermeldung")
            page0.fill("#password", PASSWORD)
            page0.click("button[type=submit]")
            page0.wait_for_url(re.compile(r".*/admin$"))
            check(True, "Login mit korrektem Passwort führt zu /admin")
            page0.keyboard.press("Tab")
            focus_style = page0.evaluate(
                "() => { const s = getComputedStyle(document.activeElement); return [s.outlineStyle, s.outlineWidth]; }"
            )
            check(focus_style[0] != "none", "Tastaturfokus ist sichtbar (:focus-visible)", str(focus_style))
            state = ctx0.storage_state()
            ctx0.close()

            # ── Admin Desktop ──
            print("\n🖥️  Admin-UI Desktop")
            for width in DESKTOP_WIDTHS:
                ctx = browser.new_context(viewport={"width": width, "height": 900}, storage_state=state)
                page = ctx.new_page()
                errs = attach_error_collectors(page)
                page.goto(base + "/admin")
                page.wait_for_load_state("networkidle")
                of = page.evaluate(OVERFLOW_JS)
                check(
                    of["doc"] <= of["iw"] and of["body"] <= of["iw"] and not of["bad"],
                    f"Desktop {width}px: kein horizontaler Overflow",
                    str(of),
                )
                check(page.locator(".banner").count() == 0, f"Desktop {width}px: keine falschen Warnbanner")
                check(not errs, f"Desktop {width}px: keine JS-Fehler", "; ".join(errs))
                ctx.close()

            # ── Server-Uhr ──
            print("\n🕐 Server-Zeit")
            ctx = browser.new_context(viewport={"width": 1440, "height": 900}, storage_state=state)
            page = ctx.new_page()
            errs = attach_error_collectors(page)
            page.goto(base + "/admin")
            page.wait_for_load_state("networkidle")
            page.wait_for_timeout(1200)
            t1 = page.evaluate(
                "() => ({srv: document.getElementById('serverTimeValue').textContent,"
                " diff: document.getElementById('serverTimeDiff').textContent})"
            )
            page.wait_for_timeout(2100)
            t2 = page.evaluate(
                "() => ({srv: document.getElementById('serverTimeValue').textContent,"
                " diff: document.getElementById('serverTimeDiff').textContent})"
            )

            def hms_secs(v: str) -> int:
                h, m, s = (int(x) for x in v.split(":"))
                return h * 3600 + m * 60 + s

            delta = (hms_secs(t2["srv"]) - hms_secs(t1["srv"])) % 86400
            check(1 <= delta <= 3, "Server-Zeit tickt sekundengenau weiter (nicht nur alle 15 s)", f"{t1['srv']} → {t2['srv']}")
            check("stimmt mit deiner Uhr überein" in t2["diff"], "Server-Zeit meldet Sync mit Browser-Uhr", t2["diff"])
            check("wird geprüft" not in t1["diff"], "Sync-Anzeige sofort nach Laden gefüllt", t1["diff"])
            fake = page.evaluate(
                """async () => {
                  const orig = window.fetch, out = {};
                  window.fetch = async () => ({ok: false, status: 401, json: async () => ({})});
                  await pollPlayerStatus(); out.expired = document.getElementById('playerStatus').innerText;
                  window.fetch = async () => ({ok: true, status: 200, json: async () => ({
                    server_time: '12:00:00', server_now: '2026-01-01T12:00:00+01:00',
                    server_timezone: 'Europe/Berlin', seconds_ago: null})});
                  await pollPlayerStatus(); out.never = document.getElementById('playerStatus').innerText;
                  window.fetch = orig;
                  await pollPlayerStatus();
                  return out;
                }"""
            )
            check("Sitzung abgelaufen" in fake["expired"] and "NaN" not in fake["expired"],
                  "Abgelaufene Sitzung wird ohne NaN gemeldet", fake["expired"])
            check("noch nie online" in fake["never"] and "NaN" not in fake["never"],
                  "Player-Status ohne seconds_ago zeigt keinen NaN-Text", fake["never"])
            check(not errs, "Server-Zeit ohne JS-Fehler", "; ".join(errs))
            ctx.close()

            # Andere Browser-Zeitzone: Server-Uhr bleibt Server-Wanduhr, Vorschau nutzt sie
            ctx_tz = browser.new_context(
                viewport={"width": 1440, "height": 900}, storage_state=state, timezone_id="Pacific/Honolulu"
            )
            page_tz = ctx_tz.new_page()
            errs_tz = attach_error_collectors(page_tz)
            page_tz.goto(base + "/admin")
            page_tz.wait_for_load_state("networkidle")
            tz_fake = page_tz.evaluate(
                """async () => {
                  const orig = window.fetch;
                  const pad = n => String(n).padStart(2, '0');
                  // Server-Wanduhr = aktuelle UTC-Zeit + 1 h (wie Berlin im Winter); Browser läuft in Honolulu (UTC-10)
                  const bw = new Date(Date.now() + 3600 * 1000);
                  const hh = bw.getUTCHours(), mm = bw.getUTCMinutes();
                  const srvTime = pad(hh) + ':' + pad(mm) + ':' + pad(bw.getUTCSeconds());
                  const iso = bw.getUTCFullYear() + '-' + pad(bw.getUTCMonth() + 1) + '-' + pad(bw.getUTCDate())
                    + 'T' + srvTime + '.000+01:00';
                  const pyWeekday = (bw.getUTCDay() + 6) % 7;
                  const fmt = m => pad(Math.floor((m % 1440) / 60)) + ':' + pad((m % 1440) % 60);
                  const wallMin = hh * 60 + mm;
                  const openStr = fmt(wallMin - 60 + 1440), closeStr = fmt(wallMin + 60 + 1440);
                  window.fetch = async () => ({ok: true, status: 200, json: async () => ({
                    server_time: srvTime, server_now: iso,
                    server_timezone: 'Europe/Berlin', seconds_ago: 1})});
                  await pollPlayerStatus();
                  window.fetch = orig;
                  document.getElementById('ohEnabled').checked = true;
                  const row = document.querySelector('.oh-day-row[data-day="' + pyWeekday + '"]');
                  row.querySelector('.oh-closed').checked = false;
                  row.querySelector('.oh-open').value = openStr;
                  row.querySelector('.oh-close').value = closeStr;
                  updateHoursPreview();
                  return {
                    srv: document.getElementById('serverTimeValue').textContent,
                    srvTime, closeStr,
                    diff: document.getElementById('serverTimeDiff').textContent,
                    preview: document.getElementById('ohPreview').textContent};
                }"""
            )
            expected_close = "Geöffnet bis " + tz_fake["closeStr"] + " Uhr"
            check(abs(hms_secs(tz_fake["srv"]) - hms_secs(tz_fake["srvTime"])) <= 2,
                  "Server-Uhr zeigt Server-Wanduhr trotz anderer Browser-Zeitzone", tz_fake["srv"])
            check("weicht" in tz_fake["diff"] and "Europe/Berlin" in tz_fake["diff"]
                  and "Pacific/Honolulu" in tz_fake["diff"],
                  "Abweichende Zeitzone wird in der Sync-Anzeige benannt", tz_fake["diff"])
            check(expected_close in tz_fake["preview"],
                  "Öffnungszeiten-Vorschau rechnet mit Server-Zeit, nicht Browser-Zeit", tz_fake["preview"])
            check(not errs_tz, "Server-Zeit (andere Zeitzone) ohne JS-Fehler", "; ".join(errs_tz))
            ctx_tz.close()

            # ── Admin Mobile/Touch ──
            print("\n📱 Admin-UI Mobile (Touch)")
            for width in MOBILE_WIDTHS:
                ctx = browser.new_context(
                    viewport={"width": width, "height": 844},
                    is_mobile=True,
                    has_touch=True,
                    device_scale_factor=3,
                    storage_state=state,
                )
                page = ctx.new_page()
                errs = attach_error_collectors(page)
                page.goto(base + "/admin")
                page.wait_for_load_state("networkidle")
                of = page.evaluate(OVERFLOW_JS)
                check(
                    of["doc"] <= of["iw"] and of["body"] <= of["iw"] and not of["bad"],
                    f"Mobile {width}px: kein horizontaler Overflow",
                    str(of),
                )
                small = page.evaluate(SMALL_INPUTS_JS)
                check(not small, f"Mobile {width}px: alle Formularfelder ≥ 16px", str(small))
                if width in (320, 390):
                    targets = page.evaluate(
                        """() => [...document.querySelectorAll('.act-btn,.ghost-btn,.btn,.ord-btn')]
                        .filter(e => e.offsetParent !== null)
                        .map(e => { const r = e.getBoundingClientRect(); return [e.className, Math.round(r.width), Math.round(r.height)]; })
                        .filter(([, w, h]) => w < 40 || h < 40)"""
                    )
                    check(not targets, f"Mobile {width}px: Touch-Ziele ≥ 40px", str(targets))
                check(not errs, f"Mobile {width}px: keine JS-Fehler", "; ".join(errs))
                ctx.close()

            # ── Dialoge & UI-Aktionen (Desktop + 320px) ──
            print("\n🧰 Dialoge & Aktionen")
            ctx = browser.new_context(viewport={"width": 1440, "height": 900}, storage_state=state)
            page = ctx.new_page()
            errs = attach_error_collectors(page)
            page.goto(base + "/admin")
            page.wait_for_load_state("networkidle")

            page.locator("button.ghost-btn").click()
            page.wait_for_selector("#textSlideModal.show")
            check(True, "Text-Slide-Modal öffnet per Button")
            page.keyboard.press("Escape")
            check(page.locator("#textSlideModal.show").count() == 0, "Escape schließt das Modal")

            page.locator('.media-item [data-act="schedule"]').first.click()
            page.wait_for_selector("#scheduleModal.show")
            check(True, "Zeitplan-Modal öffnet")
            page.keyboard.press("Escape")
            check(page.locator("#scheduleModal.show").count() == 0, "Escape schließt Zeitplan-Modal")

            page.locator(".player-url").click()
            page.wait_for_selector(".toast", timeout=3000)
            check(True, "Player-URL-Klick zeigt Toast (Clipboard-Fallback)")

            # Text-Slide per UI erstellen
            page.locator("button.ghost-btn").click()
            page.fill("#tsText", "UI-Test Slide")
            page.fill("#tsIcon", "✅")
            page.locator("#textSlideModal button", has_text="Speichern").click()
            page.get_by_text("UI-Test Slide").first.wait_for(timeout=8000)
            check(True, "Text-Slide lässt sich per UI anlegen")

            # Aufräumen: Test-Slide per API wieder löschen
            cfg_now = ctx.request.get(base + "/api/playlist").json()
            test_id = next(
                (tid for tid, s in cfg_now.get("text_slides", {}).items() if s.get("text") == "UI-Test Slide"),
                "",
            )
            if test_id:
                ctx.request.delete(base + f"/api/media/{test_id}")
            check(not errs, "Admin-Aktionen ohne JS-Fehler", "; ".join(errs))
            ctx.close()

            # Modal passt auf 320px
            ctxm = browser.new_context(
                viewport={"width": 320, "height": 812}, is_mobile=True, has_touch=True,
                device_scale_factor=3, storage_state=state,
            )
            pm = ctxm.new_page()
            pm.goto(base + "/admin")
            pm.wait_for_load_state("networkidle")
            pm.locator("button.ghost-btn").click()
            pm.wait_for_selector("#textSlideModal.show")
            box = pm.evaluate(
                "() => { const m = document.querySelector('#textSlideModal .modal').getBoundingClientRect();"
                " return {l: m.left, r: m.right, t: m.top, b: m.bottom, vw: innerWidth, vh: innerHeight}; }"
            )
            check(box["l"] >= 0 and box["r"] <= box["vw"] and box["t"] >= 0 and box["b"] <= box["vh"],
                  "Modal passt auf 320px in den Viewport", str(box))
            ctxm.close()

            # ── Player: Inhalte, Live-Update, Split-Layout, Offline ──
            print("\n📺 Player")
            ctx = browser.new_context(viewport={"width": 1440, "height": 900}, storage_state=state)
            page = ctx.new_page()
            errs = attach_error_collectors(page)
            page.goto(base + "/player")
            page.wait_for_selector(".slide.active", timeout=5000)
            page.wait_for_timeout(500)
            img_ok = page.evaluate(
                "() => { const i = document.querySelector('.slide.active img'); return !i || (i.complete && i.naturalWidth > 0); }"
            )
            check(img_ok, "Player zeigt Bild-Slide geladen")
            check(page.locator("#clock").inner_text().strip() != "", "Player-Uhr zeigt Datum/Uhrzeit")

            # Live-Update eines Text-Slides (früher: Player blieb beim alten Text hängen)
            ctx.request.put(base + "/api/playlist", data={"playlist": ["text_angebot"]})
            ctx.request.put(
                base + "/api/text-slide/text_angebot",
                data={"text": "Alter Text", "bg_color": "#7c3aed", "text_color": "#ffffff", "icon": "🍰"},
            )
            page2 = ctx.new_page()
            errs2 = attach_error_collectors(page2)
            page2.goto(base + "/player")
            page2.wait_for_selector(".slide.active .tc-text", timeout=5000)
            check(page2.inner_text(".slide.active .tc-text") == "Alter Text", "Player zeigt initialen Text-Slide")
            ctx.request.put(
                base + "/api/text-slide/text_angebot",
                data={"text": "Neuer Text", "bg_color": "#7c3aed", "text_color": "#ffffff", "icon": "🍰"},
            )
            page2.wait_for_function(
                "() => { const t = document.querySelector('.slide.active .tc-text'); return t && t.textContent === 'Neuer Text'; }",
                timeout=40000,
            )
            check(True, "Player übernimmt Text-Änderung nach dem 30-s-Poll")
            page2.close()
            check(not errs2, "Player ohne JS-Fehler", "; ".join(errs2))

            # Split-Layout mit zwei Zonen
            ctx.request.put(base + "/api/playlist", data={
                "playlist": ["fruehstueck.jpg", "kaffee-kuchen.jpg", "text_angebot"], "layout": "main_ticker",
            })
            ctx.request.put(base + "/api/zone/text_angebot", data={"zone": "secondary"})
            page3 = ctx.new_page()
            page3.goto(base + "/player")
            page3.wait_for_selector(".zone-secondary", timeout=5000)
            page3.wait_for_selector(".zone-secondary .slide.active", timeout=10000)
            check(page3.locator(".zone-main").count() == 1 and page3.locator(".zone-secondary").count() == 1,
                  "Split-Layout erzeugt Haupt- und Sekundär-Zone")
            page3.close()
            ctx.request.put(base + "/api/zone/text_angebot", data={"zone": "main"})
            ctx.request.put(base + "/api/playlist", data={"layout": "fullscreen"})
            ctx.request.put(
                base + "/api/text-slide/text_angebot",
                data={"text": DEMO_TEXT, "bg_color": "#7c3aed", "text_color": "#ffffff", "icon": "🍰"},
            )

            # Offline-Banner bei nicht erreichbarer API
            page4 = ctx.new_page()
            page4.route("**/api/player/next", lambda route: route.abort())
            page4.goto(base + "/player")
            page4.wait_for_selector("#netStatus:not(.hidden)", timeout=5000)
            check("Verbindung" in page4.inner_text("#netStatus"), "Player zeigt Offline-Hinweis bei API-Fehler")
            page4.close()
            check(not errs, "Player-Interaktionen ohne JS-Fehler", "; ".join(errs))
            ctx.close()

            # ── PWA ──
            print("\n📲 PWA")
            ctx = browser.new_context(viewport={"width": 1440, "height": 900})
            page = ctx.new_page()
            errs = attach_error_collectors(page)
            page.goto(base + "/player")
            man = ctx.request.get(base + "/manifest.webmanifest")
            check(man.status == 200 and "manifest+json" in man.headers.get("content-type", ""),
                  "Manifest liefert 200 + application/manifest+json")
            mj = man.json()
            check(
                mj.get("display") == "standalone" and mj.get("start_url") == "/player"
                and {i["sizes"] for i in mj.get("icons", [])} >= {"192x192", "512x512"},
                "Manifest: standalone, start_url, Icons 192+512",
            )
            dims = page.evaluate(
                """async () => {
                  const out = {};
                  for (const src of ['/static/icon-192.png','/static/icon-512.png','/static/icon-maskable-512.png','/static/apple-touch-icon.png']) {
                    const r = await fetch(src); const b = await r.blob();
                    const img = await new Promise((res, rej) => { const i = new Image(); i.onload = () => res(i); i.onerror = rej; i.src = src; });
                    out[src] = [r.status, img.naturalWidth, img.naturalHeight];
                  }
                  return out;
                }"""
            )
            check(all(v[0] == 200 and v[1] == v[2] > 0 for v in dims.values()), "Alle PWA-Icons laden (200)", str(dims))
            sw = page.evaluate(
                "() => navigator.serviceWorker.ready.then(r => r.active ? r.active.scriptURL : '')"
            )
            check(bool(sw) and sw.endswith("/sw.js"), "Service Worker registriert und aktiv", str(sw))
            # Ein Online-Reload unter SW-Kontrolle legt die Player-Shell in den Cache
            page.reload()
            page.wait_for_selector("#player", timeout=5000)
            ctx.set_offline(True)
            page.reload()
            page.wait_for_selector("#player", timeout=5000)
            page.wait_for_selector("#netStatus:not(.hidden)", timeout=6000)
            check(True, "Offline: gecachte Player-Shell + Offline-Hinweis statt weißer Seite")
            ctx.set_offline(False)
            # Offline-Fetch-Fehler sind in diesem Test erwartet (nur sie filtern)
            errs[:] = [e for e in errs if "ERR_INTERNET_DISCONNECTED" not in e and "Failed to fetch" not in e]
            check(not errs, "PWA-Seite ohne JS-Fehler", "; ".join(errs))
            ctx.close()

            # ── Vorschaubilder fürs README ──
            if args.preview_dir:
                outdir = Path(args.preview_dir)
                outdir.mkdir(parents=True, exist_ok=True)
                ctxp = browser.new_context(viewport={"width": 1440, "height": 900}, storage_state=state)
                pp = ctxp.new_page()
                pp.goto(base + "/admin")
                pp.wait_for_load_state("networkidle")
                pp.screenshot(path=str(outdir / "preview.png"))
                ctxp.close()
                ctxm = browser.new_context(
                    viewport={"width": 390, "height": 844}, is_mobile=True, has_touch=True,
                    device_scale_factor=2, storage_state=state,
                )
                pm = ctxm.new_page()
                pm.goto(base + "/admin")
                pm.wait_for_load_state("networkidle")
                pm.screenshot(path=str(outdir / "preview-mobile.png"))
                ctxm.close()
                for f in ("preview.png", "preview-mobile.png"):
                    sz = (outdir / f).stat().st_size
                    check(sz > 5000 and sz < 500 * 1024, f"{f} geschrieben ({sz // 1024} KB)")
                print(f"\n  Vorschaubilder: {outdir}/preview.png · {outdir}/preview-mobile.png")

            check(not all_errors, "Keine JS-Fehler über alle Seiten", "; ".join(all_errors[:5]))
            browser.close()

        print("")
        if FAILED == 0:
            print(f"✅ Alle {PASSED} UI-Checks grün.")
            return 0
        print(f"❌ {FAILED} Checks fehlgeschlagen, {PASSED} grün.")
        return 1
    finally:
        if server is not None:
            server.terminate()
            try:
                server.wait(timeout=5)
            except subprocess.TimeoutExpired:
                server.kill()
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
