# Releasing 2.2

Rules on iPhone, iPad and Mac, and one setup shared through iCloud. 2.1 (rules
on the Mac only) was built but never submitted; everything it said is in here.
Delete this file and `release-2.2-site.patch` once 2.2 is live.

## 1. Signing, by Matt, once Mac 2.0.3 is live

Not before: it invalidates the profiles a 2.0.3 rebuild would need.

- [ ] developer.apple.com › Identifiers › `io.github.mattbaylor.cal-mirror`: tick
      **iCloud**. Key-value storage needs no container.
- [ ] Profiles: regenerate `cal-mirror iOS App Store (manual)` and
      `cal-mirror Mac App Store (manual)` under the same names, which
      `release-appstore.sh` looks for, and download both.
- [ ] Repository secrets `APPLE_IOS_PROFILE` and `APPLE_MAC_PROFILE`: the two
      files, base64-encoded.

The entitlement is in the Release build of this branch, so `release.yml` fails
until all three are done, and stops if a build comes out signed without iCloud.

## 2. TestFlight

`release.yml` from this branch, both platforms, `upload` ticked: 2.2 (21).

- [ ] **Two devices.** A mirror and a rule made on one appear on the other;
      only one device writes; no event is there twice.
- [ ] **Two old setups.** Both devices had their own before the update: merged,
      with one mirror per pair.
- [ ] **Handing over.** Quit the Mac app for over two hours: the iPhone writes.
      Open it again: the Mac does.
- [ ] A calendar only the Mac has: the iPhone says so and leaves it alone.
- [ ] **A rule on a real calendar**: on, skip a date, **Skip This One** on a
      notification, remove the rule.
- [ ] A rule that shows as *free* is still free after the server has sent it
      back (the gap left open in `apple/design/rules-and-sync.md`).
- [ ] **AskWhen.me from the Mac**: turn a page on, or publish to one. Mac builds
      up to 2.1 lacked the sandbox's network permission, and a probe signed the
      same way could not reach any server (30 December 2026).

## 3. The store

1. Merge the pull request.
2. **asc-apply.yml**, version `2.2`, build `21`, nothing ticked. Read the plan.
   It should create the German listing (`de-DE`), which is new.
3. The same with `apply`. Then, with Matt's OK, with `submit`.
4. Once submitted: `git apply --3way notes/release-2.2-site.patch`, put the date in
   place of `DATE` and `DATUM`, and merge. Not before: a push to `main` that
   touches `site/` publishes it. The patch holds the changelog entries and the
   privacy page's section on iCloud, in both languages, and takes back "no
   network request" where 2.2 makes it untrue. `watch-review.yml` turns "In
   review" into the release date.
5. The App Privacy answers stay as they are (`appstore/privacy-labels.md`).
