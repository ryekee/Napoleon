"""Verify GA4 in the actual static pages before publishing."""
from html.parser import HTMLParser
from pathlib import Path
import re
import sys
from urllib.parse import parse_qs, urlsplit

MEASUREMENT_ID = "G-FW71T4GL2Y"


class GoogleTags(HTMLParser):
    def __init__(self):
        super().__init__()
        self.loaders = []
        self.configs = []
        self.inline = False

    def handle_starttag(self, tag, attrs):
        if tag != "script":
            return
        attributes = dict(attrs)
        if attributes.get("type", "").lower() not in ("", "text/javascript", "application/javascript", "module"):
            return
        self.inline = "src" not in attributes
        if not self.inline:
            url = urlsplit(attributes["src"] or "")
            if url.hostname == "www.googletagmanager.com" and url.path == "/gtag/js":
                self.loaders.append(parse_qs(url.query).get("id", []) if url.scheme == "https" else [])

    def handle_data(self, data):
        if self.inline:
            self.configs.extend(re.findall(
                r"""(?m)^\s*gtag\(\s*['"]config['"]\s*,\s*['"]([^'"]+)['"]""", data
            ))

    def handle_endtag(self, tag):
        if tag == "script":
            self.inline = False


def check(root):
    pages = set(root.rglob("index.html"))
    pages.add(root / "index.html")
    if (root / "404.html").is_file():
        pages.add(root / "404.html")
    errors = []
    for page in sorted(pages):
        if not page.is_file():
            errors.append(f"{page}: missing entry page")
            continue
        tags = GoogleTags()
        tags.feed(page.read_text(encoding="utf-8"))
        tags.close()
        legal = page.relative_to(root).parts[0] in ("privacy", "terms")
        expected = [] if legal else [MEASUREMENT_ID]
        if tags.loaders != [[tag] for tag in expected] or tags.configs != expected:
            errors.append(f"{page}: expected GA4 {expected}, found loaders={tags.loaders}, configs={tags.configs}")
    if errors:
        raise SystemExit("\n".join(errors))
    print(f"GA4 check passed: {len(pages)} pages in {root}")


if __name__ == "__main__":
    check(Path(sys.argv[1]))
