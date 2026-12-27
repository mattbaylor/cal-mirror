#!/usr/bin/env python3
"""Ask App Store Connect whether a version is live, and stamp the changelog.

Exits 0 and prints nothing actionable when there is nothing to do, so the
scheduled workflow is quiet until the day it matters.
"""
import base64, json, os, re, sys, time, urllib.request, urllib.error
from cryptography.hazmat.primitives import serialization, hashes
from cryptography.hazmat.primitives.asymmetric import ec, utils as asym_utils

APP = "6787358036"
PAGE = "site/changelog.html"
# The German page carries the same entries in German words. Nothing stamped it
# until 27 Dec 2026, which is how it went on calling 2.0 "In Prüfung" for three
# months after it shipped.
DE_PAGE = "site/de/changelog.html"
DE_MONTHS = ["Januar", "Februar", "März", "April", "Mai", "Juni", "Juli",
             "August", "September", "Oktober", "November", "Dezember"]
HOME = "site/index.html"
LIVE = {"READY_FOR_DISTRIBUTION", "READY_FOR_SALE"}

# Which version to watch is read off the changelog itself — whichever entry
# carries the "In review" pill. Hardcoding it here meant the workflow's commit
# messages still said 1.3.0 while 1.4.0 was the one in review, and nobody
# noticed because the watcher is a no-op almost every time it runs.
PILL = re.compile(r'<h2>([0-9][0-9.]*)</h2>\s*<span class="tag">In review</span>')

# Copy that is only true while a version is unreleased is wrapped in these, so
# it can be removed without hand-editing prose on the day review clears.
#
# Tag the version it belongs to — <!--UNRELEASED:1.4.1-->. Untagged blocks are
# still honored, but only cleared once nothing at all is pending: with two
# versions in review, a global marker means the first one to ship leaves its own
# "waiting on review" note standing, which is how 1.4.0 briefly told people its
# features were source-only after it had shipped.
UNRELEASED = re.compile(
    r'[ \t]*<!--UNRELEASED(?::([0-9][0-9.]*))?-->.*?<!--/UNRELEASED-->[ \t]*\n?', re.S)


def strip_unreleased(text, version, nothing_pending):
    def repl(m):
        tag = m.group(1)
        if tag == version:               # this version just shipped
            return ""
        if tag is None and nothing_pending:
            return ""
        return m.group(0)                # belongs to something still in review
    return UNRELEASED.sub(repl, text)

def token():
    key_id = os.environ["ASC_KEY_ID"]
    issuer = os.environ["ASC_ISSUER_ID"]
    pem = base64.b64decode(os.environ["ASC_KEY_P8"])
    priv = serialization.load_pem_private_key(pem, password=None)
    b64 = lambda d: base64.urlsafe_b64encode(d).rstrip(b"=")
    hdr = b64(json.dumps({"alg": "ES256", "kid": key_id, "typ": "JWT"}, separators=(",", ":")).encode())
    now = int(time.time())
    pay = b64(json.dumps({"iss": issuer, "iat": now, "exp": now + 600,
                          "aud": "appstoreconnect-v1"}, separators=(",", ":")).encode())
    r, s = asym_utils.decode_dss_signature(priv.sign(hdr + b"." + pay, ec.ECDSA(hashes.SHA256())))
    return (hdr + b"." + pay + b"." + b64(r.to_bytes(32, "big") + s.to_bytes(32, "big"))).decode()

def get(path, tok):
    req = urllib.request.Request("https://api.appstoreconnect.apple.com" + path,
                                 headers={"Authorization": "Bearer " + tok})
    return json.load(urllib.request.urlopen(req))

def main():
    src = open(PAGE).read()
    pending = PILL.findall(src)
    if not pending:
        print(f"{PAGE} carries no 'In review' pill — nothing to do.")
        return 0
    # Two versions can be waiting at once — 1.4.1 submitted while 1.4.0 is still
    # in review. Take the lowest, which is the one that clears first; the next
    # scheduled run picks up the one after it.
    version = min(pending, key=lambda v: tuple(int(x) for x in v.split(".")))
    if len(pending) > 1:
        print("pending: %s — taking %s" % (", ".join(pending), version))
    print(f"watching {version}")

    tok = token()
    states = {}
    for v in get(f"/v1/apps/{APP}/appStoreVersions?limit=20", tok).get("data", []):
        a = v["attributes"]
        if a.get("versionString") == version:
            states[a.get("platform")] = a.get("appVersionState") or a.get("appStoreState")
    if not states:
        print(f"No {version} versions found.")
        return 0

    print("state:", ", ".join(f"{k}={v}" for k, v in sorted(states.items())))
    if not all(s in LIVE for s in states.values()):
        print("Not live on every platform yet.")
        return 0

    # Approved everywhere — swap the pill for today's date.
    today = time.strftime("%-d %B %Y")
    # Anchored to this version's heading: rewriting the first pill in document
    # order would stamp the newest entry, not the one that actually shipped.
    stamp = re.compile(r'(<h2>' + re.escape(version) + r'</h2>)\s*'
                       r'<span class="tag">In review</span><span class="date">submitted [^<]*</span>')
    out, n = stamp.subn(r'\1<span class="date">' + today + '</span>', src, count=1)
    if n != 1:
        print("::error::could not rewrite the pill — markup changed?")
        return 1
    # Only clear the "not on the App Store yet" copy once nothing is still
    # waiting — with another version in review those notes are still true.
    still_pending = PILL.findall(out)
    if still_pending:
        print("still in review: %s" % ", ".join(still_pending))
    open(PAGE, "w").write(strip_unreleased(out, version, not still_pending))

    home = open(HOME).read()
    stripped = strip_unreleased(home, version, not still_pending)
    if stripped != home:
        open(HOME, "w").write(stripped)
        print(f"removed {version} notes from {HOME}")

    # Move the "On the App Store" tag onto the version that is now current.
    # It answers "which one do I get if I tap Download", so leaving it on the
    # previous release tells every visitor something false — and nothing else
    # in the pipeline moves it.
    page = open(PAGE).read()
    TAG = '<span class="tag">On the App Store</span>'
    holder = re.search(r'<h2>([0-9][0-9.]*)</h2>(?:(?!</div>).)*?'
                       + re.escape(TAG), page, re.S)
    if holder and holder.group(1) != version:
        page = page.replace("\n      " + TAG, "", 1)
        anchor = re.compile(r'(<h2>' + re.escape(version) + r'</h2>'
                            r'<span class="date">[^<]*</span>)')
        page, moved = anchor.subn(r'\1\n      ' + TAG, page, count=1)
        if moved != 1:
            print("::error::could not move the App Store tag onto %s" % version)
            return 1
        open(PAGE, "w").write(page)
        print(f"moved the App Store tag from {holder.group(1)} to {version}")

    stamp_german(version, not still_pending)

    print(f"stamped {version} as released on {today}")
    with open(os.environ["GITHUB_OUTPUT"], "a") as fh:
        fh.write("released=true\n")
        fh.write(f"date={today}\n")
        fh.write(f"version={version}\n")
    return 0

def stamp_german(version, nothing_pending):
    """The same three edits on the German page: pill to date, UNRELEASED copy
    out, "Im App Store" onto the new version. A German page that does not match
    is a warning, not a failure: the English page is the one the release is
    judged by, and it has already been written."""
    try:
        page = open(DE_PAGE).read()
    except FileNotFoundError:
        return
    t = time.localtime()
    today = f"{t.tm_mday}. {DE_MONTHS[t.tm_mon - 1]} {t.tm_year}"
    pill = re.compile(r'(<h2>' + re.escape(version) + r'</h2>)\s*'
                      r'<span class="tag">In Prüfung</span><span class="date">eingereicht am [^<]*</span>')
    page, n = pill.subn(r'\1<span class="date">' + today + '</span>', page, count=1)
    if n != 1:
        print(f"::warning::{DE_PAGE} has no 'In Prüfung' pill for {version}; left as it is")
        return
    page = strip_unreleased(page, version, nothing_pending)
    TAG = '<span class="tag">Im App Store</span>'
    holder = re.search(r'<h2>([0-9][0-9.]*)</h2>(?:(?!</div>).)*?'
                       + re.escape(TAG), page, re.S)
    if holder and holder.group(1) != version:
        page = page.replace("\n      " + TAG, "", 1)
        anchor = re.compile(r'(<h2>' + re.escape(version) + r'</h2>'
                            r'<span class="date">[^<]*</span>)')
        page, moved = anchor.subn(r'\1\n      ' + TAG, page, count=1)
        if moved != 1:
            print(f"::warning::could not move the Im App Store tag onto {version} in {DE_PAGE}")
    open(DE_PAGE, "w").write(page)
    print(f"stamped {version} in {DE_PAGE}")

if __name__ == "__main__":
    sys.exit(main())
