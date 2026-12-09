import SwiftUI

/// One moment in a package's trip: what happened, or what comes next.
struct DeliveryMoment: Identifiable, Hashable {
    let id: Int
    /// When it happened; for a step still to come, when it's expected, if
    /// the carrier has said (nil: not known yet).
    let date: Date?
    let title: String
    let detail: String
    let symbol: String
    /// A step still to come, not an event.
    var expected = false
}

/// An order's trip as moments: what the brand's emails (through the
/// Marracat order email) and the carrier said, then the steps still to come.
enum DeliveryTimeline {
    struct Trip: Equatable {
        let moments: [DeliveryMoment]
        /// The latest moment that actually happened.
        let current: Int
    }

    private typealias Past = (date: Date, rank: Double, title: String, detail: String, symbol: String)
    private static let rank = ["shipped": 1, "out_for_delivery": 2, "delivered": 3]
    static let problemSymbol = "exclamationmark.triangle"

    static func trip(placed: Date, events: [RelayEvent], brand: String, carrierName: (String?) -> String) -> Trip {
        let sorted = events.sorted { $0.received < $1.received }
        let carrier = carrierName(sorted.last { $0.carrier != nil }?.carrier)
        let orderName = sorted.compactMap(\.orderName).first
        var past: [Past] = [(placed, 0, String(localized: "Ordered", comment: "Delivery timeline step"),
                             orderName.map { String(localized: "\(brand) · order \($0)", comment: "Delivery timeline detail; arguments: brand, order number like #1042") } ?? brand,
                             "bag")]
        if let c = sorted.first(where: { $0.kind == "confirmation" }) {
            past.append((c.date, 0.5, String(localized: "Confirmed", comment: "Delivery timeline step: the brand confirmed the order"),
                         String(localized: "\(brand) emailed the confirmation", comment: "Delivery timeline detail; the argument is a brand"), "envelope"))
        }
        // The brand's emails: the first of each kind.
        var seen = Set<String>()
        for e in sorted where rank[e.kind] != nil && !seen.contains(e.kind) {
            seen.insert(e.kind)
            past.append(moment(step: e.kind, date: e.date, carrier: carrier, carrierSaid: nil, number: e.trackingNumber, brand: brand))
        }
        // The carrier's latest word, when it's newer: a step the brand never
        // emailed, a problem, or a fresh "on its way" scan.
        if let t = sorted.last(where: { $0.trackingUpdated != nil && $0.trackingStep != nil }),
           let step = t.trackingStep, let updated = t.trackingUpdated {
            let when = Date(timeIntervalSince1970: updated / 1000)
            let latest = past.map(\.date).max() ?? placed
            let said = t.trackingDetail.map { "\(carrier) · \($0)" } ?? carrier
            if step == "problem" {
                past.append((max(when, latest), 9, String(localized: "Delivery problem", comment: "Delivery timeline step: the carrier reported a problem"),
                             said, problemSymbol))
            } else if !seen.contains(step), rank[step] != nil {
                seen.insert(step)
                past.append(moment(step: step, date: max(when, latest), carrier: carrier, carrierSaid: t.trackingDetail, number: t.trackingNumber, brand: brand))
            } else if step == "shipped", when > latest {
                past.append((when, 1.5, String(localized: "On its way", comment: "Delivery timeline step: the carrier's latest scan while in transit"),
                             said, "shippingbox"))
            }
        }
        past.sort { ($0.date, $0.rank) < ($1.date, $1.rank) }
        var moments = past.enumerated().map { i, p in
            DeliveryMoment(id: i, date: p.date, title: p.title, detail: p.detail, symbol: p.symbol)
        }
        let current = moments.count - 1
        // What's still to come, unless it's all there or something went wrong.
        guard !past.contains(where: { $0.rank == 9 }) else { return Trip(moments: moments, current: current) }
        let reached = seen.compactMap { rank[$0] }.max() ?? 0
        let day = sorted.compactMap(\.estDelivery).last.flatMap(Self.day)
        func add(_ title: String, _ detail: String, _ symbol: String, hour: Int?) {
            let date = day.flatMap { d in hour.flatMap { Calendar.current.date(bySettingHour: $0, minute: 0, second: 0, of: d) } }
            moments.append(DeliveryMoment(id: moments.count, date: date, title: title, detail: detail, symbol: symbol, expected: true))
        }
        if reached < 1 {
            add(String(localized: "Shipped", comment: "Delivery timeline step"),
                String(localized: "\(brand) emails when it ships", comment: "Delivery timeline detail for a step to come; the argument is a brand"), "shippingbox", hour: nil)
        }
        if reached < 2 {
            add(String(localized: "Out for delivery", comment: "Order status"),
                day != nil ? String(localized: "\(carrier) · on the delivery day", comment: "Delivery timeline detail for a step to come; the argument is a carrier like UPS")
                           : String(localized: "Once it's close", comment: "Delivery timeline detail for a step to come, before a delivery day is known"),
                "box.truck", hour: 8)
        }
        if reached < 3 {
            add(String(localized: "Delivered", comment: "Order tracker step"),
                day != nil ? String(localized: "Expected by the end of the day", comment: "Delivery timeline detail for the expected delivery")
                           : String(localized: "The carrier will give a day", comment: "Delivery timeline detail before a delivery day is known"),
                "house", hour: 20)
        }
        return Trip(moments: moments, current: current)
    }

    private static func moment(step: String, date: Date, carrier: String, carrierSaid: String?, number: String?, brand: String) -> Past {
        let said = carrierSaid.map { "\(carrier) · \($0)" }
        switch step {
        case "shipped":
            let tail = number.map { String($0.suffix(4)) }
            return (date, 1, String(localized: "Shipped", comment: "Delivery timeline step"),
                    said ?? tail.map { String(localized: "\(carrier) · tracking …\($0)", comment: "Delivery timeline detail; arguments: carrier, last 4 digits of the tracking number after an ellipsis") }
                    ?? String(localized: "\(brand) sent it", comment: "Delivery timeline detail; the argument is a brand"), "shippingbox")
        case "out_for_delivery":
            return (date, 2, String(localized: "Out for delivery", comment: "Order status"),
                    said ?? String(localized: "\(carrier) · arriving today", comment: "Delivery timeline detail; the argument is a carrier"), "box.truck")
        default:
            return (date, 3, String(localized: "Delivered", comment: "Order tracker step"), said ?? carrier, "house")
        }
    }

    static func day(_ s: String) -> Date? {
        let f = DateFormatter(); f.calendar = Calendar(identifier: .gregorian); f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current; f.dateFormat = "yyyy-MM-dd"
        return f.date(from: s)
    }
}

/// The package's whole trip in one card on Order details (owner, 2026-12-08,
/// from a scrolling "activity" timeline he liked): what already happened,
/// where it is now, and what comes next. Scrolling the list moves through time;
/// the header and the strip follow the row in focus. The card never expands
/// or opens its own screen, and leaving the page puts it back on now.
struct DeliveryTimelineCard: View {
    let moments: [DeliveryMoment]
    let current: Int

    @State private var focused: Int?
    private let rowHeight: CGFloat = 66
    private var listHeight: CGFloat { rowHeight * CGFloat(min(4, max(moments.count, 3))) }

    init(trip: DeliveryTimeline.Trip) {
        moments = trip.moments; current = trip.current
        _focused = State(initialValue: trip.current)
    }

    private var focus: Int { min(max(focused ?? current, 0), moments.count - 1) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            JourneyStrip(moments: moments, current: current, focus: focus)
                .padding(.top, 12)
            list.padding(.top, 10)
        }
        .padding(16)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 20))
        .overlay(alignment: .bottomTrailing) {
            if focus != current {
                Button { withAnimation(.snappy) { focused = current } } label: {
                    Label { Text("Now", comment: "Delivery timeline button: scrolls back to the package's current status") }
                        icon: { Image(systemName: focus < current ? "arrow.down" : "arrow.up") }
                        .brandFont(.caption.weight(.medium))
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .foregroundStyle(Theme.canvas)
                        .background(Color.primary, in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(14)
                .transition(.opacity.combined(with: .scale(scale: 0.9)))
                .accessibilityLabel(Text("Back to the latest update", comment: "VoiceOver: the delivery timeline's Now button"))
                .accessibilityIdentifier("deliveryTimelineNow")
            }
        }
        // Back on now whenever the page comes or goes: another tab, the
        // brand's store, the product, or leaving Order details.
        .onAppear { focused = current }
        .onDisappear { focused = current }
        .sensoryFeedback(.selection, trigger: focused)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("deliveryTimeline")
    }

    // MARK: Header: the focused moment's day and time.

    private var header: some View {
        let m = moments[focus]
        return HStack(alignment: .firstTextBaseline) {
            Text(phaseTitle).brandFont(.headline)
            Spacer()
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                if let date = m.date {
                    Text(date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                        .brandFont(.headline).monospacedDigit()
                    Text("  " + (m.expected ? String(localized: "expected", comment: "Delivery timeline: after the date of a step still to come")
                                            : date.formatted(.dateTime.hour().minute())))
                        .brandFont(.headline).monospacedDigit()
                        .foregroundStyle(Theme.textSecondary)
                } else {
                    Text("Not yet", comment: "Delivery timeline: a step still to come with no date yet")
                        .brandFont(.headline).foregroundStyle(Theme.textSecondary)
                }
            }
            .contentTransition(.numericText(value: Double(focus)))
            .animation(.snappy, value: focus)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("deliveryTimelineClock")
    }

    private var phaseTitle: String {
        if focus < current { return String(localized: "Earlier", comment: "Delivery timeline heading while looking at past steps") }
        if focus > current { return String(localized: "Coming up", comment: "Delivery timeline heading while looking at steps still to come") }
        return String(localized: "Now", comment: "Delivery timeline heading on the current step")
    }

    // MARK: The list: one row per moment, the focused one in the middle.

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    ForEach(moments) { m in
                        row(m).frame(height: rowHeight).id(m.id)
                    }
                }
                .scrollTargetLayout()
            }
            .frame(height: listHeight)
            .accessibilityIdentifier("deliveryTimelineList")
            // The first and last rows can reach the middle too.
            .contentMargins(.vertical, (listHeight - rowHeight) / 2, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
            .scrollPosition(id: $focused, anchor: .center)
            .scrollIndicators(.hidden)
            // Open on now (after the first layout pass, or the lazy rows
            // aren't there yet), and go back to it after leaving the page.
            .task {
                try? await Task.sleep(for: .milliseconds(80))
                proxy.scrollTo(current, anchor: .center)
            }
            .onDisappear { proxy.scrollTo(current, anchor: .center) }
            // Soft top and bottom edges, so rows fade in and out of the card.
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.16),
                                         .init(color: .black, location: 0.84), .init(color: .clear, location: 1)],
                                 startPoint: .top, endPoint: .bottom))
        }
    }

    private func row(_ m: DeliveryMoment) -> some View {
        let i = m.id
        let isFocus = i == focus
        let past = i <= current
        return HStack(alignment: .center, spacing: 12) {
            rail(i)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(m.title).brandFont(.subheadline.weight(.medium)).lineLimit(1)
                        .foregroundStyle(past ? Color.primary : Theme.textSecondary)
                    if i == current {
                        Text("Latest", comment: "Delivery timeline tag on the package's current step")
                            .brandFont(.caption2.weight(.medium))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .foregroundStyle(Theme.ink(Theme.delivered))
                            .background(Theme.delivered.opacity(0.16), in: Capsule())
                    }
                }
                Text(m.detail).brandFont(.caption).foregroundStyle(Theme.textSecondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            if let date = m.date {
                Text(m.expected ? date.formatted(.dateTime.weekday(.abbreviated)) : date.formatted(.dateTime.hour().minute()))
                    .brandFont(.caption).monospacedDigit().foregroundStyle(Theme.textSecondary)
            }
        }
        .padding(.horizontal, 10)
        .frame(maxHeight: .infinity)
        .background(isFocus ? Theme.canvas : .clear, in: RoundedRectangle(cornerRadius: 14))
        .opacity(isFocus ? 1 : 0.55)
        .animation(.snappy(duration: 0.2), value: isFocus)
        .contentShape(Rectangle())
        // A tap brings a row into focus; nothing opens.
        .onTapGesture { withAnimation(.snappy) { focused = i } }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(Self.spoken(m, current: current)))
        .accessibilityAddTraits(isFocus ? .isSelected : [])
        .accessibilityIdentifier("deliveryTimelineRow\(i)")
    }

    /// The dot and the line through it: green where the package has been,
    /// dashed grey where it hasn't yet.
    private func rail(_ i: Int) -> some View {
        let m = moments[i]
        let size: CGFloat = 26
        let tint = m.symbol == DeliveryTimeline.problemSymbol ? Color.orange : Theme.delivered
        return ZStack {
            VStack(spacing: 0) {
                segment(done: i <= current, hidden: i == 0)
                segment(done: i < current, hidden: i == moments.count - 1)
            }
            .frame(width: 3)
            ZStack {
                if i < current {
                    Circle().fill(Theme.delivered)
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .medium)).foregroundStyle(.white)
                } else if i == current {
                    Circle().fill(tint)
                    Image(systemName: m.symbol).font(.system(size: 11, weight: .medium)).foregroundStyle(.white)
                    Pulse(color: tint)
                } else {
                    Circle().fill(Theme.surface)
                    Circle().strokeBorder(Theme.textSecondary.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
                    Image(systemName: m.symbol).font(.system(size: 10, weight: .medium)).foregroundStyle(Theme.textSecondary)
                }
            }
            .frame(width: size, height: size)
        }
        .frame(width: size)
        .frame(maxHeight: .infinity)
        .accessibilityHidden(true)
    }

    private func segment(done: Bool, hidden: Bool) -> some View {
        Group {
            if hidden { Color.clear }
            else if done { Rectangle().fill(Theme.delivered) }
            else { DashedLine().stroke(Theme.textSecondary.opacity(0.45), style: StrokeStyle(lineWidth: 2, dash: [3, 4])) }
        }
        .frame(maxHeight: .infinity)
    }

    /// What VoiceOver reads for a row.
    static func spoken(_ m: DeliveryMoment, current: Int) -> String {
        guard let date = m.date else {
            return String(localized: "\(m.title), not yet. \(m.detail)", comment: "VoiceOver: a delivery step still to come with no date; arguments: step, detail")
        }
        let day = date.formatted(.dateTime.weekday(.wide).month(.wide).day())
        if m.expected { return String(localized: "\(m.title), expected \(day). \(m.detail)", comment: "VoiceOver: a delivery step still to come; arguments: step, day, detail") }
        let time = date.formatted(.dateTime.hour().minute())
        let said = String(localized: "\(m.title), \(day) at \(time). \(m.detail)", comment: "VoiceOver: a delivery step that happened; arguments: step, day, time, detail")
        return m.id == current ? String(localized: "Latest: \(said)", comment: "VoiceOver: the package's current step; the argument is the step read out") : said
    }
}

/// The trip at a glance: one dot per moment, green up to now and dashed
/// after; a ring marks the moment in focus.
private struct JourneyStrip: View {
    let moments: [DeliveryMoment]
    let current: Int
    let focus: Int

    var body: some View {
        VStack(spacing: 6) {
            GeometryReader { g in
                let w = g.size.width
                ZStack(alignment: .leading) {
                    DashedLine(horizontal: true)
                        .stroke(Theme.textSecondary.opacity(0.45), style: StrokeStyle(lineWidth: 2, dash: [3, 4]))
                        .frame(height: 2)
                    Capsule().fill(Theme.delivered).frame(width: x(current, w), height: 3)
                    ForEach(moments) { m in
                        Circle()
                            .fill(m.id <= current ? Theme.delivered : Theme.textSecondary.opacity(0.5))
                            .frame(width: 5, height: 5)
                            .offset(x: x(m.id, w) - 2.5)
                    }
                    Circle()
                        .strokeBorder(Color.primary, lineWidth: 2.5)
                        .background(Circle().fill(Theme.surface))
                        .frame(width: 14, height: 14)
                        .offset(x: x(focus, w) - 7)
                        .animation(.snappy, value: focus)
                }
                .frame(height: 14)
                .frame(maxHeight: .infinity, alignment: .center)
            }
            .frame(height: 14)
            GeometryReader { g in
                ZStack(alignment: .topLeading) {
                    Text(label(moments.first!))
                    if current > 0 && current < moments.count - 1 {
                        Text("Now", comment: "Delivery timeline strip: the present moment")
                            .foregroundStyle(Color.primary)
                            .fixedSize()
                            .frame(width: 60)
                            .offset(x: min(max(x(current, g.size.width) - 30, 44), g.size.width - 104))
                    }
                    Text(label(moments.last!))
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            .frame(height: 16)
            .brandFont(.caption2).foregroundStyle(Theme.textSecondary)
        }
        .accessibilityHidden(true)
    }

    private func label(_ m: DeliveryMoment) -> String {
        m.date?.formatted(.dateTime.month(.abbreviated).day()) ?? m.title
    }

    private func x(_ i: Int, _ w: CGFloat) -> CGFloat {
        moments.count > 1 ? w * CGFloat(i) / CGFloat(moments.count - 1) : 0
    }
}

private struct DashedLine: Shape {
    var horizontal = false
    func path(in r: CGRect) -> Path {
        var p = Path()
        if horizontal { p.move(to: CGPoint(x: 0, y: r.midY)); p.addLine(to: CGPoint(x: r.maxX, y: r.midY)) }
        else { p.move(to: CGPoint(x: r.midX, y: 0)); p.addLine(to: CGPoint(x: r.midX, y: r.maxY)) }
        return p
    }
}

/// A soft ring breathing out from the current step's dot.
private struct Pulse: View {
    let color: Color
    @State private var on = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        Circle().stroke(color, lineWidth: 2)
            .scaleEffect(on ? 1.7 : 1).opacity(on ? 0 : 0.8)
            .onAppear {
                guard !reduceMotion, !MarracatApp.noAnimations else { return }
                withAnimation(.easeOut(duration: 1.4).repeatForever(autoreverses: false)) { on = true }
            }
    }
}
