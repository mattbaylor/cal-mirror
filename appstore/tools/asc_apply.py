#!/usr/bin/env python3
"""Bring an App Store Connect version in line with what is in this repo.

Creates the version if it is missing, sets the subtitle and privacy policy URL,
pushes the description, keywords, promotional text, release notes and the
marketing and support URLs, the notes for App Review with the sandbox tester
as the demo account (CM_DEMO_USER / CM_DEMO_PASS, from secrets), attaches a
build, and uploads any screenshots that are not already there. Optionally
submits for review.

Everything is idempotent and everything is checked before it is written: a field
that already matches is skipped and says so, so a second run is quiet and safe.

    CM_VERSION=1.4.1 CM_BUILD=10 python3 appstore/tools/asc_apply.py            # plan only
    CM_VERSION=1.4.1 CM_BUILD=10 CM_APPLY=1 python3 appstore/tools/asc_apply.py # write
    ... CM_APPLY=1 CM_SUBMIT=1 ...                                               # and submit
"""
import base64, hashlib, json, os, sys, time, urllib.request, urllib.error
from cryptography.hazmat.primitives import serialization, hashes
from cryptography.hazmat.primitives.asymmetric import ec, utils as asym_utils

APP = "6787358036"
API = "https://api.appstoreconnect.apple.com"
VERSION = os.environ.get("CM_VERSION", "1.4.1")
BUILD = os.environ.get("CM_BUILD", "10")
APPLY = os.environ.get("CM_APPLY") == "1"
SUBMIT = os.environ.get("CM_SUBMIT") == "1"
# Which platforms to touch. The two no longer share a build number or a
# release: on 28 Sept 2026 iOS was at build 15 in review while macOS 2.0 was
# live at 12, and a run for both planned to attach a Mac build that does not
# exist and to rewrite the live Mac version's description.
ONLY = {p.strip().upper() for p in os.environ.get("CM_PLATFORMS", "IOS,MAC_OS").split(",") if p.strip()}

# States in which a version is already out, or on its way out, and must not be
# edited by this tool. A live version's metadata is locked (ASC answers 409),
# and one mid-review is locked too; planning changes against either produces a
# plan that cannot be applied and invites someone to try. Said once, skipped.
UNTOUCHABLE = {"READY_FOR_DISTRIBUTION", "READY_FOR_SALE", "PROCESSING_FOR_DISTRIBUTION",
               "PENDING_DEVELOPER_RELEASE", "PENDING_APPLE_RELEASE",
               "WAITING_FOR_REVIEW", "IN_REVIEW", "REPLACED_WITH_NEW_VERSION"}
ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "appstore")

# Which metadata folder and screenshot folder feed each platform, and the
# display type App Store Connect files those screenshots under.
PLATFORMS = {
    "IOS":    dict(meta="ios", shots=[("iphone", "APP_IPHONE_65"),
                                      ("ipad", "APP_IPAD_PRO_3GEN_129")]),
    "MAC_OS": dict(meta="mac", shots=[("mac", "APP_DESKTOP")]),
}

# The listing's languages, and the folder under metadata/<platform>/ each one's
# text is in. A language without screenshots of its own shows the English ones.
LOCALES = {"en-US": "", "de-DE": "de"}

TOK = None
changes, problems = [], []
# Platforms whose version is live or in review, skipped on purpose — kept
# apart from a version that should exist and does not, which is a problem.
skipped_live = set()


def token():
    pem = base64.b64decode(os.environ["ASC_KEY_P8"])
    priv = serialization.load_pem_private_key(pem, password=None)
    b64 = lambda d: base64.urlsafe_b64encode(d).rstrip(b"=")
    hdr = b64(json.dumps({"alg": "ES256", "kid": os.environ["ASC_KEY_ID"], "typ": "JWT"},
                         separators=(",", ":")).encode())
    now = int(time.time())
    pay = b64(json.dumps({"iss": os.environ["ASC_ISSUER_ID"], "iat": now, "exp": now + 1200,
                          "aud": "appstoreconnect-v1"}, separators=(",", ":")).encode())
    r, s = asym_utils.decode_dss_signature(priv.sign(hdr + b"." + pay, ec.ECDSA(hashes.SHA256())))
    return (hdr + b"." + pay + b"." + b64(r.to_bytes(32, "big") + s.to_bytes(32, "big"))).decode()


def call(method, path, body=None, raw=None, headers=None):
    url = path if path.startswith("http") else API + path
    # The bearer is for App Store Connect only. A screenshot's upload
    # operations are pre-signed URLs on Apple's object storage, and S3
    # refuses a pre-signed request that also carries an Authorization
    # header — "400 Invalid request", which is how every 2.0 screenshot
    # upload failed on 17 Sept.
    h = {} if path.startswith("http") else {"Authorization": "Bearer " + TOK}
    data = None
    if body is not None:
        data = json.dumps(body).encode()
        h["Content-Type"] = "application/json"
    if raw is not None:
        data = raw
    h.update(headers or {})
    req = urllib.request.Request(url, data=data, headers=h, method=method)
    try:
        with urllib.request.urlopen(req) as r:
            txt = r.read()
            return json.loads(txt) if txt and txt[:1] in b"{[" else {}
    except urllib.error.HTTPError as e:
        detail = e.read().decode()[:600]
        problems.append(f"{method} {path} -> {e.code} {detail}")
        print(f"    ! {e.code} {method} {path}\n      {detail}")
        return None


def get(path):
    return call("GET", path) or {"data": []}


def read(platform, field, locale="en-US"):
    p = os.path.join(ROOT, "metadata", PLATFORMS[platform]["meta"], LOCALES[locale], field + ".txt")
    return open(p).read().strip("\n") if os.path.exists(p) else None


def want(label, current, desired, doit):
    """Write only when it differs, and always say which happened."""
    if current == desired:
        print(f"    = {label} already correct")
        return
    print(f"    ~ {label}: {(current or '')[:40]!r} -> {desired[:40]!r}")
    changes.append(label)
    if APPLY:
        doit()


# --------------------------------------------------------------------- version
def ensure_version(platform):
    """The version's id, or None to mean "leave this platform alone"."""
    for v in get(f"/v1/apps/{APP}/appStoreVersions?limit=40").get("data", []):
        a = v["attributes"]
        if a.get("versionString") == VERSION and a.get("platform") == platform:
            state = a.get("appVersionState") or a.get("appStoreState")
            if state in UNTOUCHABLE:
                print(f"    = version is {state}; leaving it alone")
                skipped_live.add(platform)
                return None
            print(f"    = version exists ({state})")
            return v["id"]
    print(f"    + create {platform} {VERSION}")
    changes.append(f"create {platform} {VERSION}")
    if not APPLY:
        return None
    r = call("POST", "/v1/appStoreVersions", {"data": {
        "type": "appStoreVersions",
        "attributes": {"platform": platform, "versionString": VERSION},
        "relationships": {"app": {"data": {"type": "apps", "id": APP}}}}})
    return r["data"]["id"] if r else None


def ensure_localization(vid, platform, locale="en-US"):
    locs = get(f"/v1/appStoreVersions/{vid}/appStoreVersionLocalizations?limit=20").get("data", [])
    loc = next((l for l in locs if l["attributes"].get("locale") == locale), None)
    fields = {"description": read(platform, "description", locale),
              "keywords": read(platform, "keywords", locale),
              "whatsNew": read(platform, "whats_new", locale),
              "promotionalText": read(platform, "promotional_text", locale),
              "marketingUrl": read(platform, "marketing_url", locale),
              "supportUrl": read(platform, "support_url", locale)}
    if locale != "en-US":
        # Apple wants a support URL in every language; the English one is
        # entered by hand, so a language without its own takes that.
        en = next((l for l in locs if l["attributes"].get("locale") == "en-US"), None)
        fields["supportUrl"] = fields["supportUrl"] or (en and en["attributes"].get("supportUrl"))
    print(f"    {locale}")
    if loc is None:
        print(f"    + create {locale} localization")
        changes.append(f"create {locale} localization")
        if not APPLY:
            return None
        r = call("POST", "/v1/appStoreVersionLocalizations", {"data": {
            "type": "appStoreVersionLocalizations",
            "attributes": dict(locale=locale, **{k: v for k, v in fields.items() if v is not None}),
            "relationships": {"appStoreVersion": {
                "data": {"type": "appStoreVersions", "id": vid}}}}})
        return r["data"]["id"] if r else None

    lid, cur = loc["id"], loc["attributes"]
    for k, v in fields.items():
        if v is None:
            continue
        want(k, cur.get(k), v,
             lambda k=k, v=v: call("PATCH", f"/v1/appStoreVersionLocalizations/{lid}",
                                   {"data": {"type": "appStoreVersionLocalizations",
                                             "id": lid, "attributes": {k: v}}}))
    return lid


# ---------------------------------------------------------- review details
def ensure_review_details(vid, platform):
    """Notes for App Review, and the sandbox tester as the demo account.

    The notes come from metadata/<platform>/review_notes.txt (genmeta.py).
    The tester never does: it arrives as CM_DEMO_USER / CM_DEMO_PASS from
    the workflow's secrets and goes into the demo-account fields, which is
    where Apple wants it. Contact fields are kept from whatever is already
    on this version, or copied from the most recent version that has them.
    """
    notes = read(platform, "review_notes")
    if notes is None:
        return
    user, pw = os.environ.get("CM_DEMO_USER"), os.environ.get("CM_DEMO_PASS")
    cur = call("GET", f"/v1/appStoreVersions/{vid}/appStoreReviewDetail")
    cur = (cur or {}).get("data") or None
    desired = {"notes": notes, "demoAccountRequired": bool(user)}
    if user:
        desired.update(demoAccountName=user, demoAccountPassword=pw or "")
    if cur:
        rid, attrs = cur["id"], cur["attributes"]
        # The password is never read back, so it is never "already correct";
        # it is written whenever anything else is.
        stale = [k for k, v in desired.items() if k != "demoAccountPassword" and attrs.get(k) != v]
        if not stale:
            print("    = review details already correct")
            return
        for k in stale:
            print(f"    ~ review {k}: {str(attrs.get(k))[:40]!r} -> {str(desired[k])[:40]!r}")
        changes.append(f"{platform}: review details")
        if APPLY:
            call("PATCH", f"/v1/appStoreReviewDetails/{rid}",
                 {"data": {"type": "appStoreReviewDetails", "id": rid, "attributes": desired}})
        return
    # No detail on this version yet: contact fields from the last version
    # that had them, since Apple requires a contact.
    contact = {}
    for v in get(f"/v1/apps/{APP}/appStoreVersions?limit=40").get("data", []):
        if v["id"] == vid:
            continue
        d = (call("GET", f"/v1/appStoreVersions/{v['id']}/appStoreReviewDetail") or {}).get("data")
        if d and d["attributes"].get("contactEmail"):
            contact = {k: d["attributes"].get(k) for k in
                       ("contactFirstName", "contactLastName", "contactPhone", "contactEmail")}
            break
    if not contact:
        problems.append(f"{platform}: no review contact on any version; fill it in App Store Connect once")
        return
    print("    + create review details (notes, demo account, contact copied)")
    changes.append(f"{platform}: create review details")
    if APPLY:
        call("POST", "/v1/appStoreReviewDetails", {"data": {
            "type": "appStoreReviewDetails",
            "attributes": dict(contact, **desired),
            "relationships": {"appStoreVersion": {"data": {"type": "appStoreVersions", "id": vid}}}}})


def ensure_build(vid, platform):
    found = None
    r = get(f"/v1/builds?filter[app]={APP}&filter[version]={BUILD}"
            f"&include=preReleaseVersion&limit=20")
    incl = {i["id"]: i for i in r.get("included", [])}
    for b in r.get("data", []):
        pre = (b.get("relationships", {}).get("preReleaseVersion", {}).get("data") or {})
        p = incl.get(pre.get("id"), {}).get("attributes", {}).get("platform")
        if p == platform:
            found = b["id"]
            break
    if not found:
        print(f"    ! no build {BUILD} for {platform}")
        problems.append(f"no build {BUILD} for {platform}")
        return
    cur = get(f"/v1/appStoreVersions/{vid}/build?fields[builds]=version").get("data")
    if cur and cur.get("id") == found:
        print(f"    = build {BUILD} already attached")
        return
    print(f"    ~ attach build {BUILD}")
    changes.append(f"attach build {BUILD} ({platform})")
    if APPLY:
        call("PATCH", f"/v1/appStoreVersions/{vid}/relationships/build",
             {"data": {"type": "builds", "id": found}})


# -------------------------------------------------------------------- subtitle
def ensure_subtitle():
    """Name, subtitle and the privacy policy URL live on the editable appInfo,
    not on the version. Apple refuses all three on the live one (409
    INVALID_STATE), so like the marketing URL they ride the next submission."""
    for info in get(f"/v1/apps/{APP}/appInfos?limit=10").get("data", []):
        state = info["attributes"].get("appStoreState") or info["attributes"].get("state")
        if state in ("READY_FOR_SALE", "REPLACED_WITH_NEW_INFO"):
            continue  # not editable
        print(f"    editable appInfo [{state}]")
        locs = {l["attributes"].get("locale"): l for l in
                get(f"/v1/appInfos/{info['id']}/appInfoLocalizations?limit=20").get("data", [])}
        for locale in LOCALES:
            fields = {k: v for k, v in (("name", read("IOS", "name", locale)),
                                        ("subtitle", read("IOS", "subtitle", locale)),
                                        ("privacyPolicyUrl", read("IOS", "privacy_policy_url", locale))) if v}
            print(f"    {locale}")
            if locale not in locs:
                print(f"    + create {locale} name and subtitle")
                changes.append(f"create {locale} name and subtitle")
                if APPLY:
                    call("POST", "/v1/appInfoLocalizations", {"data": {
                        "type": "appInfoLocalizations",
                        "attributes": dict(locale=locale, **fields),
                        "relationships": {"appInfo": {"data": {"type": "appInfos", "id": info["id"]}}}}})
                continue
            lid, cur = locs[locale]["id"], locs[locale]["attributes"]
            for k, v in fields.items():
                want(k, cur.get(k), v,
                     lambda k=k, v=v, lid=lid: call("PATCH", f"/v1/appInfoLocalizations/{lid}",
                                                    {"data": {"type": "appInfoLocalizations",
                                                              "id": lid, "attributes": {k: v}}}))
        return
    print("    ! no editable appInfo found")
    problems.append("no editable appInfo")


# ----------------------------------------------------------------- screenshots
def ensure_screenshots(lid, folder, display):
    """Every file in the folder is on the set, byte for byte.

    Matched by file name AND checksum, not by count: App Store Connect copies
    the previous version's screenshots into a new version, so a new version
    starts with ten of the old ones and a count-based check calls that done —
    which is how 2.0's three new frames would have shipped as 1.4.1's. A
    screenshot whose checksum differs is deleted and uploaded again; the
    order is preserved at the end so a replacement lands in its slot.
    """
    sets = get(f"/v1/appStoreVersionLocalizations/{lid}/appScreenshotSets?limit=20").get("data", [])
    st = next((s for s in sets if s["attributes"].get("screenshotDisplayType") == display), None)
    files = sorted(f for f in os.listdir(os.path.join(ROOT, "screenshots", folder))
                   if f.endswith(".png"))
    local = {fn: hashlib.md5(open(os.path.join(ROOT, "screenshots", folder, fn), "rb").read()).hexdigest()
             for fn in files}

    # A name can be on the set twice. Mac 2.0.1 inherited ten screenshots
    # that covered nine names (29 Sept 2026), most likely a replacement
    # uploaded while its predecessor could not be deleted. Keyed by name
    # alone, the second copy vanished: the plan read "1 missing, 0 extra",
    # the upload made eleven, and App Store Connect refused it. The first
    # of each name is kept; any later one is an extra, and deleted.
    remote, order, dupes = {}, [], []
    if st is not None:
        for sh in get(f"/v1/appScreenshotSets/{st['id']}/appScreenshots?limit=30").get("data", []):
            a = sh["attributes"]
            fn = a.get("fileName")
            if fn in remote:
                dupes.append(sh["id"])
                continue
            remote[fn] = (sh["id"], a.get("sourceFileChecksum"),
                          (a.get("assetDeliveryState") or {}).get("state"))
            order.append(fn)
    missing = [fn for fn in files if fn not in remote]
    stale = [fn for fn in files if fn in remote and
             (remote[fn][1] != local[fn] or remote[fn][2] != "COMPLETE")]
    extra = [fn for fn in remote if fn not in local]
    if st is not None and not missing and not stale and not extra and not dupes:
        # The API returns the set in display order. A replacement was appended
        # when uploaded, so the order is checked and fixed on its own.
        if order == files:
            print(f"    = {display}: {len(files)} uploaded, checksums match, in order")
            return
        print(f"    ~ {display}: complete but out of order — {', '.join(f[:2] for f in order)}")
        changes.append(f"{display}: reorder")
        if APPLY:
            call("PATCH", f"/v1/appScreenshotSets/{st['id']}/relationships/appScreenshots",
                 {"data": [{"type": "appScreenshots", "id": remote[fn][0]} for fn in files]})
        return
    if st is None:
        print(f"    + {display}: create set and upload {len(files)}")
    else:
        print(f"    ~ {display}: {len(missing)} missing, {len(stale)} changed, "
              f"{len(extra)} extra, {len(dupes)} duplicate")
    changes.append(f"{display}: screenshots")
    if not APPLY:
        return

    if st is None:
        r = call("POST", "/v1/appScreenshotSets", {"data": {
            "type": "appScreenshotSets",
            "attributes": {"screenshotDisplayType": display},
            "relationships": {"appStoreVersionLocalization": {
                "data": {"type": "appStoreVersionLocalizations", "id": lid}}}}})
        if not r:
            return
        st = r["data"]

    for sid in dupes:
        if call("DELETE", f"/v1/appScreenshots/{sid}") is None:
            print(f"      kept a duplicate in {folder} — App Store Connect refused the change")
            return
        print(f"      removed a duplicate from {folder}")

    for fn in stale + extra:
        # A version in review refuses the delete (409, "Can't Delete
        # Screenshot After Submit"). Say so and leave the remote entry in
        # place, so the upload loop below does not try to add an eleventh.
        # A successful DELETE has no body, so call() returns {} — falsy —
        # and only None means it failed.
        if call("DELETE", f"/v1/appScreenshots/{remote[fn][0]}") is None:
            print(f"      kept {folder}/{fn} — App Store Connect refused the change")
            continue
        print(f"      removed {folder}/{fn}")
        remote.pop(fn, None)

    for fn in files:
        if fn in remote:
            continue
        blob = open(os.path.join(ROOT, "screenshots", folder, fn), "rb").read()
        r = call("POST", "/v1/appScreenshots", {"data": {
            "type": "appScreenshots",
            "attributes": {"fileSize": len(blob), "fileName": fn},
            "relationships": {"appScreenshotSet": {
                "data": {"type": "appScreenshotSets", "id": st["id"]}}}}})
        if not r:
            return
        sid = r["data"]["id"]
        for op in r["data"]["attributes"].get("uploadOperations", []):
            hdrs = {h["name"]: h["value"] for h in (op.get("requestHeaders") or [])}
            chunk = blob[op["offset"]:op["offset"] + op["length"]]
            call(op.get("method", "PUT"), op["url"], raw=chunk, headers=hdrs)
        call("PATCH", f"/v1/appScreenshots/{sid}", {"data": {
            "type": "appScreenshots", "id": sid,
            "attributes": {"uploaded": True, "sourceFileChecksum": local[fn]}}})
        remote[fn] = (sid, local[fn], "UPLOAD_COMPLETE")
        print(f"      uploaded {folder}/{fn}")

    # The order is the file names' order (01..10). A replacement was appended
    # at the end, so put the set back in order.
    ordered = [remote[fn][0] for fn in files if fn in remote]
    call("PATCH", f"/v1/appScreenshotSets/{st['id']}/relationships/appScreenshots",
         {"data": [{"type": "appScreenshots", "id": i} for i in ordered]})


# ------------------------------------------------------------------ submission
def submit(platform, vid):
    for rs in get(f"/v1/apps/{APP}/reviewSubmissions"
                  f"?filter[platform]={platform}&filter[state]=READY_FOR_REVIEW,WAITING_FOR_REVIEW,"
                  f"IN_REVIEW&limit=10").get("data", []):
        print(f"    = review submission already {rs['attributes'].get('state')}")
        return
    print(f"    ~ submit {platform} {VERSION} for review")
    changes.append(f"submit {platform} for review")
    if not APPLY:
        return
    r = call("POST", "/v1/reviewSubmissions", {"data": {
        "type": "reviewSubmissions", "attributes": {"platform": platform},
        "relationships": {"app": {"data": {"type": "apps", "id": APP}}}}})
    if not r:
        return
    rsid = r["data"]["id"]
    if not call("POST", "/v1/reviewSubmissionItems", {"data": {
            "type": "reviewSubmissionItems",
            "relationships": {
                "reviewSubmission": {"data": {"type": "reviewSubmissions", "id": rsid}},
                "appStoreVersion": {"data": {"type": "appStoreVersions", "id": vid}}}}}):
        return
    call("PATCH", f"/v1/reviewSubmissions/{rsid}", {"data": {
        "type": "reviewSubmissions", "id": rsid, "attributes": {"submitted": True}}})
    print(f"      submitted {platform}")


def main():
    global TOK
    TOK = token()
    print(f"{'APPLY' if APPLY else 'PLAN (no writes)'} — {VERSION}, build {BUILD}"
          f"{', then SUBMIT' if SUBMIT else ''}\n")

    print("Subtitle / name")
    ensure_subtitle()

    for platform, cfg in PLATFORMS.items():
        if platform not in ONLY:
            print(f"\n{platform}\n    ~ skipped (CM_PLATFORMS={','.join(sorted(ONLY))})")
            continue
        print(f"\n{platform}")
        vid = ensure_version(platform)
        if not vid:
            # A live or in-review version is a decision, not a failure. Only a
            # version that should exist and does not is worth stopping for.
            if APPLY and platform not in skipped_live:
                problems.append(f"{platform}: no version id")
            continue
        lid = ensure_localization(vid, platform)
        for locale in LOCALES:
            if locale != "en-US":
                ensure_localization(vid, platform, locale)
        ensure_review_details(vid, platform)
        ensure_build(vid, platform)
        if lid:
            for folder, display in cfg["shots"]:
                ensure_screenshots(lid, folder, display)
        if SUBMIT:
            submit(platform, vid)

    print("\n" + "=" * 60)
    print(("Would change: " if not APPLY else "Changed: ") + (", ".join(changes) or "nothing"))
    if problems:
        print("PROBLEMS:")
        for p in problems:
            print("  -", p)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
