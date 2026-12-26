"""Embed GitHub release notes in a single-release appcast. Run sign_update afterwards."""

import argparse
from pathlib import Path
import re
import xml.etree.ElementTree as ET

SPARKLE = "http://www.andymatuschak.org/xml-namespaces/sparkle"
ET.register_namespace("sparkle", SPARKLE)
HEADINGS = {
    "English": "en", "中文": "zh-Hans", "简体中文": "zh-Hans",
    "繁體中文": "zh-Hant", "Français": "fr", "日本語": "ja",
}


def descriptions(markdown):
    # As on the website, unlabelled content is English. Put it first for fallback.
    sections = {"en": []}
    active = "en"
    for line in markdown.splitlines():
        line = line.strip()
        if line.startswith("## ") and line[3:].strip() in HEADINGS:
            active = HEADINGS[line[3:].strip()]
            continue
        if line:
            line = re.sub(r"^#{1,6}\s+", "", line)
            line = re.sub(r"^[-*+]\s+", "• ", line)
            line = re.sub(r"`([^`]+)`|\*\*(.+?)\*\*", r"\1\2", line)
            sections.setdefault(active, []).append(line)
    return {lang: "\n".join(lines) for lang, lines in sections.items() if lines}


def embed(feed, markdown):
    notes = descriptions(markdown)
    if not notes:
        raise ValueError("Release notes are empty")
    # Parsing also drops the old feed signature comment. Keep the DMG signature.
    tree = ET.parse(feed)
    items = tree.findall("./channel/item")
    if len(items) != 1:
        raise ValueError("Expected a single release in the appcast")
    item = items[0]
    for old in item.findall("description"):
        item.remove(old)
    for lang, text in notes.items():
        attributes = {"xml:lang": lang, f"{{{SPARKLE}}}format": "plain-text"}
        ET.SubElement(item, "description", attributes).text = text
    ET.indent(tree, space="    ")
    data = ET.tostring(tree.getroot(), encoding="utf-8", xml_declaration=True)
    ET.fromstring(data)  # Reject invalid XML characters before overwriting the feed.
    feed.write_bytes(data)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("appcast", type=Path)
    parser.add_argument("notes", type=Path)
    args = parser.parse_args()
    try:
        embed(args.appcast, args.notes.read_text(encoding="utf-8-sig"))
    except (ValueError, OSError, ET.ParseError) as error:
        parser.error(str(error))
