"""KO_DIR=/path/to/emulator python3 tools/check-screenshots.py [git-ref]

Compare a fixed fixture to HEAD or another revision in the same emulator.
On a mismatch, keep both PNGs in the printed directory for inspection.
"""
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
ko = Path(os.environ["KO_DIR"]).resolve()
ref = sys.argv[1] if len(sys.argv) > 1 else "HEAD"
work = Path(tempfile.mkdtemp(prefix="batterylog-"))
print("Screenshot directory", work, flush=True)
base = work / "base"
base.mkdir()
archive = work / "source.tar"
subprocess.run(["git", "archive", "-o", archive, ref], cwd=root, check=True)
subprocess.run(["tar", "-xf", archive, "-C", base], check=True)

for size in ("600x800", "1024x768"):
    width, height = size.split("x")
    for name, source in (("before", base), ("after", root)):
        home = work / (size + name)
        (home / "patches").mkdir(parents=True)
        shutil.copy(root / "tools/render.lua", home / "patches/2-batterylog.lua")
        (home / "settings.reader.lua").write_text('return {quickstart_shown_version=999999999999}')
        # Older revisions kept the page module at the plugin root.
        page_module = "bl_page" if (source / "bl_page.lua").is_file() else "batterylog/page"
        env = dict(os.environ, KO_HOME=str(home), BL_SOURCE=str(source), BL_OUTPUT=str(home),
                   BL_PAGE_MODULE=page_module,
                   SDL_VIDEODRIVER="dummy", SDL_VIDEO_DRIVER="dummy", SDL_RENDER_DRIVER="software",
                   EMULATE_READER_W=width, EMULATE_READER_H=height, EMULATE_READER_DPI="160",
                   TZ="UTC", LC_ALL="C")
        subprocess.run(["./luajit", "reader.lua"], cwd=ko, env=env, timeout=30, check=True)
    for page in ("days", "level"):
        before = work / f"{size}before-{page}.png"
        after = work / f"{size}after-{page}.png"
        if not before.stat().st_size or before.read_bytes() != after.read_bytes():
            sys.exit(f"{page} screenshot changed at {size}")
    print(size, "matches", ref)
shutil.rmtree(work)
