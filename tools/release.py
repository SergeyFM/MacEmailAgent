"""Package an already-built app with the offline manual and example settings."""
from pathlib import Path
import base64
import hashlib
import json
import plistlib
import re
import subprocess
import tempfile
import zipfile

root = Path(__file__).resolve().parents[1]
app = root / "build/MacEmailAgent.app"
version = plistlib.loads((app / "Contents/Info.plist").read_bytes())["CFBundleShortVersionString"]
assert version == (root / "build/VERSION").read_text().strip()
assert version == plistlib.loads((root / "Info.plist").read_bytes())["CFBundleShortVersionString"]
target = root / "releases" / f"MacEmailAgent-{version}.zip"
target.parent.mkdir(exist_ok=True)
guide = root / "README.html"
template = root / "settings-example.json"
html = guide.read_text()
images = re.findall(r'<img\b[^>]*src="([^"]+)"', html)
assert len(images) >= 3 and not re.search(r'<(?:script|link|iframe)\b|href="(?!#)', html, re.I)
for image in images:
    assert image.startswith("data:image/png;base64,")
    assert base64.b64decode(image.split(",", 1)[1], validate=True).startswith(b"\x89PNG")

def verify(obj):
    if isinstance(obj, dict):
        for key, value in obj.items():
            if re.search(r"password|secret|token$|apikey|chatid", key, re.I):
                assert not value, key
            verify(value)
    if isinstance(obj, list):
        for item in obj:
            verify(item)

sample = json.loads(template.read_text())
verify(sample)
assert sample["accounts"] == [] and not sample["tlsIgnoreCertErrors"]
assert sample["llm"]["autoRun"] is False
assert (app / "Contents/Resources/settings-example.json").read_bytes() == template.read_bytes()
skill = root / "skills/macemailagent-setup"
files = [skill / "SKILL.md", skill / "agents/openai.yaml"]
assert "name: macemailagent-setup" in files[0].read_text()
assert "TODO" not in files[0].read_text()
with tempfile.TemporaryDirectory(dir=target.parent) as temp:
    stage = Path(temp)
    archive = stage / target.name
    with zipfile.ZipFile(archive, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as z:
        for path in sorted(app.rglob("*")):
            name = path.relative_to(app.parent)
            assert not path.is_symlink()
            if path.is_file() and not any(p.startswith(".") for p in name.parts):
                z.write(path, name)
        z.write(template, "settings-example.json")
        z.write(guide, "readme.html")
        for path in files:
            z.write(path, path.relative_to(skill.parent))
    with zipfile.ZipFile(archive) as z:
        assert z.testzip() is None
        assert {n.split("/")[0] for n in z.namelist()} == {app.name, "settings-example.json", "readme.html", skill.name}
        assert not any(part.startswith((".", "__MACOSX")) for n in z.namelist() for part in n.split("/"))
        assert z.getinfo(app.name + "/Contents/MacOS/MacEmailAgent").external_attr >> 16 & 0o111
    subprocess.run(["unzip", "-q", str(archive), "-d", str(stage)], check=True)
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(stage / app.name)], check=True)
    archive.replace(target)
print(target.name, hashlib.sha256(target.read_bytes()).hexdigest())
