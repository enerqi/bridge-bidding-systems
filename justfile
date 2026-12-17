# Guide for Just *task* runner
# Not specifically a build tool (e.g file resource to file resource build graph like Make)
# https://just.systems/man/en/chapter_20.html
set shell := ["nu", "-c"]
set unstable  # [script] recipes - https://github.com/casey/just/issues/1479

# Bare `[script]` recipes run under this; `[script("nu")]` names its own interpreter and is unaffected.
# `python` alone is not a reliable cross-platform lookup (python/python3/python3.x); uv resolves and
# downloads on every platform, and --no-project keeps it off this repo's venv - bml2html.py and its
# `bml` module are stdlib-only, so the build needs no project dependencies at all.
set script-interpreter := ["uv", "run", "--no-project", "-p", "3.14", "python"]

bml_home := env_var_or_default("BML_TOOLS_DIRECTORY", replace(home_directory(), "\\", "/") + "/dev/bml")

# `bridge-markup` is the ODIN implementation of BML and is what `bml` builds with now: its command-line tool
# `bml2html` (`cmd/bml2html.odin` there, built by its `build-bml2html` recipe). The python above stays the
# reference (`just bml-py` renders with it, `just bml-parity` byte-compares the two over the whole corpus).
markup_home := env_var_or_default("MARKUP_HOME", replace(home_directory(), "\\", "/") + "/dev/bridge-markup")
bml2html_exe := markup_home + "/target/release/bml2html.exe"

# The deal simulator and the desktop workbench were `deal-simulations/odin-sims` here, reached as the `sims`
# module, until 2026-10-22. They are their own repository now, enerqi/bridge-workbench (~/dev/bridge-workbench),
# whose justfile has the `gen-all-cards` / `gen-some` / `gen-one` recipes that regenerate w:/deals.

#
# BML -> HTML. This used to be a `doit` build (dodo.py, a .doit.db of file hashes and a
# .include-deps.json cache of every file's `#INCLUDE` directives) and is now an unconditional rebuild,
# because the dependency tracking cost more than the work it was skipping. Measured, 19 .bml files:
#
#     doit, everything already up to date (no-op) ......... 2.68s
#     doit -a, forced rebuild of all 46 tasks .............. 2.54s
#     python bml2html.py, 19 subprocesses in parallel ...... 0.41s
#     bml2html.exe, 19 files in ONE process ................ 0.03s
#
# The last line is the Odin renderer (`bridge-markup`'s `bml2html`). The python needed a process
# PER FILE because its `bml` module keeps parse state in module globals; the Odin library owns its state
# per parse, so the corpus is 19 tasks on one thread pool. Output is byte-identical, CRLF included.
#
# Only ONE file in the corpus has `#INCLUDE` directives (bidding-system.bml, 13 of them), so the
# include cache existed to produce 18 empty lists -- and it could not be a doit `file_dep` anyway,
# being one shared file rewritten by unrelated .bml edits, which is why dodo.py depended on task
# ORDER instead. All of that is gone.
#
# What is deliberately NOT rebuilt conditionally, and why each still needs a guard:
#   - bml.css is copied only when it differs, because `watch` fires on .css writes too and an
#     unconditional copy into the watched directory would retrigger the build forever.
#   - `publish` skips unchanged files, because W: is the web-server volume and that is the one copy
#     here whose cost is not local disk.
#

# The web-server volume dodo.py hard-coded as W:/. Overridable so a dry run can target a scratch dir.
web_root := env_var_or_default("BML_PUBLISH_DIR", "w:/")

# alias for typing `just w`
alias w := watch

# Rebuilds and republishes on every save, as the doit loop did. `just bml` alone if W: is not mounted.
# ---
# rebuild (and publish) the bml docs whenever a .bml or .css file changes
[group('bml')]
watch:
    watchexec --no-global-ignore --exts bml,css just publish

# FILES defaults to every *.bml; name a subset to convert just those, e.g. `just bml nt-bidding.bml`.
# One process for the whole corpus - see the note above on why the python could not be.
# ---
# convert *.bml -> *.html (one process, one thread per file) and refresh bml.css from the bml tools directory
[group('bml')]
[script]
bml *FILES:
    import os, subprocess, sys
    from glob import glob

    exe = os.path.normpath(r"{{bml2html_exe}}")
    # Built by bridge-markup's own recipe, so the build command and the target directory are defined in one
    # place. That recipe compares the exe against its sources and the flags it was built with, so this is
    # ~0.15s when nothing changed - it used to be an unconditional 2.9s odin build, i.e. ~99% of a `watch`
    # iteration, against 0.03s to render all 19 files.
    markup = r"{{markup_home}}"
    if not os.path.isfile(os.path.join(markup, "justfile")):
    	sys.exit("no bridge-markup checkout at " + markup + " - clone enerqi/bridge-markup or set MARKUP_HOME")
    build = ["just", "--justfile", os.path.join(markup, "justfile"), "--working-directory", markup, "build-bml2html"]
    if subprocess.run(build, stdout=subprocess.DEVNULL).returncode != 0:
    	sys.exit("could not build " + exe)

    files = r"""{{FILES}}""".split() or sorted(glob("*.bml"))
    missing = [f for f in files if not os.path.isfile(f)]
    if missing:
    	sys.exit("no such bml file: " + ", ".join(missing))

    # Run from HERE, not from the markup checkout: `#INCLUDE` and the output paths both resolve against
    # the working directory, exactly as they did under bml2html.py. It prints its own count and timing.
    if subprocess.run([exe] + files).returncode != 0:
    	sys.exit("bml2html failed")

    # The stylesheet, plus the look chosen in the workbench's Settings when there is one: `bml-look.css` here is
    # a `:root` block redefining the sheet's `--bml-*` tokens, appended so it wins. The html is untouched.
    # Written only when the CONTENT differs, not by mtime: this build rewrites every output unconditionally, so
    # an mtime comparison would always say "newer" - and `watch` would rebuild forever on its own css write.
    css = "bml.css"
    look = "bml-look.css"
    source = os.path.join(r"{{bml_home}}", css)
    if os.path.isfile(source):
    	with open(source, "rb") as f:
    		want = f.read()
    	if os.path.isfile(look):
    		with open(look, "rb") as f:
    			want += b"\n" + f.read()
    	have = None
    	if os.path.isfile(css):
    		with open(css, "rb") as f:
    			have = f.read()
    	if have != want:
    		with open(css, "wb") as f:
    			f.write(want)
    		print("refreshed " + css + (" (with " + look + ")" if os.path.isfile(look) else ""))

# The python reference, kept runnable: it is the oracle `bml-parity` compares against, and the escape
# hatch if the Odin renderer is ever suspected. One subprocess per file because the `bml` module
# accumulates module-global state (`bml.content` / `bml.meta`) across `content_from_file`, so a single
# process cannot safely convert several documents. Writes the same *.html in place - run `just bml`
# afterwards to put the Odin output back.
# ---
# convert *.bml -> *.html with the PYTHON reference implementation (slower; the parity oracle)
[group('bml')]
[script]
bml-py *FILES:
    import os, subprocess, sys, time
    from concurrent.futures import ThreadPoolExecutor
    from glob import glob

    tools = r"{{bml_home}}"
    bml2html = os.path.join(tools, "bml2html.py")
    if not os.path.isfile(bml2html):
    	sys.exit("no bml2html.py under " + tools + " - clone enerqi/bml or set BML_TOOLS_DIRECTORY")

    files = r"""{{FILES}}""".split() or sorted(glob("*.bml"))
    missing = [f for f in files if not os.path.isfile(f)]
    if missing:
    	sys.exit("no such bml file: " + ", ".join(missing))

    # Subprocesses, so the pool is not fighting the GIL for anything that matters.
    started = time.perf_counter()
    with ThreadPoolExecutor(max_workers=min(16, os.cpu_count() or 4)) as pool:
    	codes = list(pool.map(lambda f: subprocess.run([sys.executable, bml2html, f]).returncode, files))
    failed = [f for f, code in zip(files, codes) if code != 0]
    if failed:
    	sys.exit("bml2html failed for: " + ", ".join(failed))

    print("built %d html in %.2fs (python reference)" % (len(files), time.perf_counter() - started))

# Divergence between the two implementations is the real risk of the port, and it is silent: a wrong
# page still renders. The harness lives in the markup repo (it owns the renderer and its goldens) and
# reads this corpus through BRIDGE_DIR; it renders every file BOTH ways and compares the bytes, so it
# needs no .html on disk here and touches none.
# ---
# byte-compare the Odin renderer against the python reference over the whole .bml corpus
[group('bml')]
bml-parity *FILES:
    just --justfile {{markup_home}}/justfile --working-directory {{markup_home}} parity {{FILES}}

# The published set is a hand-picked subset of the corpus, not every root document.
# ---
# copy the published documents + bml.css to the web-server volume (default w:/, else BML_PUBLISH_DIR)
[group('bml')]
[script]
publish DEST=web_root: bml
    import os, sys
    from shutil import copy2

    PUBLISHED = [
    	"bidding-system.html",
    	"precision-club.html",
    	"scanian-natural.html",
    	"squad-system.html",
    	"youth-improvements.html",
    	"alternatives.html",
    	"system-research.html",
    	"weak-strong-club.bboalert",
    	"bml.css",
    ]

    # A page's own stylesheets (`#+CSS: mine.css`) go with it: every relative stylesheet a published page links,
    # beside bml.css. Read from the built html, so the list cannot disagree with what the pages ask for.
    import re
    for page in [name for name in PUBLISHED if name.endswith(".html") and os.path.isfile(name)]:
    	with open(page, encoding="utf-8") as f:
    		for href in re.findall(r'<link rel="stylesheet" type="text/css" href="([^"]+)"', f.read()):
    			if href not in PUBLISHED and ":" not in href and not href.startswith("/"):
    				PUBLISHED.append(href)

    dest = r"{{DEST}}"
    if not os.path.isdir(dest):
    	sys.exit(dest + " is not mounted - `just bml` builds without publishing")

    # CONTENT, not mtime: `bml` rewrites every .html on every run, so by mtime everything would always
    # look newer and the whole set would cross the wire on each save. Reading the local copy back is
    # far cheaper than writing to W: needlessly.
    def same_bytes(a, b):
    	if not os.path.exists(b) or os.path.getsize(a) != os.path.getsize(b):
    		return False
    	with open(a, "rb") as fa, open(b, "rb") as fb:
    		return fa.read() == fb.read()

    copied = 0
    for name in PUBLISHED:
    	if not os.path.isfile(name):
    		if name.endswith(".css") and name != "bml.css":
    			sys.exit(name + " is linked by a page (#+CSS:) but is not in the notes folder")
    		sys.exit("nothing to publish at " + name + " - run `just bml` first")
    	target = os.path.join(dest, name)
    	if same_bytes(name, target):
    		continue
    	os.makedirs(os.path.dirname(target) or dest, exist_ok=True)
    	copy2(name, target)
    	copied += 1
    	print("published " + name)

    print("%d of %d files copied to %s" % (copied, len(PUBLISHED), dest))

# Only the .html beside a .bml of the same name, plus the copied bml.css -- never the whole *.html
# glob, which would also take hand-authored pages that no .bml generates.
# ---
# delete the generated html and the copied bml.css
[group('bml')]
[script]
bml-clean:
    import os
    from glob import glob

    removed = 0
    for path in [os.path.splitext(f)[0] + ".html" for f in sorted(glob("*.bml"))] + ["bml.css"]:
    	if os.path.exists(path):
    		os.remove(path)
    		removed += 1
    print("removed %d generated file(s)" % removed)

#
# The APPS that read this corpus -- the panel quiz, the optimal-point-count app and the six
# datastar quiz ports -- live in their own repo now: ~/dev/bridge-system-apps (`just quiz`,
# `just dsquiz serve`, ... are run from there). They find this corpus through BRIDGE_SYSTEM_HOME,
# which defaults to this checkout's path; nothing here points back at them. `just mod` paths are
# literal strings -- no variable, no env-var expansion -- so a cross-repo module would have had to
# hard-code a machine-specific path, which is why the split is clean rather than cross-linked.
#

#
# Legacy tcl deal.exe + tcl script handling
#

deals_output_dir := env_var_or_default("DEALS_OUTPUT_DIR", "w:/deals/")

# `uv run --script`, not a bare `uv run`: the root pyproject.toml left with the apps, and both of
# these scripts carry their own PEP 723 inline metadata (docopt), so they resolve standalone.

# regenerate all deal simulations. Output html to web server
[group('legacy')]
[script("nu")]
_py-regen:
    cd {{justfile_directory()}}/deal-simulations/tcl-sims
    uv run --script regen-html-deals.py {{deals_output_dir}}

# generate 48 deals for TCL_SCRIPT (a filename in deal-simulations/tcl-sims). Output to current dir as html.
[group('legacy')]
[script("nu")]
_py-run-scratch TCL_SCRIPT:
    cd {{justfile_directory()}}/deal-simulations/tcl-sims
    uv run --script run-deal.py --deal-count 48 --deal-script-path {{justfile_directory()}}/deal-simulations/tcl-sims/{{TCL_SCRIPT}} --html-output-path {{justfile_directory()}}/{{TCL_SCRIPT}}.html
