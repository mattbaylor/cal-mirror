# Releasing 2.1

Scheduled rules in the Mac app. Delete this file once 2.1 is live.

## Before submitting

- [ ] **Mac 2.0.3 has cleared review.** App Store Connect takes no new Mac
      version while one is in review.
- [ ] Try a rule on a real calendar from TestFlight: turn it on, skip a date,
      press **Skip This One** on a notification, remove the rule.
- [ ] A rule that shows as *free*: check it is still free after the server has
      sent it back (the gap left open in `apple/design/rules-and-sync.md`).

## Steps

1. **release.yml**, both platforms, `upload` ticked: 2.1 (20).
2. **asc-apply.yml**, version `2.1`, build `20`, nothing ticked. Read the plan. It
   should create the German listing (`de-DE`), which is new in this release.
3. The same with `apply`, then with `submit`.
4. Once submitted, put the two entries below at the top of the changelogs, with
   the submission date. Not before: a push to `main` that touches `site/`
   publishes it. `watch-review.yml` turns "In review" into the release date.

## `site/changelog.html`

```html
  <div class="rel">
    <div class="relhead"><h2>2.1</h2><span class="tag">In review</span><span class="date">submitted DATE</span></div>

    <h3>New</h3>
    <ul>
      <li><b>Rules, on the Mac.</b> A rule places an event on the days you choose, as far ahead as
        you say: a day off every week, every other Friday off, a focus block, a lunch hold. Each
        starts from a preset, turned off, with the next eight weeks in front of you so you can skip
        a date before anything is placed.</li>
      <li><b>It knows when not to.</b> A rule can leave out dates near a holiday and times already
        taken. Delete an event it placed and it stays deleted. If a calendar it checks for
        holidays goes missing, it places nothing new until that calendar is back.</li>
      <li><b>You choose who sees it.</b> A rule&rsquo;s events can stay out of your mirrors, off
        <a href="askwhen.html">AskWhen.me</a>, or both. iPhone and iPad leave them out too, once
        they are on 2.1. Rules are made and run on the Mac.</li>
      <li><b>A word in advance.</b> If you like, a notification a few days before an event is
        placed, with a button to skip that one.</li>
    </ul>

    <h3>Changed</h3>
    <ul>
      <li>What decides which events a pair copies is now called <b>filters</b>, since rules are now
        something else. The Mac window is titled Calendar Mirror, and the menu item that opens it
        is <b>Manage&hellip;</b></li>
    </ul>
  </div>
```

## `site/de/changelog.html`

```html
  <div class="rel">
    <div class="relhead"><h2>2.1</h2><span class="tag">In Prüfung</span><span class="date">eingereicht am DATUM</span></div>

    <h3>Neu</h3>
    <ul>
      <li><b>Regeln, auf dem Mac.</b> Eine Regel trägt an den Tagen, die du wählst, einen Termin
        ein, so weit im Voraus, wie du willst: ein freier Tag jede Woche, jeder zweite Freitag
        frei, ein Fokusblock, die Mittagspause. Jede beginnt mit einer Vorlage und ist zunächst
        ausgeschaltet; du siehst die nächsten acht Wochen vor dir und kannst ein Datum
        überspringen, bevor etwas eingetragen wird.</li>
      <li><b>Sie weiß, wann nicht.</b> Eine Regel kann Tage rund um einen Feiertag auslassen und
        Zeiten, die schon belegt sind. Löschst du einen Termin, den sie eingetragen hat, bleibt er
        gelöscht. Fehlt ein Kalender, in dem sie nach Feiertagen sucht, trägt sie nichts Neues ein,
        bis er wieder da ist.</li>
      <li><b>Du bestimmst, wer es sieht.</b> Die Termine einer Regel können aus deinen Spiegeln
        herausbleiben, aus <a href="askwhen.html">AskWhen.me</a> oder aus beidem. Auch iPhone und
        iPad lassen sie weg, sobald sie auf 2.1 sind. Regeln entstehen und laufen auf dem Mac.</li>
      <li><b>Ein Wort im Voraus.</b> Wenn du willst, kommt ein paar Tage vor dem Eintrag eine
        Benachrichtigung, mit einer Taste, um diesen einen zu überspringen.</li>
    </ul>

    <h3>Geändert</h3>
    <ul>
      <li>Was bestimmt, welche Termine ein Paar kopiert, heißt in der App jetzt <b>filters</b>
        (Filter), denn Regeln sind nun etwas anderes. Das Fenster auf dem Mac heißt Calendar
        Mirror, und der Menüpunkt, der es öffnet, <b>Manage&hellip;</b></li>
    </ul>
  </div>
```
