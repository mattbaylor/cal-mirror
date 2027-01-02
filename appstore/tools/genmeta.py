#!/usr/bin/env python3
"""Emit App Store Connect metadata for Calendar Mirror 2.2, and enforce the
field limits so nothing is silently truncated at paste time.

Hard accuracy rules baked in here:

  * Realtime sync is in the Mac App Store build from 2.0 (it landed as 1.4.2,
    which folds into 2.0) and is NOT on iPhone or iPad, where iOS decides when
    the app runs. The Mac listing may say the copy follows a change; the iOS
    listing may not, and neither may say "within seconds" or "instantly" —
    the change notification is best-effort and the five-minute pass is the
    backstop. BANNED below is per platform for that reason.
  * The vocabulary is askwhen/design/glossary.md: a request page, never a
    booking page; people ask, the owner accepts or declines; AskWhen.me is
    styled so, and is a separate product turned on from the app, never a
    feature of it.
  * Nothing here may claim the app makes no network requests, not even with
    "until you turn on AskWhen.me": from 2.2 the setup travels in the owner's
    iCloud. What is true: nothing is sent to us, or to AskWhen.me, until the
    owner turns AskWhen.me on.
  * The store listing is named "Calendar Mirror". Apple indexes name +
    subtitle + keywords as one pool, so the keyword field repeats none of
    those words.
  * What syncs is the setup, not events, and only between the owner's devices
    on one Apple Account. One device writes at a time.
  * The German listing lives beside the English one in metadata/<platform>/de,
    from genmeta_de.py, under the same limits and checks. It says that the app
    itself is in English.
"""
import os, sys

import genmeta_de

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), os.pardir, "metadata")
LIMITS = {"name": 30, "subtitle": 30, "promotional_text": 170,
          "description": 4000, "whats_new": 4000, "keywords": 100,
          "review_notes": 4000}

# The listing name and subtitle. Apple indexes NAME + SUBTITLE + KEYWORDS for
# search and treats them as one pool, so a word spent in one is wasted in the
# others — see the "Listing fields" section of ../README.md.
NAME = "Calendar Mirror"

# 1.4.0 shipped with "It's Your Calendar: Control It", which spent all 30 of its
# characters on words nobody searches plus a second copy of "Calendar" already
# in the name. Name + subtitle + keywords are one index, so that was 30
# characters buying nothing. Subtitle is version-scoped metadata, so 1.4.1 is
# the first chance to change it — that is what this release is for.
SUBTITLE = "One-way sync with busy blocks"

PROMO = ("Copy one calendar into another, one direction only. Skip the noise. Send your "
         "free times as a message. No account, no server — unless you turn on AskWhen.me.")

# Keywords: comma separated, no spaces after commas (spaces cost characters).
# Nothing here repeats the app name or subtitle, which Apple indexes already.
# Nothing here may repeat a word from NAME or SUBTITLE — the check below fails
# the build if it does, because Apple gains nothing from the repetition and the
# field is only 100 characters.
# Nothing here repeats a word from NAME or SUBTITLE — the check below fails the
# build if it does. "shortcuts" earns its slot in 1.4.1; "duplicate" gave up its
# place for it.
KEYWORDS = ("copy,availability,icloud,caldav,ical,exchange,privacy,work,"
            "shared,feed,declined,scheduling,request")

# On both platforms from 2.2.
RULES_AND_SYNC = """
RULES PUT YOUR TIME ON THE CALENDAR

Every other Friday off, a focus block, a lunch hold: a rule places the event on
its days, as far ahead as you say. It can leave out weeks with a holiday, or
times already taken. See the next eight weeks, and skip any date. Its events can
stay out of your mirrors and off AskWhen.me.

ONE SETUP, ALL YOUR DEVICES

Mirrors and rules follow you to iPhone, iPad and Mac through your own iCloud.
One device writes at a time, so nothing is copied twice. You can turn it off.
"""

COMMON_TAIL = """
SEND TIMES

"When are you free?" One tap gives you your next three free times as a line of
text — "Tue 2–2:30pm, Wed 10–10:30am or Thu 3–3:30pm MDT" — worked out on your
device from the calendars you chose, ready to paste into Messages, Mail or
Slack. Also a Shortcuts action and a Siri phrase.

ASKWHEN.ME — A SEPARATE PRODUCT YOU CAN TURN ON

Off by default, and nothing is sent to it until you turn it on. It has its own
server: a page at askwhen.me/yourpage where people can ask you for a time.

A request page, not a booking page. Your device works out which times to offer
and sends only those, never your calendar, your events or your address. Someone picks a time and says who they are;
the request comes to your device, and nothing lands in your calendar until you
accept.

Send times can carry a personal link: good once, for a week, and your device
accepts a time that is still clear.

One page is free with Calendar Mirror; your own name on askwhen.me, or your
own domain, are upgrades. Payment is Apple's. The privacy page says what the
server holds, and for how long.

WHAT IT DOES NOT DO

• No calendar view of its own: your calendar app shows the copies.
• Attendees are never copied: Apple's calendar framework cannot set guests.
• It cannot sync a calendar your device cannot already see.

PRIVACY

No account. No analytics, no tracking, no telemetry, no ads. Your setup syncs in
your own iCloud, never to us. No server of ours until you turn on AskWhen.me —
and that one never sees your calendar either. Once a copy lands in iCloud, Google or Exchange, that provider
stores it under their policies.

Open source under the MIT licence. One purchase covers iPhone, iPad and Mac.
Terms of Use: https://www.apple.com/legal/internet-services/itunes/dev/stdeula/
"""

DESC_IOS = """Some calendars you can see but cannot reshare. A subscribed work
schedule. A read-only team feed. An account that is not yours.

Calendar Mirror makes an editable copy of one calendar inside another calendar
you own — one direction only, so the original is never touched. Because the
copy lives in your own account, it reaches your other devices on its own.

PICK TWO CALENDARS

Choose the calendar to copy from and the one to copy into. Add as many pairs as
you like; two can share a destination, and anything you add by hand is left
alone. Repeating and all-day events, and moved occurrences, all come across.

CHOOSE HOW MUCH CROSSES OVER

Each pair decides: a full copy; titles and locations only; or "Busy" blocks
that show your time and nothing else. Put a label in front of copied titles —
"[Work] Standup", or "[Work] Busy" — and carry the meeting link into the copy's
notes.

CHOOSE WHICH EVENTS

A pair can skip meetings you declined or have not answered, events the
organizer canceled, all-day events and anything marked free, anything shorter
or longer than you like, titles containing words you choose, and anything
outside a window of the day on the weekdays you pick. Or tag one event at a
time: #nomirror, #private, #public in its notes.
""" + RULES_AND_SYNC + """
IT TELLS YOU WHEN SOMETHING BREAKS

A healthy pair is silent. If one stops syncing, an all-day warning appears in
the destination calendar itself, and clears the moment the pair recovers.

ON IPHONE AND IPAD

Every pair in one list, with its health and event count. Pull down to sync now.
Background refreshes run at the interval you choose, when iOS allows — treat it
as the earliest a sync may start, not a guarantee.
""" + COMMON_TAIL

DESC_MAC = """Some calendars you can see but cannot reshare. A subscribed work
schedule. A read-only team feed. An account that is not yours.

Calendar Mirror makes an editable copy of one calendar inside another calendar
you own — one direction only, so the original is never touched. Because the
copy lives in your account, macOS pushes it wherever that account syncs.

LIVES IN YOUR MENU BAR

An icon shows how things are going. Click it to sync now, pause, or send your
times. It can start at login.

PICK TWO CALENDARS

Choose the calendar to copy from and the one to copy into. Add as many pairs as
you like; two can share a destination, and anything you add by hand is left
alone. Repeating and all-day events, and moved occurrences, all come across.

CHOOSE HOW MUCH CROSSES OVER

Each pair decides: a full copy; titles and locations only; or "Busy" blocks
that show your time and nothing else. Put a label in front of copied titles —
"[Work] Standup", or "[Work] Busy" — and carry the meeting link into the copy's
notes.

CHOOSE WHICH EVENTS

A pair can skip meetings you declined or have not answered, events the
organizer canceled, all-day events and anything marked free, anything shorter
or longer than you like, titles containing words you choose, and anything
outside a window of the day on the weekdays you pick. Or tag one event at a
time: #nomirror, #private, #public in its notes.
""" + RULES_AND_SYNC + """
IT NOTICES WHEN YOUR CALENDAR CHANGES

Turn on realtime and the copy follows a calendar change soon after; a
five-minute pass backs it up.

IT TELLS YOU WHEN SOMETHING BREAKS

A healthy pair is silent. If one stops syncing, an all-day warning appears in
the destination calendar, and clears the moment the pair recovers.
""" + COMMON_TAIL

# The free page shipped in 2.0.3, whose own notes went out as 2.0.1's list of
# fixes: NEW_IOS and NEW_MAC still pointed at it. So 2.2 says it (2.1 never went to the store).
NEW_FREE_PAGE = """
ALSO: YOUR ASKWHEN.ME PAGE IS FREE

One AskWhen.me request page now comes with Calendar Mirror, with no
subscription and no trial to run out. Your own name on askwhen.me, or your own
domain, are upgrades that cost less than before. AskWhen.me stays off, and
nothing is sent to it, until you turn it on.
"""

NEW = """Rules put your time on the calendar, and one setup reaches all your devices.

RULES

A rule places an event on the days you choose, as far ahead as you say. Start
from a preset under the + button: a day off every week, every other Friday off,
a focus block, a lunch hold, an all-day marker. Or start blank.

• See the next eight weeks before you turn a rule on, and skip any date.
• Leave out dates near a holiday, or times that are already taken.
• Hide a rule's events from your mirrors, from AskWhen.me, or both.
• Get a notification a few days before an event is placed, with a button to
  skip it.
• Delete an event a rule placed, and it stays deleted.

New rules start turned off.

ONE SETUP, ALL YOUR DEVICES

Mirrors, rules and your request page settings now travel between your iPhone,
iPad and Mac in your own iCloud. Set something up on one, and the others have it.

• One device writes to your calendars at a time, so nothing is copied twice. A
  Mac goes first; if it is away for two hours, the next device takes over.
• Already set up on more than one device? The setups are merged, and two mirrors
  of the same pair become one.
• A device can also stay on its own: turn sharing off in its iCloud settings.
""" + NEW_FREE_PAGE

# Every Mac build before 2.2 lacked the sandbox's network permission.
NEW_MAC = NEW + """
FIXED

AskWhen.me now works from the Mac. The app could not reach its server there.
"""

# Notes for App Review. One text for both platforms; the reviewer reads it
# once. The sandbox tester is the one line only Matt can fill in.
REVIEW_NOTES = """Calendar Mirror is two things, and the notes are in that order.

1. THE APP (no account, no sign-in). It copies one calendar into another on
the device with EventKit. Grant Calendar access when asked, tap + to add a
pair, pick a source and a destination, and sync. The setup syncs
between the user's own devices in their iCloud (key-value storage); none of it
reaches us. "Send times" gives the next three free times as a line of text;
also a Shortcuts action and a Siri phrase.
NEW IN 2.2: rules. + › New Rule › Focus Block, pick a calendar, turn on
Enabled; events appear in it. With two devices, one writes at a time; the
iCloud settings say which. Notifications are optional.

2. ASKWHEN.ME (off by default). A request page at askwhen.me/<page> where
other people can ask the owner for a time. It is a separate product turned
on from inside the app; until then the app contacts no
server of ours; first comes StoreKit, for the prices, on the screen that shows
them. One page is free
with the app (verified from Apple's AppTransaction); the two upgrades are
auto-renewable subscriptions.

WHERE THE IN-APP PURCHASES ARE. On one screen, reached from a fresh install:
  1. Open the app; allow Calendar access (Full Access) when asked.
  2. On the main list, scroll to the "Request page" row and tap it.
  3. Tap Continue on the sheet that explains AskWhen.me.
  4. "What people see": type any name in the Name field at the top (the
     page needs one), then tap "See what it costs" at the bottom.
  5. The offer screen loads both products from the App Store:
     - AskWhen.me Request Page — free, "Turn on my page" (no purchase)
     - AskWhen.me Custom Subdomain, me.askwhen.subdomain.annual, $19.99/yr
       — "Subscribe" under it
     - AskWhen.me Custom Domain, me.askwhen.domain.annual, $34.99/yr
       — "Subscribe" under it
     "Restore Purchases" is at the bottom of the same screen.
  6. Under Custom Subdomain, a name field and "Check it" ask our server
     whether that name is free. Optional; the name is reserved on
     "Subscribe", and if it has gone by then nothing is bought.
Once a page exists, both higher tiers are also offered as upgrades on that
page's screen, under "Your own name on AskWhen.me" and "A domain you own".
On the Mac the row is last in the window's sidebar; the steps inside are the
same. One subscription group: Domain after Subdomain is a prorated upgrade,
and either bought after the free page keeps that page's address.

SANDBOX TESTER: in the demo-account fields of this submission. Sign into it
under Settings › App Store › Sandbox Account on the test device before
purchasing.

What happens next: the app sends Apple's signed transaction (or app
transaction) to our server, which verifies it offline against Apple's root
and creates the page. The screen then shows the page's address (askwhen.me/xxxxxx). To see
the whole loop: open that address in Safari, pick a time, enter a name and
an email you can read, and confirm from the email that arrives (from
no-reply@askwhen.me). The request then appears in the app under "Waiting for
you" and as a notification with Accept and Decline. Accept writes the event
into the owner's calendar and emails the requester a calendar file.

Personal links: "Send times" from an owner with a live page appends a
one-use link; a request through it needs no email confirmation and is
accepted automatically if the time is still clear.

What the server holds: the offered times (not the calendar), the display
name, an anonymous Apple transaction identifier (hashed), and requests until
they are answered and delivered. Full detail, in the product's voice:
https://calendarmirror.com/privacy.html. Terms for the subscription:
https://calendarmirror.com/terms.html. Support: support@askwhen.me.

The Mac build has a menu-bar item; the window opens from it ("Manage…").
Realtime syncing (on calendar change) is macOS only and is
labelled as such; iOS syncs on open, pull to refresh, and background refresh.
"""

def unwrap(t):
    """Join hard-wrapped prose into real paragraphs, keeping bullets and blank
    lines. The sources above are wrapped for reviewability; App Store Connect
    wants flowing text."""
    out = []
    for para in t.strip().split("\n\n"):
        lines = para.split("\n")
        if any(ln.lstrip().startswith(("•", "-")) for ln in lines):
            # Bullet block: join continuation lines onto their bullet.
            buf = []
            for ln in lines:
                if ln.lstrip().startswith(("•", "-")):
                    buf.append(ln.strip())
                elif buf:
                    buf[-1] += " " + ln.strip()
                else:
                    buf.append(ln.strip())
            out.append("\n".join(buf))
        else:
            out.append(" ".join(l.strip() for l in lines))
    return "\n\n".join(out)


FIELDS = {
    "ios": dict(name=NAME, subtitle=SUBTITLE, promotional_text=PROMO, keywords=KEYWORDS,
                description=unwrap(DESC_IOS), whats_new=unwrap(NEW)),
    "mac": dict(name=NAME, subtitle=SUBTITLE, promotional_text=PROMO, keywords=KEYWORDS,
                description=unwrap(DESC_MAC), whats_new=unwrap(NEW_MAC)),
}

FIELDS_DE = {
    plat: {k: (unwrap(v) if k in ("description", "whats_new") else v) for k, v in f.items()}
    for plat, f in genmeta_de.FIELDS.items()
}

# Per platform: the Mac store app syncs on change from 2.0; iOS never will.
# "within seconds" and "instantly" oversell a best-effort notification anywhere.
BANNED = {"ios": ["realtime", "real-time", "real time", "within seconds", "instantly"],
          "mac": ["within seconds", "instantly"]}
BANNED_DE = {"ios": ["echtzeit", "sofort", "in sekunden"],
             "mac": ["sofort", "in sekunden"]}

# Words too generic to be worth a keyword slot, and which Apple ignores anyway.
STOP = {"one", "way", "with", "and", "the", "for", "your", "you", "its", "it",
        "a", "an", "of", "to", "in", "on", "or"}


def tokens(text):
    out = set()
    for w in "".join(c.lower() if c.isalnum() else " " for c in text).split():
        if len(w) >= 3 and w not in STOP:
            out.add(w)
    return out


def check_overlap(fields):
    """Apple indexes name + subtitle + keywords together. A word in two of them
    buys nothing and costs characters in a 100-character field."""
    indexed = tokens(fields["name"]) | tokens(fields["subtitle"])
    kw = {k.strip().lower() for k in fields["keywords"].split(",") if k.strip()}
    clash = sorted(indexed & kw)
    if clash:
        print("  !! keywords repeat words already in the name/subtitle: %s" % ", ".join(clash))
    return bool(clash)

def emit(plat, fields, banned, sub=""):
    """Write one listing's files, and say whether anything in it is wrong."""
    bad = check_overlap(fields)
    where = os.path.join(plat, sub) if sub else plat
    d = os.path.join(OUT, where)
    os.makedirs(d, exist_ok=True)
    for name, val in fields.items():
        n = len(val)
        lim = LIMITS[name]
        flag = "OK " if n <= lim else "OVER"
        bad |= n > lim
        low = val.lower()
        # The review notes are for the reviewer, not the store, and say
        # plainly which platform has what; the platform ban is for copy a
        # buyer reads.
        hits = [] if name == "review_notes" else [b for b in banned if b in low]
        if hits:
            bad = True
            print("  !! %s/%s mentions %s — not true of this platform's App Store build" % (where, name, hits))
        # The glossary: never a booking page. "booking page" survives only in the
        # sentence that says which one this is not.
        if low.count("booking") > 1 or low.count("buchung") > 1 or "book a time" in low or "booking link" in low:
            bad = True
            print("  !! %s/%s says booking — it is a request page (glossary.md)" % (where, name))
        # The claim every version before 2.2 could make.
        if "requests of its own" in low or "no network request" in low or "netzwerkanfrage" in low:
            bad = True
            print("  !! %s/%s claims no network requests; from 2.2 the setup syncs in iCloud" % (where, name))
        open(os.path.join(d, name + ".txt"), "w").write(val)
        print("%-6s %-18s %5d / %-4d %s" % (where, name, n, lim, flag))
    return bad


fail = False
for plat, fields in FIELDS.items():
    fail |= emit(plat, dict(fields, review_notes=REVIEW_NOTES.strip() + "\n"), BANNED[plat])
    fail |= emit(plat, FIELDS_DE[plat], BANNED_DE[plat], "de")

sys.exit(1 if fail else 0)
