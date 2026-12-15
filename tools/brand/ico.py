"""Packs the rendered 16, 32 and 48 pixel icons into favicon.ico of the perch-landing checkout next to this repository, or SITE if set, for browsers and tools that ask for /favicon.ico."""
import os, pathlib
from PIL import Image
here = pathlib.Path(__file__).resolve().parent
big = Image.open(here / "favicon-48.png").convert("RGBA")
site = pathlib.Path(os.environ.get("SITE") or here.parent.parent.parent / "perch-landing" / "site")
big.save(site / "favicon.ico", sizes=[(16, 16), (32, 32), (48, 48)],
         append_images=[Image.open(here / f"favicon-{n}.png").convert("RGBA") for n in (16, 32)])
for n in (16, 32, 48): (here / f"favicon-{n}.png").unlink()
print("wrote", site / "favicon.ico")
