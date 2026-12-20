#!/usr/bin/env python3
"""Contract unit tests for AuraNote commercial landing page & sync hygiene."""

import json
import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
INDEX_HTML = REPO_ROOT / "index.html"
PRIVACY_HTML = REPO_ROOT / "PRIVACY.html"
ICON_PNG = REPO_ROOT / "icon.png"
SYNC_SCRIPT = REPO_ROOT.parent / "scanMan" / "cloud" / "worker" / "sync-auranote.sh"
PUBLIC_FILES = ["PRIVACY.html", "PRIVACY.md", "icon.png", "index.html"]


class AuraNoteWebsiteContractTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.html = INDEX_HTML.read_text(encoding="utf-8")
        cls.privacy_html = PRIVACY_HTML.read_text(encoding="utf-8")

    def test_required_assets_exist(self):
        self.assertTrue(INDEX_HTML.is_file(), "index.html must exist")
        self.assertTrue(PRIVACY_HTML.is_file(), "PRIVACY.html must exist")
        self.assertTrue(ICON_PNG.is_file(), "icon.png must exist")
        self.assertGreater(ICON_PNG.stat().st_size, 10_000, "icon.png should be a valid retina PNG")

    def test_no_github_or_engineering_jargon_on_marketing_page(self):
        forbidden_terms = [
            "Swift 5.9",
            "SwiftUI",
            "sherpa-onnx",
            "ONNX Runtime",
            "Pyannote",
            "eres2net",
            "CT-Transformer",
            "Silero VAD",
            "AVAssetReader",
            "227MB",
            "823MB",
            "functional_spec.md",
            "speaker_diarization_logic.md",
            "github.com/EastlakeStudio",
        ]
        for term in forbidden_terms:
            self.assertNotIn(
                term,
                self.html,
                f"Marketing landing page must not contain developer spec term: {term}",
            )

    def test_store_cta_and_pricing_facts_present(self):
        self.assertIn("https://apps.apple.com/cn/app/id6790763833?mt=12", self.html)
        self.assertIn("https://apps.apple.com/us/app/id6790763833?mt=12", self.html)
        self.assertIn("$1.99", self.html)
        self.assertIn("¥8 / $3.99", self.html)
        self.assertIn("¥28 / $12.99", self.html)
        self.assertIn("¥68 / $34.99", self.html)

    def test_no_misleading_buyout_claims_with_consumable_packs(self):
        misleading_terms = [
            "买断",
            "完整版",
            "One-Time",
            "one-time",
            "Full Mac Edition",
        ]
        for term in misleading_terms:
            self.assertNotIn(
                term,
                self.html,
                f"Pricing copy must not use misleading buyout phrasing with consumable packs: {term}",
            )

    def test_accessibility_landmarks_and_modern_css(self):
        self.assertIn('<meta name="color-scheme" content="light dark">', self.html)
        self.assertIn("color-scheme: light dark;", self.html)
        self.assertIn("prefers-reduced-motion: reduce", self.html)
        self.assertIn(":focus-visible", self.html)
        h1_matches = re.findall(r"<h1\b", self.html)
        self.assertEqual(len(h1_matches), 1, "Page must have exactly one <h1>")
        for tag in ("<header", "<nav", "<main>", "<footer"):
            self.assertIn(tag, self.html)
        for panel_id in ("panel-live", "panel-review", "panel-minutes"):
            self.assertIn(f'id="{panel_id}"', self.html)

    def test_internal_anchor_and_relative_links_valid(self):
        ids = set(re.findall(r'\bid="([^"]+)"', self.html))
        anchors = re.findall(r'href="#([^"]+)"', self.html)
        self.assertGreaterEqual(len(anchors), 6)
        for anchor in anchors:
            self.assertIn(anchor, ids, f"Broken anchor target #{anchor}")
        rel_links = re.findall(r'(?:href|src)="(\./[^"]+)"', self.html)
        for rel in rel_links:
            target = REPO_ROOT / rel[2:]
            self.assertTrue(target.exists(), f"Missing relative asset {rel}")

    def test_bilingual_dictionary_covers_all_dom_keys(self):
        dom_keys = set(re.findall(r'data-i18n="([^"]+)"', self.html))
        self.assertGreaterEqual(len(dom_keys), 70)
        # Verify via Node evaluation that zh and en dictionaries match and cover every data-i18n key
        node_check = (
            "const fs=require('fs');"
            f"const html=fs.readFileSync({json.dumps(str(INDEX_HTML))},'utf8');"
            "const m=html.match(/var I18N = (\\{[\\s\\S]*?\\n      \\});/);"
            "if(!m) process.exit(2);"
            "const obj=Function('return '+m[1])();"
            "console.log(JSON.stringify({zh:Object.keys(obj.zh),en:Object.keys(obj.en)}));"
        )
        out = subprocess.check_output(["node", "-e", node_check], text=True)
        parsed = json.loads(out)
        zh_keys = set(parsed["zh"])
        en_keys = set(parsed["en"])
        self.assertEqual(zh_keys, en_keys, "zh and en I18N key sets must match 1:1")
        missing = dom_keys - zh_keys
        self.assertEqual(missing, set(), f"DOM data-i18n keys missing from I18N: {missing}")

    def test_sync_script_excludes_internal_docs(self):
        if not SYNC_SCRIPT.is_file():
            self.skipTest("sync-auranote.sh not present in sibling workspace")
        with tempfile.TemporaryDirectory(prefix="auranote-website-sync-") as fixture:
            root = Path(fixture)
            source = root / "AuraNote"
            worker = root / "scanMan" / "cloud" / "worker"
            output = worker / "static" / "auranote"
            output.mkdir(parents=True)
            (source / "doc").mkdir(parents=True)
            (source / "doc" / "internal.md").write_text("Internal fixture", encoding="utf-8")
            (output / "stale.html").write_text("Stale fixture", encoding="utf-8")
            for name in PUBLIC_FILES:
                shutil.copyfile(REPO_ROOT / name, source / name)
            script = worker / SYNC_SCRIPT.name
            shutil.copy2(SYNC_SCRIPT, script)

            # Keep the script's relative source and deletion target inside the fixture.
            subprocess.run([str(script)], cwd=worker, check=True, capture_output=True, text=True)

            synced_files = sorted(
                str(path.relative_to(output)) for path in output.rglob("*") if path.is_file()
            )
            self.assertEqual(synced_files, PUBLIC_FILES)
            for name in PUBLIC_FILES:
                self.assertEqual((output / name).read_bytes(), (source / name).read_bytes())


if __name__ == "__main__":
    unittest.main()
