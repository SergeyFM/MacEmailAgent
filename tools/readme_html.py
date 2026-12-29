#!/usr/bin/env python3
"""Generate README.html from README.md (single-file, styled, SELF-CONTAINED:
every local image is embedded as a base64 data URI, so the file travels and
renders standalone — release archives ship it without sibling folders).

Usage: python3 tools/readme_html.py [input.md] [output.html]
Defaults: README.md -> README.html
"""
import base64
import html as html_utils
import mimetypes
import pathlib
import re
import sys

import markdown

CSS = """
:root { color-scheme: light dark; --paper:#fff; --ink:#192443; --heading:#06183a;
        --accent:#124ec3; --rule:#d6dfea; --tint:#f3f6fc; --stripe:#f9faff; }
@media (prefers-color-scheme: dark) {
  :root { --paper:#101624; --ink:#dce4f6; --heading:#fff; --accent:#97bfff;
          --rule:#35415d; --tint:#1f2b41; --stripe:#161e30; }
}
body { font: 16px/1.58 -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif;
       max-width: 880px; margin:auto; padding: 32px 5% 64px; color:var(--ink);
       background:var(--paper); overflow-wrap:anywhere; }
h1,h2,h3 { color:var(--heading); line-height:1.18; letter-spacing:-.025em; scroll-margin-top:1em; }
h1 { font-size:clamp(2rem,5vw,3rem); margin:0 0 .25em; }
h1 + p { font-size:1.15em; margin:.5em 0; }
h2 { font-size:1.7em; margin:1.8em 0 .75em; padding-top:.9em; border-top:1px solid var(--rule); }
h3 { font-size:1.23em; margin:1.6em 0 .5em; }
a { color:var(--accent); text-underline-offset:.18em; }
img { display:block; width:100%; height:auto; border-radius:12px; margin:1.3em 0; }
code { font: .9em/1.5 ui-monospace, SFMono-Regular, Menlo, monospace;
       background:var(--tint); padding:2px 5px; border-radius:4px; }
pre { background:var(--tint); padding:1em; border-radius:10px; overflow:auto; }
pre code { background:none; padding:0; }
table { border-collapse:collapse; margin:1em 0; width:100%; font-size:.94em; }
th,td { border-bottom:1px solid var(--rule); padding:.65em .8em; text-align:left; vertical-align:top; }
th { background:var(--tint); }
td:first-child { width:34%; }
tr:nth-child(even) td { background:var(--stripe); }
ol,ul { padding-left:1.4em; }
li { margin:.48em 0; }
li::marker { color:var(--accent); font-weight:700; }
@media (max-width:560px) {
  body { padding-top:20px; font-size:15px; }
  th,td { padding:.5em .35em; }
}
"""


def embed_images(body: str, base: pathlib.Path) -> str:
    """v0.14: rewrite local <img src="…"> to base64 data URIs so the HTML is
    one self-contained file. Remote (http…) and data: srcs pass through."""
    def repl(m: re.Match) -> str:
        tag, src = m.group(0), m.group(1)
        if src.startswith(("http://", "https://", "data:")):
            return tag
        path = (base / src).resolve()
        if not path.is_file():
            print(f"warning: image not found: {src}", file=sys.stderr)
            return tag
        mime = mimetypes.guess_type(path.name)[0] or "application/octet-stream"
        b64 = base64.b64encode(path.read_bytes()).decode("ascii")
        return tag.replace(f'src="{src}"', f'src="data:{mime};base64,{b64}"')

    return re.sub(r'<img[^>]*\bsrc="([^"]+)"[^>]*>', repl, body)


def main() -> int:
    src = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else "README.md")
    dst = pathlib.Path(sys.argv[2] if len(sys.argv) > 2 else "README.html")
    text = src.read_text(encoding="utf-8")
    # The offline copy travels with the app, so take readers to installation.
    text = text.replace("[**Download for Apple silicon**](https://github.com/SergeyFM/MacEmailAgent/releases/latest) · ", "")
    body = markdown.markdown(
        text,
        extensions=["tables", "fenced_code", "sane_lists", "attr_list", "toc"],
    )
    body = embed_images(body, src.resolve().parent)
    skill = "skills/macemailagent-setup/SKILL.md"
    if f'href="{skill}"' in body:
        instructions = html_utils.escape((src.resolve().parent / skill).read_text(encoding="utf-8"))
        body = body.replace(f'href="{skill}"', 'href="#setup-skill"')
        body = body.replace('<h2 id="setup-skill">Setup skill</h2>',
                            '<h2 id="setup-skill">Setup skill</h2>'
                            '<details><summary>Show instructions to copy into your agent</summary>'
                            f'<pre style="white-space:pre-wrap">{instructions}</pre></details>')
    html = (
        "<!DOCTYPE html>\n<html lang=\"en\">\n<head>\n<meta charset=\"utf-8\">\n"
        "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">\n"
        f"<title>{src.stem} — MacEmailAgent</title>\n"
        f"<style>{CSS}</style>\n</head>\n<body>\n{body}\n</body>\n</html>\n"
    )
    dst.write_text(html, encoding="utf-8")
    print(f"wrote {dst} ({len(html)} bytes)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
