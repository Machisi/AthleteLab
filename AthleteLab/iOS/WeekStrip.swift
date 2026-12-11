import SwiftUI

struct WeekStrip: View {
    @Binding var selection: Date
    var marked: Set<Date> = []
    private var calendar: Calendar { var c = Calendar(identifier: .iso8601); c.timeZone = .current; return c }
    private var days: [Date] {
        let start = calendar.dateInterval(of: .weekOfYear, for: selection)!.start
        return (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
    }
    var body: some View {
        calendarContent
            .background { WeekSwipeSurface(moveWeek: moveWeek).accessibilityHidden(true) }
    }

    private var calendarContent: some View {
        VStack(spacing: 12) {
            Text(selection, format: .dateTime.month(.wide).year())
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 36)
                .accessibilityAddTraits(.isHeader)
                .accessibilityAction(named: Text("Semana anterior")) { moveWeek(-1) }
                .accessibilityAction(named: Text("Semana siguiente")) { moveWeek(1) }
            HStack(spacing: 6) {
                ForEach(days, id: \.self) { date in
                    let selected = calendar.isDate(date, inSameDayAs: selection)
                    let today = calendar.isDateInToday(date)
                    let hasSession = marked.contains(calendar.startOfDay(for: date))
                    Button { select(date) } label: {
                        VStack(spacing: 6) {
                            Text(date.formatted(.dateTime.weekday(.narrow)))
                                .font(today ? .caption.bold() : .caption)
                                .foregroundStyle(today ? LabPalette.accent : .secondary)
                            Text(date.formatted(.dateTime.day()))
                                .font(.subheadline.weight(.semibold))
                                .monospacedDigit()
                                .lineLimit(1)
                                .minimumScaleFactor(0.65)
                                .frame(width: 32, height: 32)
                                .background(selected ? LabPalette.coral : Color(uiColor: .tertiarySystemFill), in: Circle())
                                .foregroundStyle(selected ? LabPalette.ink : (today ? LabPalette.accent : Color.primary))
                            Capsule()
                                .fill(today ? LabPalette.accent : .clear)
                                .frame(width: 14, height: 2.5)
                            Circle()
                                .fill(hasSession ? LabPalette.accent : .clear)
                                .frame(width: 4.5, height: 4.5)
                        }
                        .frame(maxWidth: .infinity, minHeight: 68)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityHint(hasSession ? "Con entrenamiento previsto" : "")
                    .accessibilityLabel((today ? "Hoy, " : "") + date.formatted(date: .complete, time: .omitted))
                }
            }
        }
    }
    private func moveWeek(_ offset: Int) {
        if let date = WeekSwipeNavigation.shift(selection, by: offset, calendar: calendar) {
            selection = date
        }
    }

    private func select(_ date: Date) {
        selection = calendar.startOfDay(for: date)
    }
}

enum WeekSwipeNavigation {
    static func direction(horizontal: CGFloat, vertical: CGFloat) -> Int? {
        guard abs(horizontal) >= 36, isHorizontal(horizontal, vertical) else { return nil }
        return horizontal > 0 ? -1 : 1
    }

    static func isHorizontal(_ horizontal: CGFloat, _ vertical: CGFloat) -> Bool {
        abs(horizontal) > abs(vertical) * 1.5
    }

    static func shift(_ date: Date, by weeks: Int, calendar: Calendar) -> Date? {
        calendar.date(byAdding: .day, value: weeks * 7, to: calendar.startOfDay(for: date))
    }
}

private struct WeekSwipeSurface: UIViewRepresentable {
    let moveWeek: (Int) -> Void

    func makeUIView(context: Context) -> WeekSwipeAnchor {
        let anchor = WeekSwipeAnchor()
        anchor.moveWeek = moveWeek
        return anchor
    }

    func updateUIView(_ anchor: WeekSwipeAnchor, context: Context) {
        anchor.moveWeek = moveWeek
    }

    static func dismantleUIView(_ anchor: WeekSwipeAnchor, coordinator: ()) {
        anchor.detach()
    }
}

private final class WeekSwipeAnchor: UIView, UIGestureRecognizerDelegate {
    var moveWeek: ((Int) -> Void)?
    private lazy var pan: UIPanGestureRecognizer = {
        let recognizer = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        recognizer.delegate = self
        recognizer.maximumNumberOfTouches = 1
        recognizer.cancelsTouchesInView = true
        return recognizer
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        detach()
        guard window != nil else { return }
        // Observe the same touches as the day buttons and the vertical scroll view.
        // The background only defines where the drag can start.
        var ancestor = superview
        while let view = ancestor, !(view is UIScrollView) {
            ancestor = view.superview
        }
        if let ancestor {
            ancestor.addGestureRecognizer(pan)
        } else if let next {
            let controller = sequence(first: next, next: { $0.next })
                .compactMap { $0 as? UIViewController }.first
            controller?.viewIfLoaded?.addGestureRecognizer(pan)
        }
    }

    func detach() {
        pan.view?.removeGestureRecognizer(pan)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if let host = gestureRecognizer.view as? UIScrollView,
           !host.bounds.contains(touch.location(in: host)) { return false }
        return bounds.contains(touch.location(in: self))
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        let movement = pan.translation(in: pan.view)
        if movement != .zero {
            return WeekSwipeNavigation.isHorizontal(movement.x, movement.y)
        }
        let speed = pan.velocity(in: pan.view)
        return WeekSwipeNavigation.isHorizontal(speed.x, speed.y)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        other is UIPanGestureRecognizer && other.view is UIScrollView
    }

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        let movement = recognizer.translation(in: recognizer.view)
        if let direction = WeekSwipeNavigation.direction(horizontal: movement.x, vertical: movement.y) {
            moveWeek?(direction)
        }
    }
}
