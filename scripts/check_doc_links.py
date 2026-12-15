"""Fail on a relative Markdown link to a missing file, or a docs/*.md that docs/README.md does not list."""
import os
import re
import subprocess
import sys

os.chdir(sys.argv[1] if len(sys.argv) > 1 else ".")
LOCAL_ONLY = "docs/pre-migration-state/"  # git-ignored on purpose; records still cite it
LINK = re.compile(r"\]\(([^)#\s]+)(?:#[^)]*)?\)")
tracked = subprocess.check_output(["git", "ls-files"], text=True).split("\n")
known = set(tracked) | {os.path.dirname(f) for f in tracked}
pages = subprocess.check_output(["git", "ls-files", "*.md"], text=True).split()


def targets(page):
    with open(page, encoding="utf-8") as fh:
        text = re.sub(r"```.*?```", "", fh.read(), flags=re.S)
    for link in LINK.findall(text):
        if not re.match(r"[a-z]+:", link):
            yield link, os.path.normpath(os.path.join(os.path.dirname(page), link))


bad = [f"{p}: broken link {link}" for p in pages if os.path.exists(p) for link, path in targets(p) if path not in known and not path.startswith(LOCAL_ONLY)]
listed = {path for _, path in targets("docs/README.md")}
bad += [f"{p}: not listed in docs/README.md" for p in pages if re.fullmatch(r"docs/(?!README)[^/]+\.md", p) and p not in listed]
if bad:
    sys.exit("\n".join(bad))
print(f"doc links: {len(pages)} pages ok")
