"""The German listing for genmeta.py: the same claims as the English one, in the
words the site's German pages use ("du", Anfrageseite, Paar, Kopie).

The app is in English only, so the description says so, and the names of
buttons stay as they appear on screen.
"""

NAME = "Calendar Mirror"
SUBTITLE = "Kalender-Sync in eine Richtung"

PROMO = ("Ein Kalender als Kopie im anderen, nur in eine Richtung. Freie Zeiten als Nachricht "
         "senden. Kein Account, kein Server – außer du schaltest AskWhen.me ein.")

# Indexed together with NAME and SUBTITLE, as in English.
KEYWORDS = ("kopieren,spiegeln,termine,icloud,caldav,ical,exchange,arbeit,privat,"
            "verfügbarkeit,abo,anfrage,belegt")

INTRO = """Manche Kalender kannst du sehen, aber nicht weitergeben: der abonnierte
Dienstplan, der schreibgeschützte Team-Kalender, ein fremder Account.

Calendar Mirror legt eine bearbeitbare Kopie eines Kalenders in einem anderen
an, der dir gehört. Nur in eine Richtung, das Original bleibt unberührt."""

PAIRS = """
ZWEI KALENDER WÄHLEN

Einer zum Kopieren, einer zum Hineinkopieren. Lege so viele Paare an, wie du
willst. Was du selbst einträgst, bleibt stehen. Wiederholungen, ganztägige und
verschobene Termine kommen mit.

BESTIMMEN, WIE VIEL MITKOMMT

Alles, nur Titel und Ort, oder „Busy“-Blöcke, die nur die Zeit zeigen. Auf
Wunsch mit einem Kürzel vor dem Titel, etwa „[Arbeit]“, und dem Meeting-Link in
den Notizen.

BESTIMMEN, WELCHE TERMINE

Lass aus, was du abgelehnt oder nicht beantwortet hast, was abgesagt, ganztägig
oder als frei markiert ist, was zu kurz oder zu lang ist, bestimmte Wörter im
Titel trägt oder außerhalb deiner Zeiten liegt. Oder entscheide pro Termin:
#nomirror, #private, #public in den Notizen.
"""

WARNS = """
ES SAGT DIR, WENN ETWAS KLEMMT

Läuft ein Paar, hörst du nichts. Bleibt es stehen, erscheint im Zielkalender
eine ganztägige Warnung und verschwindet, sobald es wieder läuft.
"""

TAIL = """
FREIE ZEITEN SENDEN

„Wann hast du Zeit?“ Ein {tap} liefert deine nächsten drei freien Zeiten als
Textzeile, auf deinem Gerät berechnet, bereit für Nachrichten, Mail oder Slack.
Auch als Kurzbefehl.

ASKWHEN.ME – EIN EIGENES PRODUKT, DAS DU EINSCHALTEN KANNST

Standardmäßig aus; bis du es einschaltest, stellt die App keinerlei
Netzwerkanfrage. AskWhen.me hat einen eigenen Server: eine Seite unter
askwhen.me/deineseite, auf der man dich nach einer Zeit fragen kann.

Eine Anfrageseite, keine Buchungsseite. Dein Gerät wählt die Zeiten und sendet
nur diese, nie deinen Kalender, deine Termine oder deine Adresse. Jemand wählt
eine Zeit und sagt, wer er ist. Nichts landet in deinem Kalender, bevor du
annimmst.

Mit den freien Zeiten kannst du einen persönlichen Link schicken: Er öffnet
deine Seite einmal, eine Woche lang, ohne E-Mail-Bestätigung, und dein Gerät
nimmt eine noch freie Zeit für dich an.

Eine Seite ist in Calendar Mirror enthalten; dein eigener Name auf askwhen.me
und deine eigene Domain sind Upgrades. Bezahlt wird über Apple. Was der Server
speichert und wie lange, steht in der Datenschutzerklärung.

WAS ES NICHT TUT

• Keine eigene Kalenderansicht: Die Kopien zeigt deine Kalender-App.
• Teilnehmer werden nie kopiert; Apples Kalenderschnittstelle erlaubt es nicht.
• Kalender, die dein Gerät nicht sieht, kann es nicht kopieren.

DATENSCHUTZ

Kein Account, keine Nutzungsanalyse, kein Tracking, keine Werbung. Kein Server, bis du
AskWhen.me einschaltest, und auch der sieht deinen Kalender nie. Liegt eine
Kopie in iCloud, Google oder Exchange, gelten die Regeln des jeweiligen
Anbieters.

Die App ist auf Englisch. Open Source unter MIT-Lizenz. Ein Kauf gilt für
iPhone, iPad und Mac. Nutzungsbedingungen:
https://www.apple.com/legal/internet-services/itunes/dev/stdeula/
"""

DESC_IOS = INTRO + """ Weil die
Kopie in deinem Account liegt, erreicht sie auch deine anderen Geräte.
""" + PAIRS + WARNS + """
AUF IPHONE UND IPAD

Alle Paare in einer Liste, mit Zustand und Anzahl der Termine. Zum Abgleichen
nach unten ziehen. Im Hintergrund läuft der Abgleich im gewählten Intervall, wenn
iOS es erlaubt: Das ist der früheste Zeitpunkt, keine Zusage.
""" + TAIL.replace("{tap}", "Fingertipp")

DESC_MAC = INTRO + """ Weil die
Kopie in deinem Account liegt, bringt macOS sie überallhin, wo dieser
Account eingerichtet ist.

IN DER MENÜLEISTE

Ein Symbol zeigt, wie es steht. Ein Klick darauf, und du kannst abgleichen,
pausieren oder deine freien Zeiten kopieren.
""" + PAIRS + """
REGELN TRAGEN DEINE ZEIT EIN

Jeder zweite Freitag frei, ein Fokusblock, die Mittagspause: Eine Regel trägt
den Termin an ihren Tagen ein, so weit im Voraus, wie du willst. Wochen mit
Feiertag oder schon belegte Zeiten kann sie auslassen. Du siehst die nächsten
acht Wochen und kannst einzelne Tage überspringen.

ES MERKT, WENN SICH DEIN KALENDER ÄNDERT

Schalte Echtzeit ein, und die Kopie folgt einer Änderung kurz darauf; alle fünf
Minuten läuft zusätzlich ein vollständiger Durchgang.
""" + WARNS + TAIL.replace("{tap}", "Klick")

NEW_FREE_PAGE = """
AUSSERDEM: DEINE ASKWHEN.ME-SEITE IST KOSTENLOS

Eine AskWhen.me-Anfrageseite ist jetzt in Calendar Mirror enthalten, ohne Abo
und ohne Testphase, die abläuft. Dein eigener Name auf askwhen.me und deine
eigene Domain sind Upgrades und kosten weniger als bisher. AskWhen.me bleibt
aus, und die App stellt keinerlei Netzwerkanfrage, bis du es einschaltest.
"""

NEW_MAC = """Regeln tragen deine Zeit in den Kalender ein.

Eine Regel trägt an den Tagen, die du wählst, einen Termin ein, so weit im
Voraus, wie du willst. Fang mit einer Vorlage unter + an: ein freier Tag jede
Woche, jeder zweite Freitag frei, ein Fokusblock, die Mittagspause, eine
ganztägige Markierung. Oder beginne mit einer leeren Regel.

• Sieh dir die nächsten acht Wochen an, bevor du eine Regel einschaltest, und
  überspring einzelne Tage.
• Lass Tage rund um einen Feiertag aus oder Zeiten, die schon belegt sind.
• Halte die Termine einer Regel aus deinen Kopien heraus, aus AskWhen.me oder
  aus beidem.
• Lass dich ein paar Tage, bevor ein Termin eingetragen wird, benachrichtigen
  – mit einer Taste zum Überspringen.
• Löschst du einen Termin, den eine Regel eingetragen hat, bleibt er gelöscht.

Neue Regeln sind zunächst ausgeschaltet. Regeln entstehen und laufen auf dem
Mac.
""" + NEW_FREE_PAGE

NEW_IOS = """Bereit für Regeln auf dem Mac.

Calendar Mirror kann auf dem Mac jetzt Termine nach Regeln eintragen: jeder
zweite Freitag frei, ein Fokusblock, die Mittagspause. Hält eine Regel ihre
Termine aus deinen Kopien oder aus AskWhen.me heraus, lassen iPhone und iPad sie
jetzt ebenfalls weg.
""" + NEW_FREE_PAGE

_common = dict(name=NAME, subtitle=SUBTITLE, promotional_text=PROMO, keywords=KEYWORDS)
FIELDS = {
    "ios": dict(_common, description=DESC_IOS, whats_new=NEW_IOS),
    "mac": dict(_common, description=DESC_MAC, whats_new=NEW_MAC),
}
