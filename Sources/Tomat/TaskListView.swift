import SwiftUI

/// Shared grid so every row lines up: icons in one column, titles in the next,
/// times on one right edge. Decorations (chip fills, outlines) draw outside that grid.
enum ListMetrics {
    static let outer: CGFloat = 10      // window edge → row background
    static let inner: CGFloat = 13      // row background → content (23pt from the window edge)
    static let iconColumn: CGFloat = 18
    static let gap: CGFloat = 10
    static let rowHeight: CGFloat = 32 // follows the 13pt text
}

/// "TASKS" list: open tasks with their time boxes, an add row, and the completed pile.
struct TaskListView: View {
    @Environment(PomodoroTimer.self) private var timer
    let theme: Theme
    @Binding var adding: Bool
    /// True when the list (nearly) fills its space, so the toolbar should dock to save room.
    @Binding var crowded: Bool
    @State private var contentHeight: CGFloat = 0
    @State private var visibleHeight: CGFloat = 0
    @State private var draft = ""
    @State private var showDone = false
    @FocusState private var draftFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
                .padding(.horizontal, ListMetrics.outer + ListMetrics.inner)

            // The window has a fixed height, so everything below the header scrolls.
            if Snapshot.isActive {
                list.padding(.horizontal, ListMetrics.outer) // ImageRenderer can't draw ScrollView
            } else {
                ScrollView {
                    list
                        .padding(.horizontal, ListMetrics.outer)
                        .padding(.bottom, 12)
                        .background(GeometryReader { g in
                            Color.clear.onAppear { contentHeight = g.size.height }
                                .onChange(of: g.size.height) { _, h in contentHeight = h; updateCrowded() }
                        })
                }
                .scrollIndicators(.never)
                .background(GeometryReader { g in
                    Color.clear.onAppear { visibleHeight = g.size.height; updateCrowded() }
                        .onChange(of: g.size.height) { _, h in visibleHeight = h; updateCrowded() }
                })
            }
        }
        .onChange(of: adding) { _, isAdding in
            if isAdding { DispatchQueue.main.async { draftFocused = true } }
        }
    }

    @ViewBuilder
    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            let open = timer.openTasks
            rows(open)

            if !adding, open.isEmpty {
                Text("No tasks yet. Add one and give it a time box.")
                    .font(.system(size: 12))
                    .foregroundStyle(theme.inkDim)
                    .padding(.horizontal, ListMetrics.inner)
                    .frame(height: ListMetrics.rowHeight)
            }

            if adding {
                addRow
            } else {
                AddTaskRow(theme: theme) { adding = true }
            }

            DashedLine(color: theme.inkDim.opacity(0.4))
                .padding(.vertical, 12)

            let done = timer.doneTasks
            if !done.isEmpty {
                HStack {
                    Button(showDone ? "Hide completed tasks" : "Show \(done.count) completed task\(done.count == 1 ? "" : "s")") {
                        withAnimation(.easeOut(duration: 0.2)) { showDone.toggle() }
                    }
                    Spacer()
                    Button("Clear") {
                        timer.clearDone()
                    }
                }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(theme.inkDim)
                .padding(.horizontal, ListMetrics.inner)
                .frame(height: 28)

                if showDone { rows(done) }
            }
        }
    }

    private var header: some View {
        HStack(spacing: ListMetrics.gap) {
            DotMatrixText(text: "TASKS", pitch: 1.8, color: theme.ink, pixel: true)
                .help("\(timer.completedFocus) focus sessions today, \(Int(timer.focusedToday / 60)) min focused")

            Spacer()

            PixelSky(dark: theme.isDark)
        }
        .frame(height: 28)
    }

    private func rows(_ items: [TaskItem]) -> some View {
        VStack(spacing: 0) {
            ForEach(items) { TaskRow(item: $0, theme: theme) }
        }
    }

    /// Muted row in the list, same height and corner as a task. Opens the existing new-task field.
    private struct AddTaskRow: View {
        let theme: Theme
        let action: () -> Void
        @State private var hovering = false

        var body: some View {
            Button(action: action) {
                HStack(spacing: ListMetrics.gap) {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(theme.inkDim)
                        .frame(width: ListMetrics.iconColumn)
                    Text("Add task")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(theme.inkDim)
                    Spacer(minLength: 0)
                }
                .padding(.leading, ListMetrics.inner)
                .padding(.trailing, ListMetrics.inner)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: ListMetrics.rowHeight)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(hovering ? theme.chip.opacity(0.5) : .clear)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Add task")
            .onHover { hovering = $0 }
        }
    }

    private var addRow: some View {
        HStack(spacing: ListMetrics.gap) {
            Image(systemName: "plus.circle")
                .font(.system(size: 14))
                .foregroundStyle(theme.inkDim)
                .frame(width: ListMetrics.iconColumn)
            TextField("New task, then Return", text: $draft)
                .textFieldStyle(.plain)
                .font(.system(size: 13, weight: .medium))
                .focused($draftFocused)
                .onSubmit(submit)
                .onExitCommand { adding = false; draft = "" }
            Text(formatClock(TimeInterval(Pref.int(Pref.newTask) * 60)))
                .font(.system(size: 13, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(theme.inkDim)
        }
        .padding(.horizontal, ListMetrics.inner)
        .frame(height: ListMetrics.rowHeight)
    }

    /// Hysteresis so the toolbar doesn't flicker between styles right at the boundary:
    /// dock when less than 16pt is spare, float again once more than 48pt is free.
    private func updateCrowded() {
        let spare = visibleHeight - contentHeight
        if !crowded, spare < 16 { crowded = true }
        else if crowded, spare > 48 { crowded = false }
    }

    private func submit() {
        guard !draft.trimmingCharacters(in: .whitespaces).isEmpty else {
            adding = false
            return
        }
        timer.addTask(draft)
        draft = ""
        draftFocused = true // keep going: type the next one
    }
}

private struct TaskRow: View {
    @Environment(PomodoroTimer.self) private var timer
    let item: TaskItem
    let theme: Theme
    @State private var hovering = false

    var body: some View {
        let active = item.id == timer.activeTaskID
        // Snapshot mode shows the first task as if hovered, to check its look.
        let showControls = hovering || (Snapshot.isActive && item.id == timer.openTasks.first?.id)
        HStack(spacing: ListMetrics.gap) {
            Button {
                timer.toggleDone(item)
            } label: {
                Image(systemName: item.done ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 14))
                    .foregroundStyle(theme.inkDim)
                    .frame(width: ListMetrics.iconColumn)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Text(item.title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(item.done ? theme.inkDim : theme.ink)
                .strikethrough(item.done, color: theme.inkDim)
                .lineLimit(1)

            Spacer(minLength: 8)

            if !item.done {
                DurationMenu(item: item, theme: theme, showControls: showControls)
            }
            // Only on hover: the pips sit at the right edge otherwise and slide over to make room.
            if showControls {
                DeleteButton(theme: theme) { timer.deleteTask(item) }
                    .transition(.opacity.combined(with: .move(edge: .trailing)))
            }
        }
        .animation(.easeOut(duration: 0.15), value: showControls)
        .padding(.leading, ListMetrics.inner)
        .padding(.trailing, ListMetrics.inner - 7) // chip has 7pt padding: its box lines up with the header badge
        .frame(height: ListMetrics.rowHeight)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(active ? theme.chip : (hovering ? theme.chip.opacity(0.5) : .clear))
        )
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture {
            guard !item.done else { return }
            timer.selectTask(item)
        }
        .contextMenu {
            if !item.done {
                Button("Put on timer") { timer.selectTask(item) }
                Button("+5 minutes") { timer.adjustTask(item, minutes: 5) }
                Button("−5 minutes") { timer.adjustTask(item, minutes: -5) }
                Divider()
            }
            Button("Delete", role: .destructive) { timer.deleteTask(item) }
        }
    }
}

/// "25:00 ⌄" chip: pick a time box for the task.
/// Bin shown on a hovered row; turns red under the pointer. Deletes right away (like the context menu).
private struct DeleteButton: View {
    let theme: Theme
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "trash")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(hovering ? Color(red: 0.89, green: 0.27, blue: 0.20) : theme.inkDim)
                .frame(width: 22, height: 22)
                .background(Circle().fill(hovering ? Color(red: 0.89, green: 0.27, blue: 0.20).opacity(0.12) : .clear))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Delete task")
        .onHover { hovering = $0 }
    }
}

/// Duration as tomato pips: one per 25-minute Pomodoro (a faded one for a part), plus a short label.
/// Click for preset durations.
private struct DurationMenu: View {
    @Environment(PomodoroTimer.self) private var timer
    let item: TaskItem
    let theme: Theme
    var showControls = false
    private let choices = [5, 10, 15, 20, 25, 30, 45, 60, 90, 120].filter { $0 >= DurationLimit.minimumMinutes }
    private static let tomato = Color(red: 0.89, green: 0.27, blue: 0.20)

    var body: some View {
        Menu {
            ForEach(choices, id: \.self) { m in
                Button {
                    timer.setTaskMinutes(item, m)
                } label: {
                    if m == item.minutes { Label(formatPlanned(m), systemImage: "checkmark") } else { Text(formatPlanned(m)) }
                }
            }
        } label: {
            pips.contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    private var pips: some View {
        let full = item.minutes / 25
        let partial = item.minutes % 25 > 0
        let shown = min(full + (partial ? 1 : 0), 5) // long tasks stop at five
        return HStack(spacing: 6) {
            HStack(spacing: 3) {
                ForEach(0..<shown, id: \.self) { i in
                    Circle()
                        .fill(Self.tomato.opacity(i < full ? 1 : 0.35))
                        .frame(width: 8, height: 8)
                }
            }
            Text(formatPlanned(item.minutes))
                .monospacedDigit()
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(theme.inkDim)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(Capsule().fill(theme.chip.opacity(showControls ? 1.8 : 0)))
        .help("\(item.minutes) min · \(full) Pomodoro\(full == 1 ? "" : "s")\(partial ? " and a bit" : "")")
    }
}

private struct DashedLine: View {
    let color: Color

    var body: some View {
        Line()
            .stroke(color, style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
            .frame(height: 1)
    }

    private struct Line: Shape {
        func path(in rect: CGRect) -> Path {
            Path { p in
                p.move(to: CGPoint(x: 0, y: rect.midY))
                p.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            }
        }
    }
}
