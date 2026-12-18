#!/usr/bin/env python3
# Copyright 2026 Gale contributors
# SPDX-License-Identifier: LGPL-2.1-or-later
"""Builds Gale's website into a directory.

  site/build.py OUT

The privacy policy page is made from PRIVACY.md, so that there is
only one copy of its text. Needs the Python "markdown" package.
"""
import pathlib, shutil, sys
import markdown

site = pathlib.Path(__file__).resolve().parent
root = site.parent
out = pathlib.Path(sys.argv[1])
out.mkdir(parents=True, exist_ok=True)

for name in ("index.html", "style.css", "logo-120.png"):
    shutil.copy(site / name, out / name)
for name in ("main.png", "all-inboxes-dark.png"):
    shutil.copy(root / "docs" / "screenshots" / name, out / name)

PAGE = """<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Privacy policy – Gale Mail</title>
<link rel="icon" href="logo-120.png">
<link rel="stylesheet" href="style.css">
</head>
<body>
<header>
  <img src="logo-120.png" alt="">
  <a class="brand" href="./">Gale Mail</a>
  <nav>
    <a href="privacy.html">Privacy policy</a>
    <a href="https://github.com/dragosboca/gale">Source code</a>
  </nav>
</header>
<main><article>
{body}
</article></main>
<footer>
  © 2026 Gale contributors ·
  <a href="./">Gale Mail</a> ·
  <a href="https://github.com/dragosboca/gale/commits/main/PRIVACY.md">History of this policy</a>
</footer>
</body>
</html>
"""
body = markdown.markdown((root / "PRIVACY.md").read_text(encoding="utf-8"))
(out / "privacy.html").write_text(PAGE.format(body=body), encoding="utf-8")
# The custom domain GitHub Pages serves the site on
(out / "CNAME").write_text("gale.cloudsolutions.consulting\n")
# No Jekyll processing on GitHub Pages
(out / ".nojekyll").write_text("")
