import SwiftUI
import CalMirrorKit

// The rule editor's groups, as bare form rows like the mirror's in
// `MirrorForm`, so the caller owns the containers.

/// Name, calendar and title: what every rule needs.
struct RuleBasics: View {
    @Binding var rule: Rule
    let calendars: [CalendarInfo]
    /// See `Store.isMissing`.
    var isMissing: (CalRef) -> Bool = { _ in false }

    var body: some View {
        LabeledField("Name", text: $rule.name)
        if isMissing(rule.target) { MissingCalendarRow(label: "Calendar", ref: rule.target) } else { picker }
        LabeledField("Event title", text: $rule.title, prompt: rule.name)
    }

    private var picker: some View {
        Picker("Calendar", selection: Binding(
            get: { rule.target.resolve(in: calendars)?.identifier ?? "" },
            set: { id in
                guard let c = calendars.first(where: { $0.identifier == id }) else { return }
                let old = rule.target
                rule.target = CalRef(c)
                // “Not if busy” starts out looking where the event goes.
                if rule.conflict.calendars.isEmpty || rule.conflict.calendars == [old] {
                    rule.conflict.calendars = [CalRef(c)]
                }
            })) {
            Text("— choose —").tag("")
            ForEach(calendars.filter(\.writable)) { Text($0.label).tag($0.identifier) }
        }
    }
}

/// A text field that keeps its label once it is filled in. The Mac's grouped
/// form does that by itself; the iPhone's shows only the text.
struct LabeledField: View {
    let label: String
    @Binding var text: String
    let prompt: String
    init(_ label: String, text: Binding<String>, prompt: String = "") {
        self.label = label; self._text = text; self.prompt = prompt
    }

    var body: some View {
        #if os(macOS)
        TextField(label, text: $text, prompt: prompt.isEmpty ? nil : Text(prompt))
        #else
        LabeledContent(label) {
            TextField(label, text: $text, prompt: Text(prompt)).multilineTextAlignment(.trailing)
        }
        #endif
    }
}

/// The first row above the dates of a rule that is off: what they are not.
struct RulePreviewNote: View {
    let rule: Rule
    let placed: Int

    var body: some View {
        if let p = RuleSummary.preview(rule, placed: placed) {
            HStack(spacing: 12) {
                Image(systemName: "eye").foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 1) {
                    Text(p.title).fontWeight(.semibold)
                    Text(p.detail).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            #if os(macOS)
            .listRowBackground(Color.accentColor.opacity(0.1))
            #else
            .listRowBackground(ZStack {
                Color(uiColor: .secondarySystemGroupedBackground)
                Color.accentColor.opacity(0.1)
            })
            #endif
        }
    }
}

extension RuleOccurrence {
    var isComing: Bool {
        switch status {
        case .placed, .due, .pending: return true
        default: return false
        }
    }

    var icon: String {
        switch status {
        case .placed: return "checkmark.circle.fill"
        case .due, .pending: return "circle.dotted"
        case .conflict: return "exclamationmark.circle.fill"
        default: return "minus.circle"
        }
    }

    var tint: Color {
        switch status {
        case .placed: return .green
        case .conflict: return .orange
        default: return .secondary
        }
    }
}

/// What removing a rule takes with it.
enum RuleRemoval {
    static func button(_ upcoming: Int) -> String {
        upcoming == 0 ? "Remove Rule" : upcoming == 1 ? "Remove Rule and Event" : "Remove Rule and Events"
    }
    static func message(_ upcoming: Int) -> String {
        upcoming == 0 ? "It has no upcoming events. Past ones stay."
            : upcoming == 1 ? "Its 1 upcoming event will be deleted. Past ones stay."
            : "Its \(upcoming) upcoming events will be deleted. Past ones stay."
    }
}

struct RuleWhenFields: View {
    @Binding var rule: Rule
    @State private var newDate = Date()

    private static let leads = [0, 1, 2, 3, 7, 14, 21, 28, 42, 56]

    var body: some View {
        Picker("Repeats", selection: $rule.schedule.kind) {
            Text("Weekly").tag(RuleSchedule.Kind.weekly)
            Text("Monthly").tag(RuleSchedule.Kind.monthly)
            Text("On certain dates").tag(RuleSchedule.Kind.dates)
        }
        switch rule.schedule.kind {
        case .weekly:
            LabeledContent("On") { RuleDayPicker(days: $rule.schedule.weekdays) }
            Picker("Every", selection: Binding(
                get: { rule.schedule.everyWeeks },
                set: { n in
                    rule.schedule.everyWeeks = n
                    if n > 1, rule.schedule.anchor == nil { rule.schedule.anchor = CalendarDay(Date(), in: .current) }
                })) {
                Text("Week").tag(1)
                ForEach(2...max(8, rule.schedule.everyWeeks), id: \.self) { Text("\($0) weeks").tag($0) }
            }
            if rule.schedule.everyWeeks > 1 {
                DatePicker("Counting from the week of", selection: Binding(
                    get: { Self.date(rule.schedule.anchor ?? CalendarDay(Date(), in: .current)) },
                    set: { rule.schedule.anchor = CalendarDay($0, in: .current) }), displayedComponents: .date)
            }
        case .monthly:
            Picker("Which", selection: Binding(
                get: { rule.schedule.ordinals.first ?? 0 }, set: { rule.schedule.ordinals = $0 == 0 ? [] : [$0] })) {
                Text("— choose —").tag(0)
                ForEach([(1, "First"), (2, "Second"), (3, "Third"), (4, "Fourth"), (5, "Fifth"), (-1, "Last")], id: \.0) {
                    Text($0.1).tag($0.0)
                }
            }
            LabeledContent("On") { RuleDayPicker(days: $rule.schedule.weekdays) }
        case .dates:
            ForEach(rule.schedule.dates, id: \.self) { day in
                LabeledContent(Self.date(day).formatted(date: .complete, time: .omitted)) {
                    Button("Remove") { rule.schedule.dates.removeAll { $0 == day } }.buttonStyle(.borderless).foregroundStyle(Color.accentColor)
                }
            }
            LabeledContent("Add a date") {
                HStack {
                    DatePicker("Date", selection: $newDate, displayedComponents: .date).labelsHidden()
                    Button("Add") {
                        let day = CalendarDay(newDate, in: .current)
                        if !rule.schedule.dates.contains(day) { rule.schedule.dates = (rule.schedule.dates + [day]).sorted() }
                    }
                }
            }
        }
        Toggle("All day", isOn: $rule.allDay)
        if !rule.allDay {
            DatePicker("From", selection: time($rule.startMinute), displayedComponents: .hourAndMinute)
            DatePicker(rule.endMinute < rule.startMinute ? "To, the next day" : "To",
                       selection: time($rule.endMinute), displayedComponents: .hourAndMinute)
            Picker("Time zone", selection: $rule.timeZone) {
                ForEach(zones, id: \.self) { Text($0.replacingOccurrences(of: "_", with: " ")).tag($0) }
            }
        }
        Picker("Place it", selection: $rule.leadDays) {
            ForEach(Array(Set(Self.leads + [rule.leadDays])).sorted(), id: \.self) {
                Text($0 == 0 ? "On the day" : RuleSummary.ahead($0)).tag($0)
            }
        }
    }

    /// The device's own zone first, as the Request Page's picker has it.
    private var zones: [String] {
        let here = TimeZone.current.identifier
        let known = TimeZone.knownTimeZoneIdentifiers.filter { $0 != here }
        return [here] + (rule.timeZone == here || known.contains(rule.timeZone) ? [] : [rule.timeZone]) + known
    }

    private static func date(_ day: CalendarDay) -> Date { day.at(minute: 720, in: .current) }

    /// Minutes from midnight through a picker that speaks `Date`, on a day
    /// without a clock change.
    private func time(_ minutes: Binding<Int>) -> Binding<Date> {
        let day = CalendarDay(year: 2026, month: 1, day: 15)!
        return Binding(
            get: { day.at(minute: minutes.wrappedValue % 1440, in: .current) },
            set: { d in
                let c = Calendar.current.dateComponents([.hour, .minute], from: d)
                minutes.wrappedValue = (c.hour ?? 0) * 60 + (c.minute ?? 0)
            })
    }
}

/// Weekday chips where none picked means none. `DayPicker` reads none as all.
struct RuleDayPicker: View {
    @Binding var days: [Int]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(zip(1...7, Calendar.current.veryShortStandaloneWeekdaySymbols)), id: \.0) { n, label in
                let on = days.contains(n)
                Button {
                    if on { days.removeAll { $0 == n } } else { days = (days + [n]).sorted() }
                } label: {
                    Text(label)
                        .font(.caption)
                        .frame(width: 26, height: 26)
                        .background(on ? Color.accentColor : Color.secondary.opacity(0.15))
                        .foregroundStyle(on ? Color.white : Color.primary)
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Calendar.current.standaloneWeekdaySymbols[n - 1])
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }
}

struct RuleUnlessFields: View {
    @Binding var rule: Rule
    let calendars: [CalendarInfo]

    var body: some View {
        ForEach(rule.unless.indices, id: \.self) { i in
            let c = condition(i)
            LabeledContent("Look in") { CalendarsMenu(refs: c.calendars, calendars: calendars) }
            Picker("For", selection: c.match) {
                Text("Any all-day event").tag(SkipCondition.Match.allDay)
                Text("Any event over several days").tag(SkipCondition.Match.multiDay)
                Text("Any event").tag(SkipCondition.Match.anyEvent)
                Text("Words in the title").tag(SkipCondition.Match.titleContains)
                Text("A tag in the notes").tag(SkipCondition.Match.tag)
            }
            if c.wrappedValue.match == .titleContains || c.wrappedValue.match == .tag {
                TextField(c.wrappedValue.match == .tag ? "Tag" : "Title contains", text: c.text,
                          prompt: Text(c.wrappedValue.match == .tag ? "#travel" : "Offsite"))
            }
            Picker("On", selection: c.scope) {
                Text("The same day").tag(SkipCondition.Scope.sameDay)
                Text("The same week").tag(SkipCondition.Scope.sameWeek)
                Text("Days around it").tag(SkipCondition.Scope.withinDays)
            }
            if c.wrappedValue.scope == .withinDays {
                Stepper("Within \(c.wrappedValue.days) day\(c.wrappedValue.days == 1 ? "" : "s")", value: c.days, in: 1...60)
            }
            Button("Remove Condition") { if rule.unless.indices.contains(i) { rule.unless.remove(at: i) } }
                .buttonStyle(.borderless).foregroundStyle(Color.accentColor)
        }
        Button("Add Condition") {
            rule.unless.append(SkipCondition(calendars: [], match: .allDay))
        }
        .buttonStyle(.borderless).foregroundStyle(Color.accentColor)
        if !rule.unless.isEmpty {
            Text("If one of these calendars goes missing, nothing new is placed until it is back.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    /// By index, and safe against a row still on screen after its condition is
    /// removed.
    private func condition(_ i: Int) -> Binding<SkipCondition> {
        Binding(get: { rule.unless.indices.contains(i) ? rule.unless[i] : SkipCondition(calendars: []) },
                set: { if rule.unless.indices.contains(i) { rule.unless[i] = $0 } })
    }
}

/// Any number of calendars, in one row.
struct CalendarsMenu: View {
    @Binding var refs: [CalRef]
    let calendars: [CalendarInfo]

    var body: some View {
        Menu {
            ForEach(calendars) { c in
                Toggle(c.label, isOn: Binding(
                    get: { refs.contains { $0.refers(to: c, among: calendars) } },
                    set: { on in
                        refs.removeAll { $0.refers(to: c, among: calendars) }
                        if on { refs.append(CalRef(c)) }
                    }))
            }
            // One that is gone can only be let go of.
            ForEach(refs.filter { $0.resolve(in: calendars) == nil }, id: \.self) { gone in
                Button("Remove “\(gone.title)” (missing)") { refs.removeAll { $0 == gone } }
            }
        } label: {
            Text(refs.isEmpty ? "— choose —" : refs.count == 1 ? (refs[0].resolve(in: calendars)?.label ?? refs[0].title) : "\(refs.count) calendars")
        }
        .fixedSize()
    }
}

struct RuleVisibilityFields: View {
    @Binding var rule: Rule

    var body: some View {
        Toggle("Hide from mirrors", isOn: $rule.hideFromMirrors)
        Toggle("Hide from AskWhen.me", isOn: $rule.hideFromAskWhen)
        Text("Hidden from AskWhen.me, the time stays open to people who ask for one. Other people who can see the calendar still see the event.")
            .font(.caption).foregroundStyle(.secondary)
    }
}

struct RuleAdvancedFields: View {
    @Binding var rule: Rule
    let calendars: [CalendarInfo]
    /// What the target calendar can hold. Fewer than two leave no choice.
    let availabilities: [Rule.Availability]

    var body: some View {
        if availabilities.count > 1 {
            Picker("Show as", selection: $rule.availability) {
                ForEach(Array(Set(availabilities + [rule.availability])).sorted { $0.rawValue < $1.rawValue }, id: \.self) {
                    Text(Self.name($0) + (availabilities.contains($0) ? "" : " (not on this calendar)")).tag($0)
                }
            }
        }
        TextField("Notes", text: $rule.notes, prompt: Text("Optional"), axis: .vertical).lineLimit(1...4)
        Picker("Alert", selection: Binding(
            get: { rule.alarms.first ?? -1 }, set: { rule.alarms = $0 < 0 ? [] : [$0] })) {
            Text("None").tag(-1)
            ForEach(Array(Set([0, 5, 15, 30, 60, 1440] + rule.alarms.prefix(1))).sorted(), id: \.self) {
                Text(Self.alert($0)).tag($0)
            }
        }
        Picker("If the time is taken", selection: $rule.conflict.policy) {
            Text("Place it anyway").tag(ConflictRule.Policy.createAnyway)
            Text("Leave it out").tag(ConflictRule.Policy.skip)
        }
        if rule.conflict.policy == .skip {
            LabeledContent("Taken on") { CalendarsMenu(refs: $rule.conflict.calendars, calendars: calendars) }
        }
        Picker("Once placed", selection: $rule.placement) {
            Text("It stays").tag(Rule.Placement.fixed)
            Text("Take it back if something comes up").tag(Rule.Placement.live)
        }
        Picker("Tell me before placing", selection: $rule.noticeDays) {
            Text("Never").tag(0)
            ForEach(Array(Set([1, 2, 3, 5, 7] + (rule.noticeDays > 0 ? [rule.noticeDays] : []))).sorted(), id: \.self) {
                Text($0 == 1 ? "1 day before" : "\($0) days before").tag($0)
            }
        }
    }

    private static func name(_ a: Rule.Availability) -> String {
        switch a {
        case .busy: return "Busy"
        case .free: return "Free"
        case .tentative: return "Tentative"
        case .outOfOffice: return "Out of office"
        }
    }

    private static func alert(_ minutes: Int) -> String {
        switch minutes {
        case 0: return "When it starts"
        case 60: return "1 hour before"
        case 1440: return "1 day before"
        default: return "\(minutes) minutes before"
        }
    }
}
