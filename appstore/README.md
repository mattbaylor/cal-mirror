# App Store assets — Calendar Mirror 1.4.0

Everything App Store Connect needs for the submission (built for 1.4.0, revised for 2.0): ten screenshots per
device class, and the four text fields for each platform.

```
screenshots/iphone/01..10.png   1242 x 2688   (iPhone 6.5" Display)
screenshots/ipad/01..10.png     2064 x 2752   (iPad 13" Display)
screenshots/mac/01..10.png      1440 x 900    (Mac)
metadata/{ios,mac}/name.txt                  ≤ 30
metadata/{ios,mac}/subtitle.txt              ≤ 30
metadata/{ios,mac}/promotional_text.txt      ≤ 170
metadata/{ios,mac}/description.txt           ≤ 4000
metadata/{ios,mac}/whats_new.txt             ≤ 4000
metadata/{ios,mac}/keywords.txt              ≤ 100
metadata/{ios,mac}/marketing_url.txt         the website
metadata/{ios,mac}/privacy_policy_url.txt    the privacy page on it
metadata/{ios,mac}/de/                       the German listing, from 2.1
```

The text comes from `tools/genmeta.py`, and the German text from
`tools/genmeta_de.py`; `tools/asc_apply.py` creates the German localization if
it is missing. German has no screenshots of its own, so the store shows the
English ones.

To redraw the Mac screenshots without a Mac: run the **mac-shots** workflow on
your branch with `store` ticked. It commits the captures and the frames.

Upload order matters — the files are numbered in the order they should appear.

## The review recording

`review-recording.md` — the shot list for the screen recording App Review asked
for on 22 September, checked against the app's own strings: what must be on the
device before you press record, the four taps into AskWhen.me that the 2.1(b)
rejection was about, and which purchase flow lives on which screen.

## App Privacy

`privacy-labels.md` — the nutrition-label questionnaire answered question by
question for 2.0, with the reasoning and what a reviewer may ask. Hand-entered
in App Store Connect; there is no API for it.

## The 2.0 In-App Event

`event/card.png` (1920x1080) and `event/details.png` (1080x1920), from
`tools/genevent.py`: the requester's request page (`site/img`, Dana Cho) on
the warm gradient, with no copy of their own. The App Store lays the badge,
name and short description over the lower ~40%, so the script fails if a
capture runs past 60% of the height. Hand-entered in App Store Connect:

| Field | Value |
|---|---|
| Event name (30) | Share When You're Free |
| Short description (50) | Send your free times, or let people ask for one |
| Long description (120) | One tap sends your next three free times as text. AskWhen.me, a separate subscription, lets people ask you for one. |
| Badge | Major Update |
| Purchase requirement | Yes — AskWhen.me is a subscription |
| Deep link | `calendarmirror://send-times` — the scheme is registered from iOS build 18 (#181). App Store Connect refuses a bare `calendarmirror://` as invalid; it wants a path. The app routes no paths, so any path opens the main list |

## Creative assets: product page header and search result

`creative/header-{en,de}.png` and `creative/search-{en,de}.png`, from
`tools/gencreative.py`. These are the creative assets Apple added at WWDC26:
a header above the product page, and an image that replaces the screenshots
in a search result. They show on iOS 27 and iPadOS 27 and later only, so the
Mac listing has none.

| File | Placement | Size | Ratio |
|---|---|---|---|
| `header-en.png`, `header-de.png` | Product page header | 3840 x 1646 | 21:9 |
| `search-en.png`, `search-de.png` | Search results | 3840 x 2560 (the maximum; minimum is 1920 x 1280) | 3:2 |

PNG, RGB, no alpha channel (Apple refuses transparency on these). Apple also
accepts JPEG for both, and a 16:9 "universal" 5244 x 2950 PNG that can serve
both placements; neither is made here.

What they say: Calendar Mirror only — mirroring one calendar into another, on
the device, with no account and no server. No prices, no AskWhen.me and no
URLs: Apple's asset guidance excludes pricing and website URLs, and
AskWhen.me's pricing is about to change. Everything must also suit a 4+
rating whatever the app's own rating.

One image per language serves both appearances. App Store Connect has no
light/dark slot for creative assets, so each sits on the screenshots'
deep-blue gradient, which holds on a white page and a black one. Neither
carries the app icon, because the store draws the icon, name and Get button
right beside both placements. The header keeps its words in the middle (the
21:9 frame may be cropped at the sides); the calendar cards either side can
lose their outer edges. The search image's capture is the English list screen
in both languages, because the app is English-only.

Uploaded by hand to the app's **Asset Library** in App Store Connect, one
localization each for English and German. They need
no app version: a standalone asset is reviewed against the latest version, and
once it is approved it can be put in the Header or Search Results placement
of the live version and published without a new submission. Check the
placement's Preview (iPhone and iPad, light and dark) before publishing.

## Listing fields — how to fill them in, and what to avoid

Paste these from `metadata/<platform>/`. Two of the fields carry traps.

### 1. Do not put a slogan in the subtitle

Apple indexes **name + subtitle + keywords together** as one search pool. Whatever
the subtitle spends its 30 characters on is what it buys you in search.

At the time of writing the staged subtitle was `It's Your Calendar: Control It`
— exactly 30/30 characters spent on *It's*, *Your*, *Control*, *It*, none of
which anyone searches for, plus a second copy of *Calendar* that is already in
the name and earns nothing by repetition.

`metadata/*/subtitle.txt` therefore holds:

```
One-way sync with busy blocks
```

29 characters, and every one of `one-way`, `sync`, `busy`, `blocks` is a term
someone might actually type. Equally good if you prefer a different emphasis:

| Subtitle | Chars | Adds |
|---|---|---|
| `One-way sync with busy blocks` | 29 | one-way, sync, busy, blocks |
| `Sync, filter and hide details` | 29 | sync, filter, hide, details |
| `Copy events between calendars` | 29 | copy, events, calendars |

If you change it, **re-run `genmeta.py`**. It fails the build when a keyword
repeats a word already in the name or subtitle, which is the mistake that is
easy to make and invisible afterwards.

### 2. The name change does not go live on its own

Name and subtitle are **version-scoped metadata**. Editing them leaves the live
listing alone; they ship only when the next version is approved. So between now
and 1.4.0 clearing review, the store still reads `cal-mirror` while the website
reads Calendar Mirror. That is expected, not a bug.

After approval the canonical URL becomes
`https://apps.apple.com/us/app/calendar-mirror/id6787358036`. Apple redirects by
the numeric ID, so every existing link — including all of the ones on the
website — keeps working. Nothing needs changing.

### 3. Never touch these

| Field | Value | Why |
|---|---|---|
| Bundle ID | `io.github.mattbaylor.cal-mirror` | Changing it orphans the App Store record and every install |
| SKU | `io.github.mattbaylor.cal-mirror` | Permanent once set |
| Apple ID | `6787358036` | Assigned by Apple |

The same goes, outside App Store Connect, for `~/.local/cal-mirror/`, the
launchd label, the `x-calmirror:` marker and the BGTaskScheduler refresh id.

### 4. If App Review pushes back on the name

There is an unrelated app called **CalMirror: Multi Calendar Sync** by
bad-company Incorporated (Apple ID 6759219374, registered before this one). It
mirrors Google calendars only, so the two do different jobs, and
`site/vs/calmirror.html` says so publicly.

"Calendar Mirror" is two ordinary descriptive words rather than an imitation of
their coined name — and note it is *less* similar to "CalMirror" than the
current name `cal-mirror` is, so the rename reduces the resemblance rather than
creating it. If a reviewer still objects under guideline 2.3.7 or 4.1, the
cheapest answer that keeps the search terms is a qualified form such as
`Calendar Mirror: Copy` (21 characters), not a retreat to `cal-mirror`.

## The two rules these assets are built around

**No real calendar data appears anywhere.** Every capture in `sources/` was taken
from a throwaway configuration with invented calendar names (Work, Work (Copy),
Personal, Team On-Call, Shared Availability) against accounts named Exchange and
iCloud. No employer, work address, family name or real calendar title is in any
of them. The macOS UI reads its calendar list, status and config from three JSON
files and never touches EventKit, so the whole window can be driven from
synthetic data; the iPhone and iPad captures come from a simulator seeded with
the same invented calendars, after purging a container that still held a real
config from an earlier session.

If you re-shoot any of these, read every pixel of text back before committing —
menu bars, window titles, tooltips, and the clock.

**The 2.0 iPhone captures** (`ios-sendtimes-light.png`, `ios-askwhen-light.png`,
`ios-request-light.png`, 16 Sept 2026) come from the same synthetic owner the
review sheets use: `apple/tools/seed-config.py` writes the config and the app's
`-AskWhenSeed` argument creates the "AskWhen Screenshots" calendar and, with
`-AskWhenRequest`, a request from an invented requester. Nothing in them can be
real by construction. iPad and Mac say the two new frames in words
(`ipad_swap` / `mac_swap` in `genstore.py`), because no honest capture of a
share sheet or a menu exists for those.

**The subscriptions' review screenshot** is `sources/ios-offer-light.png`: the
offer screen with the three products and Apple's prices, from a run through
Xcode with the StoreKit configuration attached (`XCODE=1 apple/tools/run-sim.sh`
— `simctl` alone cannot attach it). One image serves all three subscriptions
in App Store Connect; it is uploaded there by hand, per subscription, under
*Review Information*.

**The subscriptions' promotional images** are `sources/askwhen-promo-1024.png`
(Request Page: the AskWhen.me mark), `askwhen-promo-subdomain-1024.png` (the
tile at the smile's end becomes a fan of checked pages) and
`askwhen-promo-domain-1024.png` (the tile carries a globe) — 1024×1024, square
corners and no alpha channel, which is what App Store Connect accepts for the
optional image on a subscription (it applies its own corner mask). One image
per product, and they must differ: App Review rejected 2.0 on 19 Sept 2026
under 2.3.2 for the same mark on all three ("duplicate or identical
promotional images for different promoted In-App Purchase products").
Regenerated with the rest of the mark by `assets/askwhen-markgen.swift` from
`assets/askwhen-mark{,-subdomain,-domain}.svg`; never redrawn. Uploaded by
hand, under each subscription's *App Store Promotion*.

**Notes for App Review** are generated too: `metadata/<platform>/review_notes.txt`
from `REVIEW_NOTES` in `genmeta.py`. The sandbox tester is not in them: `asc_apply.py`
puts it in the review details' demo-account fields from the `ASC_DEMO_USER` /
`ASC_DEMO_PASS` repository secrets, so it is never in the repository.

**The Mac captures come from `appstore/tools/shoot-mac.sh`** (16 Sept 2026 on).
It builds the App Store app and launches it under `-CalMirrorFixture`, a
debug-only mode in which the store app never asks EventKit — the calendars,
mirrors and statuses are the invented set in `apple/Shared/MacFixture.swift`,
and nothing is saved — then captures the key window at each state and size
`genstore.py` crops to. Every Mac frame is therefore of the store app (not
the standalone one, which the earlier captures showed), of the key window,
and of data no real calendar could reach. `mac-menu-light.png` is the one
capture the script does not make; nothing in `genstore.py` uses it.

**Realtime sync reaches the App Store build in 2.0** (it landed on `main`
as 1.4.2, unreleased, and 1.4.2 folds into 2.0). Until that ships, no
screenshot or metadata string may claim the store app syncs on calendar
change, and `tools/genmeta.py` fails the build if any of `realtime`,
`real-time`, `within seconds` or `instantly` appears in a metadata field.
The 2.0 listing rewrite is where that check gets relaxed — deliberately,
in the same change as the copy that starts making the claim.

## Regenerating

```sh
cd appstore/tools
python3 genstore.py     # screenshots -> ../screenshots/<platform>/NN.png
python3 genmeta.py      # metadata    -> ../metadata/<platform>/<field>.txt
python3 gencreative.py  # header and search images -> ../creative/
```

`genmeta.py` prints the character count against Apple's limit for every field and
exits non-zero if one is over, so nothing gets silently truncated on paste.

Both scripts read from `../sources/`. `genstore.py` also reads the five menu-bar
state glyphs, which are rendered from `apple/Shared/MenuBarIcon.swift` itself via
the shipping `menuBarImage()` — so they cannot drift from what the app draws.

## Mac screenshots are 1440x900 on purpose

Apple also accepts 2880x1800. The window captures are 1x (the build machine has
no Retina display), so a larger canvas would only upscale them. At 1440x900 the
window sits close to pixel-native and the text stays sharp. If these are ever
re-shot on a Retina Mac, bump `SIZES["mac"]` and re-run.

## App Previews

Not produced. App Previews are 15–30 second videos, up to three per device class,
and Apple requires them to be footage of the app actually running — a slideshow
of stills risks rejection. Driving the UI could not be automated here: the
simulator control tool crashed mid-session, and synthetic clicks did not land on
the target window.

To record them by hand:

```sh
# iPhone / iPad — record the simulator while you drive it
xcrun simctl io <UDID> recordVideo --codec h264 preview.mov
# ...use the app, then Ctrl-C to stop

# Transcode to an accepted App Preview size
ffmpeg -i preview.mov -vf "scale=886:1920,fps=30" -c:v libx264 -crf 18 iphone-preview.mp4
```

Accepted sizes: iPhone 6.5" `886x1920` or `1080x1920`; iPad 13" `1200x1600`;
Mac `1920x1080`. Keep each clip between 15 and 30 seconds.
