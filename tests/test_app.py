#!/usr/bin/env python3
"""Regressionstests für den Digital-Signage-Server (signage-app/app.py).

Ausführen (ohne Zusatzpakete):
    python3 -m unittest discover -s tests -v
"""
import copy
import importlib.util
import json
import sys
import tempfile
import unittest
from datetime import datetime
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
APP_PY = ROOT / "signage-app" / "app.py"
_spec = importlib.util.spec_from_file_location("signage_app", APP_PY)
mod = importlib.util.module_from_spec(_spec)
sys.modules["signage_app"] = mod
_spec.loader.exec_module(mod)


class Base(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self._tmp.name)
        self.media = self.dir / "media"
        self.media.mkdir()
        self.cfg = self.dir / "config.json"
        self._old_media = mod.MEDIA_DIR
        self._old_cfg = mod.CONFIG_FILE
        mod.MEDIA_DIR = self.media
        mod.CONFIG_FILE = self.cfg
        mod._last_seen_at = None
        mod._login_attempts.clear()
        self.app = mod.app
        self.app.config.update(TESTING=True, SECRET_KEY="test-secret")
        self.client = self.app.test_client()

    def tearDown(self):
        mod.MEDIA_DIR = self._old_media
        mod.CONFIG_FILE = self._old_cfg
        self._tmp.cleanup()

    def write_cfg(self, **overrides):
        cfg = copy.deepcopy(mod.DEFAULT_CONFIG)
        cfg["admin_password_hash"] = mod.generate_password_hash("geheim123")
        cfg.update(overrides)
        self.cfg.write_text(json.dumps(cfg))

    def login(self):
        with self.client.session_transaction() as sess:
            sess["admin_logged_in"] = True

    def read_cfg(self):
        return json.loads(self.cfg.read_text())


class ConfigTests(Base):
    def test_fresh_config_uses_random_password_not_default_admin(self):
        mod.DEFAULT_CONFIG["playlist"].clear()
        cfg = mod.load_config()
        self.assertTrue(cfg["admin_password_hash"])
        self.assertFalse(mod.check_password_hash(cfg["admin_password_hash"], "admin"))
        self.assertTrue(self.cfg.exists())

    def test_config_mutation_does_not_leak_into_defaults(self):
        mod.DEFAULT_CONFIG["playlist"].clear()
        cfg = mod.load_config()
        cfg["playlist"].append("x.jpg")
        cfg["opening_hours"]["enabled"] = True
        self.assertEqual(mod.DEFAULT_CONFIG["playlist"], [])
        self.assertFalse(mod.DEFAULT_CONFIG["opening_hours"]["enabled"])
        self.assertEqual(mod.load_config()["playlist"], [])

    def test_corrupt_config_falls_back_to_defaults(self):
        self.cfg.write_text("{ kaputt")
        cfg = mod.load_config()
        self.assertIn("playlist", cfg)
        self.client.get("/api/player/next")

    def test_config_permissions_640(self):
        mod.load_config()
        self.assertEqual(self.cfg.stat().st_mode & 0o777, 0o640)


class AuthTests(Base):
    def test_api_requires_login_json_401(self):
        res = self.client.get("/api/status")
        self.assertEqual(res.status_code, 401)
        self.assertEqual(res.get_json()["status"], "error")

    def test_login_rejects_open_redirect(self):
        self.write_cfg()
        res = self.client.post("/admin/login?next=https://evil.example/x", data={"password": "geheim123"})
        self.assertEqual(res.status_code, 302)
        self.assertTrue(res.headers["Location"].endswith("/admin"), res.headers["Location"])

        res = self.client.post("/admin/login?next=//evil.example/x", data={"password": "geheim123"})
        self.assertTrue(res.headers["Location"].endswith("/admin"), res.headers["Location"])

    def test_login_accepts_local_next(self):
        self.write_cfg()
        res = self.client.post("/admin/login?next=/player", data={"password": "geheim123"})
        self.assertEqual(res.status_code, 302)
        self.assertTrue(res.headers["Location"].endswith("/player"), res.headers["Location"])

    def test_admin_html_never_contains_hash(self):
        self.write_cfg()
        self.login()
        html = self.client.get("/admin").get_data(as_text=True)
        self.assertNotIn(self.read_cfg()["admin_password_hash"], html)
        self.assertNotIn("admin_password_hash", html)


class StatusTests(Base):
    def test_status_exposes_server_time_timezone_and_iso_offset(self):
        self.write_cfg()
        self.login()
        res = self.client.get("/api/status")
        self.assertEqual(res.status_code, 200)
        d = res.get_json()
        self.assertRegex(d["server_time"], r"^\d{2}:\d{2}:\d{2}$")
        self.assertTrue(d["server_timezone"])
        self.assertRegex(d["server_now"], r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{3})?[+-]\d{2}:\d{2}$")
        self.assertIsNone(d["seconds_ago"])

    def test_status_seconds_ago_after_player_poll(self):
        self.write_cfg()
        self.login()
        self.client.get("/api/player/next")
        d = self.client.get("/api/status").get_json()
        self.assertIsNotNone(d["seconds_ago"])
        self.assertGreaterEqual(d["seconds_ago"], 0)
        self.assertLess(d["seconds_ago"], 5)

    def test_admin_renders_initial_server_time_and_sync_data(self):
        self.write_cfg()
        self.login()
        html = self.client.get("/admin").get_data(as_text=True)
        self.assertRegex(html, r'id="serverTimeValue">\d{2}:\d{2}:\d{2}<')
        self.assertIn("data-server-now=", html)
        self.assertIn("data-server-tz=", html)
        self.assertNotIn('id="serverTimeValue">–<', html)
        self.assertEqual(self.client.get("/admin").headers.get("Cache-Control"), "no-store")
        self.assertEqual(self.client.get("/admin/login").headers.get("Cache-Control"), "no-store")


class PlayerApiTests(Base):
    def test_playlist_get_no_hash_and_no_store(self):
        self.write_cfg()
        res = self.client.get("/api/playlist")
        self.assertEqual(res.status_code, 200)
        data = res.get_json()
        self.assertNotIn("admin_password_hash", data)
        self.assertNotIn("admin_password", data)
        self.assertEqual(res.headers.get("Cache-Control"), "no-store")

    def test_emergency_override_wins(self):
        self.write_cfg(emergency={"text": "Wegen Sturm zu", "bg_color": "not-a-color"})
        data = self.client.get("/api/player/next").get_json()
        self.assertEqual(data["layout"], "fullscreen")
        self.assertEqual(len(data["items"]), 1)
        self.assertEqual(data["items"][0]["type"], "text")
        self.assertEqual(data["items"][0]["bg_color"], "#dc2626")  # sanitisiert

    def test_text_slide_colors_are_sanitized(self):
        self.write_cfg()
        self.login()
        res = self.client.post("/api/text-slide", json={"text": "Hallo", "bg_color": "red;url(x)", "text_color": "#abc"})
        self.assertEqual(res.status_code, 200)
        tid = res.get_json()["id"]
        slide = self.read_cfg()["text_slides"][tid]
        self.assertEqual(slide["bg_color"], "#111827")
        self.assertEqual(slide["text_color"], "#abc")

    def test_player_next_contains_media_and_text(self):
        (self.media / "bild.jpg").write_bytes(b"x")
        self.write_cfg(playlist=["bild.jpg", "text_demo"],
                       text_slides={"text_demo": {"text": "Hi", "bg_color": "#000000", "text_color": "#fff"}})
        data = self.client.get("/api/player/next").get_json()
        types = [i["type"] for i in data["items"]]
        self.assertEqual(types, ["image", "text"])
        self.assertEqual(data["items"][0]["url"], "/media/bild.jpg")

    def test_hours_widget_only_as_slide_when_enabled(self):
        self.write_cfg(playlist=[mod.HOURS_WIDGET_ID])
        self.assertEqual(self.client.get("/api/player/next").get_json()["items"], [])
        self.write_cfg(playlist=[mod.HOURS_WIDGET_ID],
                       opening_hours={"enabled": True, "display_mode": "slide", "hours": {}})
        items = self.client.get("/api/player/next").get_json()["items"]
        self.assertEqual(len(items), 1)
        self.assertEqual(items[0]["type"], "text")


class OpeningHoursTests(Base):
    def test_overnight_window_open_before_and_after_midnight(self):
        cfg = {"opening_hours": {"enabled": True, "hours": {"4": {"open": "18:00", "close": "02:00"}}}}
        friday_night = datetime(2026, 1, 2, 23, 0)   # Fr 23:00
        saturday_early = datetime(2026, 1, 3, 1, 0)  # Sa 01:00 (gestriges Fenster)
        saturday_late = datetime(2026, 1, 3, 3, 0)
        self.assertTrue(mod.compute_hours_status(cfg, friday_night)["open_now"])
        self.assertTrue(mod.compute_hours_status(cfg, saturday_early)["open_now"])
        self.assertFalse(mod.compute_hours_status(cfg, saturday_late)["open_now"])

    def test_corrupt_hours_do_not_crash(self):
        cfg = {"opening_hours": {"enabled": True,
                                 "hours": {"0": "kaputt", "1": {"open": 123, "close": None}}}}
        self.assertIn("open_now", mod.compute_hours_status(cfg, datetime(2026, 1, 5, 10, 0)))

    def test_opening_hours_api_rejects_bad_time_but_ignores_junk(self):
        self.write_cfg()
        self.login()
        res = self.client.put("/api/opening-hours", json={
            "enabled": True, "display_mode": "banner",
            "hours": {"0": {"open": 123, "close": "18:00"}, "1": "junk", "2": {"open": "08:00", "close": "16:00"}},
        })
        self.assertEqual(res.status_code, 200)
        self.assertEqual(self.read_cfg()["opening_hours"]["hours"], {"2": {"open": "08:00", "close": "16:00"}})
        res = self.client.put("/api/opening-hours", json={"enabled": True, "hours": {"0": {"open": "25:99", "close": "x"}}})
        self.assertEqual(res.status_code, 400)


class ScheduleAndMediaTests(Base):
    def test_delete_schedule_keeps_zone(self):
        (self.media / "a.jpg").write_bytes(b"x")
        self.write_cfg(item_schedule={"a.jpg": {"days": [0]}}, item_zone={"a.jpg": "secondary"})
        self.login()
        res = self.client.delete("/api/schedule/a.jpg")
        self.assertEqual(res.status_code, 200)
        cfg = self.read_cfg()
        self.assertNotIn("a.jpg", cfg.get("item_schedule", {}))
        self.assertEqual(cfg["item_zone"].get("a.jpg"), "secondary")

    def test_schedule_partial_time_rejected(self):
        (self.media / "a.jpg").write_bytes(b"x")
        self.write_cfg()
        self.login()
        res = self.client.put("/api/schedule/a.jpg", json={"start": "08:00"})
        self.assertEqual(res.status_code, 400)
        res = self.client.put("/api/schedule/a.jpg", json={"start": "08:00", "end": "16:00"})
        self.assertEqual(res.status_code, 200)
        self.assertEqual(self.read_cfg()["item_schedule"]["a.jpg"], {"start": "08:00", "end": "16:00"})

    def test_playlist_put_validates_values(self):
        (self.media / "a.jpg").write_bytes(b"x")
        self.write_cfg()
        self.login()
        res = self.client.put("/api/playlist", json={
            "transition": "evil", "background_color": "red;url(x)", "layout": "kaputt",
            "hidden_items": "keine-liste", "playlist": ["../etc/passwd", "fehlt.jpg", 12, "a.jpg"],
        })
        self.assertEqual(res.status_code, 200)
        cfg = self.read_cfg()
        self.assertEqual(cfg["transition"], "fade")
        self.assertEqual(cfg["background_color"], "#000000")
        self.assertEqual(cfg["layout"], "fullscreen")
        self.assertEqual(cfg["playlist"], ["a.jpg"])
        self.assertNotIn("hidden_items", cfg)

    def test_delete_media_cleans_all_references(self):
        (self.media / "a.jpg").write_bytes(b"x")
        self.write_cfg(playlist=["a.jpg"], item_zone={"a.jpg": "secondary"},
                       hidden_items=["a.jpg"], item_schedule={"a.jpg": {"days": [0]}})
        self.login()
        res = self.client.delete("/api/media/a.jpg")
        self.assertEqual(res.status_code, 200)
        cfg = self.read_cfg()
        self.assertFalse((self.media / "a.jpg").exists())
        self.assertNotIn("a.jpg", cfg["playlist"])
        self.assertNotIn("a.jpg", cfg.get("item_zone", {}))
        self.assertNotIn("a.jpg", cfg.get("item_schedule", {}))
        self.assertNotIn("a.jpg", cfg.get("hidden_items", []))

    def test_corrupt_schedule_does_not_crash_admin(self):
        (self.media / "a.jpg").write_bytes(b"x")
        self.write_cfg(item_schedule={"a.jpg": {"expires": "kein-datum"}})
        self.login()
        res = self.client.get("/admin")
        self.assertEqual(res.status_code, 200)

    def test_is_item_active_days_and_expiry(self):
        now = datetime(2026, 1, 2, 12, 0)  # Freitag (weekday 4)
        self.assertFalse(mod.is_item_active("x", {"item_schedule": {"x": {"days": [1]}}}, now))
        self.assertTrue(mod.is_item_active("x", {"item_schedule": {"x": {"days": [4]}}}, now))
        self.assertFalse(mod.is_item_active("x", {"item_schedule": {"x": {"expires": "2026-01-01"}}}, now))
        self.assertTrue(mod.is_item_active("x", {"item_schedule": {"x": {"expires": "2026-01-02"}}}, now))


class ItemScheduleOvernightTests(unittest.TestCase):
    """Regressionstests für Overnight-Zeitfenster in is_item_active().

    Ein Fenster wie Fr 22:00–02:00 gehört komplett zum Starttag Freitag –
    auch der Teil nach Mitternacht (Sa 01:00). Das Opening-Hours-Widget
    (compute_hours_status) verwendet dieselbe Starttag-Semantik.
    """

    @staticmethod
    def active(rule, dt):
        cfg = {"item_schedule": {"x": rule}}
        return mod.is_item_active("x", cfg, dt)

    def test_overnight_window_uses_start_day(self):
        rule = {"days": [4], "start": "22:00", "end": "02:00"}
        self.assertTrue(self.active(rule, datetime(2027, 1, 1, 23, 0)))   # Fr 23:00
        self.assertTrue(self.active(rule, datetime(2027, 1, 2, 1, 0)))    # Sa 01:00 (Starttag Fr)
        self.assertFalse(self.active(rule, datetime(2027, 1, 1, 1, 0)))   # Fr 01:00 (Starttag Do)
        self.assertFalse(self.active(rule, datetime(2027, 1, 3, 1, 0)))   # So 01:00 (Starttag Sa)

    def test_overnight_window_sunday_to_monday_rollover(self):
        rule = {"days": [6], "start": "22:00", "end": "02:00"}
        self.assertTrue(self.active(rule, datetime(2027, 1, 3, 23, 0)))   # So 23:00
        self.assertTrue(self.active(rule, datetime(2027, 1, 4, 1, 0)))    # Mo 01:00 (Starttag So)
        self.assertFalse(self.active(rule, datetime(2027, 1, 3, 1, 0)))   # So 01:00 (Starttag Sa)
        self.assertFalse(self.active(rule, datetime(2027, 1, 5, 1, 0)))   # Di 01:00 (Starttag Mo)

    def test_overnight_window_boundaries_inclusive_and_start_day(self):
        rule_fr = {"days": [4], "start": "22:00", "end": "02:00"}
        rule_th = {"days": [3], "start": "22:00", "end": "02:00"}
        # Ende ist inklusiv und gehört noch zum Starttag
        self.assertTrue(self.active(rule_fr, datetime(2027, 1, 2, 2, 0)))   # Sa 02:00 == end
        self.assertFalse(self.active(rule_fr, datetime(2027, 1, 2, 2, 1)))  # Sa 02:01
        self.assertFalse(self.active(rule_fr, datetime(2027, 1, 1, 2, 0)))  # Fr 02:00 (Starttag Do)
        self.assertTrue(self.active(rule_th, datetime(2027, 1, 1, 2, 0)))   # Fr 02:00 (Starttag Do)
        # Beginn ist inklusiv und gehört zum heutigen Tag
        self.assertTrue(self.active(rule_fr, datetime(2027, 1, 1, 22, 0)))  # Fr 22:00 == start
        self.assertFalse(self.active(rule_fr, datetime(2026, 12, 31, 22, 0)))  # Do 22:00

    def test_overnight_window_without_day_restriction(self):
        for rule in ({"start": "22:00", "end": "02:00"},
                     {"days": [], "start": "22:00", "end": "02:00"}):
            self.assertTrue(self.active(rule, datetime(2027, 1, 2, 1, 0)))   # Sa 01:00
            self.assertTrue(self.active(rule, datetime(2027, 1, 1, 23, 0)))  # Fr 23:00
            self.assertFalse(self.active(rule, datetime(2027, 1, 2, 3, 0)))  # Sa 03:00

    def test_non_overnight_window_unchanged(self):
        rule = {"days": [4], "start": "09:00", "end": "17:00"}
        self.assertTrue(self.active(rule, datetime(2027, 1, 1, 9, 0)))    # Fr 09:00 == start
        self.assertTrue(self.active(rule, datetime(2027, 1, 1, 17, 0)))   # Fr 17:00 == end
        self.assertFalse(self.active(rule, datetime(2027, 1, 1, 8, 59)))
        self.assertFalse(self.active(rule, datetime(2027, 1, 1, 17, 1)))
        self.assertFalse(self.active(rule, datetime(2027, 1, 2, 12, 0)))  # Sa 12:00
        self.assertTrue(self.active({"days": [4]}, datetime(2027, 1, 1, 0, 0)))   # ganztägig Fr
        self.assertFalse(self.active({"days": [4]}, datetime(2027, 1, 2, 0, 0)))  # ganztägig Sa

    def test_expiry_dates_unchanged_for_overnight_window(self):
        rule = {"days": [4], "start": "22:00", "end": "02:00", "expires": "2027-01-01"}
        self.assertTrue(self.active(rule, datetime(2027, 1, 1, 23, 0)))   # Ablaufdatum selbst: aktiv
        self.assertFalse(self.active(rule, datetime(2027, 1, 2, 1, 0)))  # Sa 01:00: Datum > expires
        rule_ok = {"days": [4], "start": "22:00", "end": "02:00", "expires": "2027-01-02"}
        self.assertTrue(self.active(rule_ok, datetime(2027, 1, 2, 1, 0)))

    def test_corrupt_overnight_schedule_does_not_crash(self):
        for rule in ({"days": ["kaputt"], "start": "22:00", "end": "02:00"},
                     {"days": [4], "start": "25:99", "end": "x"},
                     {"days": "4", "start": "22:00", "end": "02:00"}):
            self.assertIsInstance(self.active(rule, datetime(2027, 1, 2, 1, 0)), bool)


class PwaTests(Base):
    def test_manifest_and_service_worker_are_served(self):
        res = self.client.get("/manifest.webmanifest")
        self.assertEqual(res.status_code, 200)
        self.assertIn("application/manifest+json", res.headers["Content-Type"])
        man = json.loads(res.get_data(as_text=True))
        self.assertEqual(man["display"], "standalone")
        sizes = {i["sizes"] for i in man["icons"]}
        self.assertIn("192x192", sizes)
        self.assertIn("512x512", sizes)

        res = self.client.get("/sw.js")
        self.assertEqual(res.status_code, 200)
        self.assertEqual(res.headers["Cache-Control"], "no-cache")
        self.assertIn("javascript", res.headers["Content-Type"])

        for icon in ("icon-192.png", "icon-512.png", "icon-maskable-512.png", "apple-touch-icon.png"):
            res = self.client.get("/static/" + icon)
            self.assertEqual(res.status_code, 200, icon)

    def test_templates_reference_pwa_bits(self):
        self.write_cfg()
        for path in ("/player", "/admin/login"):
            html = self.client.get(path).get_data(as_text=True)
            self.assertIn('rel="manifest"', html)
            self.assertIn('apple-touch-icon', html)


if __name__ == "__main__":
    unittest.main()
