import SwiftUI

/// A reminder with a checkbox in its list's colour; ticking it completes the reminder in the Reminders app.
struct ReminderRow: View {
    let item: ReminderItem
    @ObservedObject var store: CalendarStore
    let now: Date
    var compact = false
    /// Extra leading space, so the checkbox lines up with the colour bars of event rows in the list.
    var indent: CGFloat = 0

    var body: some View {
        let done = store.completedReminderIDs.contains(item.id)
        let overdue = item.isOverdue(at: now) && !done
        let canToggle = item.canToggle(at: now)
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Button { store.toggleReminder(item) } label: {
                ZStack {
                    Circle()
                        .strokeBorder(item.color.opacity(canToggle ? 1 : 0.6),
                                      style: StrokeStyle(lineWidth: 1.5, dash: canToggle ? [] : [2, 2]))
                        .background(Circle().fill(done ? item.color : .clear))
                    if done {
                        Image(systemName: "checkmark")
                            .font(.system(size: 8, weight: .heavy))
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: 15, height: 15)
                .contentShape(Circle())
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
            }
            .buttonStyle(.plain)
            .disabled(!canToggle)
            .help(!canToggle ? "Upcoming repeat; it can be ticked off on its day"
                  : done ? "Mark as not completed" : "Mark as completed")

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 3) {
                    if item.priority > 0 {
                        Text(String(repeating: "!", count: item.priority <= 4 ? 3 : item.priority == 5 ? 2 : 1))
                            .font(.system(size: compact ? 11 : 12, weight: .bold))
                            .foregroundStyle(item.color)
                    }
                    Text(item.title)
                        .font(.system(size: compact ? 11 : 12, weight: .medium))
                        .strikethrough(done)
                        .foregroundStyle(done || item.isProjected ? .secondary : .primary)
                        .lineLimit(compact ? 1 : 2)
                    if item.recurrence != nil {
                        Image(systemName: "repeat")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                if !compact || overdue || item.hasTime {
                    Text(subtitle(overdue: overdue))
                        .font(.system(size: 10))
                        .foregroundStyle(overdue ? Color.red : Color.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, (compact ? 20 : 14) + indent)
        .padding(.trailing, 14)
        .padding(.vertical, compact ? 2 : 4)
        .contentShape(Rectangle())
        .contextMenu {
            if canToggle {
                Button(done ? "Mark as Not Completed" : "Mark as Completed") { store.toggleReminder(item) }
            }
            Button("Open in Reminders") { store.openInReminders(item) }
        }
    }

    private func subtitle(overdue: Bool) -> String {
        var parts: [String] = []
        if let due = item.due {
            let calendar = Calendar.current
            if overdue && !calendar.isDateInToday(due) {
                parts.append("Overdue · " + due.formatted(.dateTime.day().month(.abbreviated)))
            } else if item.hasTime {
                parts.append(due.formatted(date: .omitted, time: .shortened))
            }
        }
        if !compact || parts.isEmpty { parts.append(item.listTitle) }
        return parts.joined(separator: " · ")
    }
}

/// All incomplete reminders: overdue, by due day, then undated.
struct RemindersList: View {
    @ObservedObject var store: CalendarStore
    let now: Date

    var body: some View {
        if store.remindersAccess == .denied {
            VStack(spacing: 8) {
                Image(systemName: "checklist")
                    .font(.system(size: 26))
                    .foregroundStyle(.secondary)
                Text("CalTray needs access to your reminders.")
                    .font(.callout)
                Button("Open Privacy Settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders")!)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(24)
        } else if store.reminders.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "checkmark.circle")
                    .font(.system(size: 26))
                    .foregroundStyle(.green)
                Text("No reminders")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(24)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    ForEach(store.reminderSections, id: \.title) { section in
                        Section {
                            ForEach(section.items) { item in
                                ReminderRow(item: item, store: store, now: now)
                            }
                        } header: {
                            HStack {
                                Text(section.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(section.title == "Overdue" ? Color.red : Color.primary)
                                Text("\(section.items.count)")
                                    .font(.caption2.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(Capsule().fill(Color.primary.opacity(0.08)))
                                Spacer()
                            }
                            .padding(.horizontal, 14)
                            .padding(.top, 8)
                            .padding(.bottom, 4)
                            .background(.regularMaterial)
                        }
                    }
                }
                .padding(.bottom, 6)
            }
            .frame(maxHeight: 400)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}
