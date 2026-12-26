import sys
import tempfile
import unittest
import xml.etree.ElementTree as ET
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "script"))
from appcast_notes import SPARKLE, descriptions, embed


class AppcastNotesTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.feed = Path(temp.name) / "appcast.xml"
        self.feed.write_text(f"""<rss xmlns:sparkle="{SPARKLE}">
            <channel><item>
                <sparkle:version>89</sparkle:version>
                <description>old</description>
                <enclosure url="https://example.com/Napoleon.dmg" sparkle:edSignature="original"/>
            </item></channel></rss><!-- sparkle-signatures: stale -->""", encoding="utf-8")

    def test_localized_notes_and_xml_escaping(self):
        notes = """## 中文
- 支持更新
## English
### Changes
- Close <window> & reopen `Napoleon`.
* **Faster** switching. ]]>
## 繁體中文
- 支援更新
## Français
- Mise à jour
## 日本語
- アップデート"""
        embed(self.feed, notes.replace("\n", "\r\n"))
        self.assertNotIn("sparkle-signatures:", self.feed.read_text(encoding="utf-8"))
        item = ET.parse(self.feed).find("./channel/item")
        self.assertEqual(item.findtext(f"{{{SPARKLE}}}version"), "89")
        self.assertEqual(item.find("enclosure").get(f"{{{SPARKLE}}}edSignature"), "original")
        nodes = item.findall("description")
        self.assertTrue(all(node.get(f"{{{SPARKLE}}}format") == "plain-text" for node in nodes))
        self.assertEqual([(node.get("{http://www.w3.org/XML/1998/namespace}lang"), node.text)
                          for node in nodes], [
            ("en", "Changes\n• Close <window> & reopen Napoleon.\n• Faster switching. ]]>"),
            ("zh-Hans", "• 支持更新"), ("zh-Hant", "• 支援更新"),
            ("fr", "• Mise à jour"), ("ja", "• アップデート"),
        ])

    def test_unlabelled_english_and_missing_translations(self):
        self.assertEqual(descriptions("A fix.\n## 简体中文\n修复。\n## 日本語\n"),
                         {"en": "A fix.", "zh-Hans": "修复。"})

    def test_invalid_notes_do_not_overwrite_feed(self):
        original = self.feed.read_bytes()
        for notes in ("## English\n\n## 中文", "test\x00"):
            with self.assertRaises((ValueError, ET.ParseError)):
                embed(self.feed, notes)
            self.assertEqual(self.feed.read_bytes(), original)

    def test_ambiguous_feed_is_rejected(self):
        self.feed.write_text("<rss><channel><item/><item/></channel></rss>")
        with self.assertRaisesRegex(ValueError, "single release"):
            embed(self.feed, "Changes")


if __name__ == "__main__":
    unittest.main()
