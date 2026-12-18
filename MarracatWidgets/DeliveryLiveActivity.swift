import SwiftUI
import UIKit
import WidgetKit
import ActivityKit
import AppIntents

@main
struct MarracatWidgets: WidgetBundle {
    var body: some Widget {
        DeliveryLiveActivity()
        // Home Screen and Lock Screen widgets (HomeWidgets.swift).
        PriceDropsWidget()
        FeaturedBrandWidget()
        OrdersWidget()
    }
}

/// Today's deliveries on the Lock Screen and in the Dynamic Island.
/// Third-party Live Activities are clipped past 160 pt (Apple), so the
/// expanded island and the Lock Screen card stay to three short rows.
struct DeliveryLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DeliveryActivityAttributes.self) { context in
            LockScreenDelivery(state: context.state, activityID: context.activityID)
                .widgetURL(context.state.current?.url)
                // Dark glass (owner, 2026-10-26): a see-through black that
                // lets the wallpaper show through (Apple: set translucency
                // with opacity). Fixed dark tint, white text and white End
                // button in either appearance, so a light Lock Screen can't
                // put black text on it.
                .environment(\.colorScheme, .dark)
                .activityBackgroundTint(Color.black.opacity(0.55))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let state = context.state
            let order = state.current
            return DynamicIsland {
                // "Time first" (owner, 2026-12-17, picked from five): the
                // logo beside the camera, ‹ 1 of 2 › opposite it, then the
                // arrival time as the headline over the order and its photo,
                // and a van riding a line to the house.
                DynamicIslandExpandedRegion(.leading) {
                    MarracatLogo(size: 22)
                        .padding(.leading, 6)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    IslandPager(state: state, activityID: context.activityID)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    IslandTimeFirst(order: order, activityID: context.activityID)
                }
            } compactLeading: {
                IslandMark(order: order)
            } compactTrailing: {
                Text(state.openCount > 1 ? String(localized: "\(state.openCount) today", comment: "Live Activity count of today's deliveries") : (order?.shortStatus ?? ""))
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
                    .accessibilityLabel(state.openCount > 1 ? String(localized: "\(state.openCount) deliveries today", comment: "Live Activity VoiceOver count of today's deliveries") : (order?.statusLine ?? ""))
            } minimal: {
                IslandMark(order: order)
            }
            .widgetURL(order?.url)
            .keylineTint(statusTint(order))
        }
    }
}

/// Green for delivered, orange for a problem, otherwise the system's color.
private func statusTint(_ order: DeliveryOrder?) -> Color {
    switch order?.status {
    case "delivered": .green
    case "problem": .orange
    default: .primary
    }
}

/// The app icon (MARRACAT on white) where the card names who it's from, so a
/// delivery reads as Marracat's at a glance (owner, 2026-10-17). The compact
/// and minimal island slots use the tab bar's M instead (IslandMark): ~20 pt
/// is too small for the wordmark.
struct MarracatLogo: View {
    let size: CGFloat

    var body: some View {
        Image("MarracatLogo")
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.225, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// The tab bar's Marracat M for the compact and minimal Dynamic Island,
/// tinted green when delivered and orange on a problem.
struct IslandMark: View {
    let order: DeliveryOrder?

    var body: some View {
        MarracatMark()
            .stroke(statusTint(order), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            .frame(width: 20, height: 18)
            .accessibilityElement()
            .accessibilityLabel(order?.statusLine ?? String(localized: "Deliveries", comment: "Live Activity VoiceOver fallback"))
    }
}

/// The Lock Screen card, after River's (owner, 2026-10-26: "can we have our
/// live notification look like this?"): logo and position on top, the order
/// in grey, the status large and centred, then an arc from ordered to your
/// door with a dot where the package is now. ‹ › sit either side of the
/// status and only where there is another order.
struct LockScreenDelivery: View {
    let state: DeliveryActivityAttributes.ContentState
    let activityID: String

    var body: some View {
        if state.orders.count > 1 {
            DeliveryList(state: state, activityID: activityID)
        } else {
            single
        }
    }

    private var single: some View {
        let order = state.current
        return VStack(spacing: 4) {
            HStack(spacing: 6) {
                MarracatLogo(size: 20)
                Text(verbatim: "MARRACAT")
                    .font(.caption.weight(.bold))
                    .kerning(1.2)
                    .accessibilityHidden(true)
                Spacer(minLength: 4)
                if !state.position.isEmpty {
                    Text(state.position)
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                        .accessibilityLabel("Order \(state.position)")
                }
            }
            // Brand, then the item under it (owner, 2026-10-26).
            Text(order?.brand ?? String(localized: "Your orders", comment: "Live Activity title when no order is selected"))
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            if let item = order?.item, !item.isEmpty {
                Text(item)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            HStack(spacing: 4) {
                FlipButton(activityID: activityID, step: -1, shown: state.hasPrevious)
                Text(order?.statusLine ?? "")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(order?.status == "problem" ? Color.orange : Color.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity)
                FlipButton(activityID: activityID, step: 1, shown: state.hasNext)
            }
            .accessibilityElement(children: .contain)
            if let order {
                DeliveryArc(order: order, activityID: activityID)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

/// Two or more orders today: "Photo list" (owner, 2026-12-17, #1 of five
/// mock-ups in ~/Downloads/Marracat Lock Screen Card Alternatives): the
/// logo and "2 arriving today", then a row per order with its product photo,
/// brand over item, and its time or status as a pill. Every order shows at
/// once, so the Lock Screen needs no ‹ ›. Two rows get 42 pt photos; three
/// shrink to 30 pt to stay inside Apple's 160 pt; more say "+N more".
struct DeliveryList: View {
    let state: DeliveryActivityAttributes.ContentState
    let activityID: String
    static let maxRows = 3

    var body: some View {
        let open = state.openCount
        let shown = state.orders.count > Self.maxRows ? Self.maxRows - 1 : Self.maxRows
        let compact = min(state.orders.count, shown) > 2
        VStack(alignment: .leading, spacing: compact ? 6 : 10) {
            HStack(spacing: 8) {
                MarracatLogo(size: 20)
                Text(open > 0 ? String(localized: "\(open) arriving today", comment: "Live Activity header: how many orders are still coming today")
                              : String(localized: "All delivered", comment: "Live Activity header when every order today has arrived"))
                    .font(.system(size: 15, weight: .medium))
                    .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            ForEach(state.orders.prefix(shown)) { order in
                Link(destination: order.url ?? URL(string: "marracat://orders")!) {
                    DeliveryListRow(order: order, activityID: activityID, compact: compact)
                }
            }
            if state.orders.count > Self.maxRows {
                Text(String(localized: "+\(state.orders.count - shown) more", comment: "Live Activity: orders that don't fit on the card"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }
}

/// One order: its product photo (or status mark), the brand over the item,
/// and its time or status as a pill, or Dismiss once it's delivered.
struct DeliveryListRow: View {
    let order: DeliveryOrder
    let activityID: String
    var compact = false

    var body: some View {
        HStack(spacing: 12) {
            IslandPhoto(order: order, size: compact ? 30 : 42, fallback: true)
            VStack(alignment: .leading, spacing: compact ? 0 : 1) {
                Text(order.brand)
                    .font(.system(size: compact ? 13 : 15, weight: .medium))
                    .lineLimit(1)
                if let item = order.item, !item.isEmpty {
                    Text(item)
                        .font(.system(size: compact ? 11 : 13))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if order.status == DeliveryOrder.delivered {
                Button(intent: DismissDeliveryIntent(activityID: activityID, orderID: order.id)) {
                    Text(String(localized: "Dismiss", comment: "Live Activity button: take a delivered order off the card"))
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 10).frame(height: 24)
                        .background(Capsule().fill(.white.opacity(0.18)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss \(order.title)")
            } else {
                Text(order.listPill)
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(pillTint)
                    .lineLimit(1)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(pillTint.opacity(0.2)))
                    .fixedSize()
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(order.spoken)
    }

    /// Blue for a time or "Nearby", orange for a problem, grey for a status
    /// with no time (orange there would read as a problem).
    private var pillTint: Color {
        switch order.listPillKind {
        case .time: .blue
        case .problem: .orange
        case .status: Color(white: 0.75)
        }
    }
}

/// ‹ or ›, or the same space empty at either end.
struct FlipButton: View {
    let activityID: String
    let step: Int
    let shown: Bool
    var size: CGFloat = 28
    /// A filled circle behind the chevron, so the island's ‹ › read as
    /// buttons and are easy to hit (no swipe reaches a Live Activity).
    var filled = false

    var body: some View {
        if shown {
            Button(intent: FlipDeliveryIntent(activityID: activityID, step: step)) {
                Image(systemName: step < 0 ? "chevron.left" : "chevron.right")
                    .font(filled ? .body.weight(.medium) : size < 28 ? .footnote.weight(.medium) : .body.weight(.semibold))
                    .frame(width: size, height: size)
                    .background(Circle().fill(.white.opacity(filled ? 0.16 : 0)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(step < 0 ? "Previous order" : "Next order")
        } else {
            Color.clear.frame(width: size, height: size).accessibilityHidden(true)
        }
    }
}

/// The curve from ordered to your door: solid behind the package, dotted
/// ahead, a dot where it is with the carrier and time under it, and a house
/// at the end (or Dismiss once it's delivered).
struct DeliveryArc: View {
    let order: DeliveryOrder
    let activityID: String

    var body: some View {
        let t = order.progress
        let tint = statusTint(order) == .primary ? Color.white : statusTint(order)
        HStack(alignment: .bottom, spacing: 6) {
            GeometryReader { geo in
                let curve = ArcCurve()
                let dot = ArcCurve.point(at: t, in: geo.size)
                ZStack(alignment: .topLeading) {
                    curve
                        .trim(from: t, to: 1)
                        .stroke(.white.opacity(0.45), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [0.5, 5]))
                    curve
                        .trim(from: 0, to: t)
                        .stroke(LinearGradient(colors: [tint.opacity(0.15), tint], startPoint: .leading, endPoint: .trailing),
                                style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    Circle()
                        .fill(tint)
                        .frame(width: 9, height: 9)
                        .position(dot)
                    if let detail = order.detail {
                        Text(detail)
                            .font(.caption2.weight(.semibold))
                            .lineLimit(1)
                            .fixedSize()
                            .position(x: min(max(dot.x, 50), geo.size.width - 50), y: dot.y + 13)
                    }
                }
            }
            .frame(height: 34)
            .accessibilityElement()
            .accessibilityLabel(order.spoken)
            if order.status == DeliveryOrder.delivered {
                Button(intent: DismissDeliveryIntent(activityID: activityID, orderID: order.id)) {
                    Text(String(localized: "Dismiss", comment: "Live Activity button: take a delivered order off the card"))
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10).frame(height: 26)
                        .background(Capsule().fill(.white.opacity(0.18)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss \(order.title)")
            } else {
                Image(systemName: "house")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 12)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// A gentle rise and fall across the card (a quadratic curve).
struct ArcCurve: Shape {
    static func ends(in size: CGSize) -> (CGPoint, CGPoint, CGPoint) {
        (CGPoint(x: 4, y: size.height * 0.62), CGPoint(x: size.width / 2, y: -size.height * 0.2),
         CGPoint(x: size.width - 4, y: size.height * 0.5))
    }

    static func point(at t: Double, in size: CGSize) -> CGPoint {
        let (a, c, b) = ends(in: size)
        let u = 1 - t
        return CGPoint(x: u * u * a.x + 2 * u * t * c.x + t * t * b.x, y: u * u * a.y + 2 * u * t * c.y + t * t * b.y)
    }

    func path(in rect: CGRect) -> Path {
        let (a, c, b) = Self.ends(in: rect.size)
        var p = Path()
        p.move(to: a)
        p.addQuadCurve(to: b, control: c)
        return p
    }
}

/// The island's ‹ 1 of 2 ›, beside the camera. Nothing for a single order.
struct IslandPager: View {
    let state: DeliveryActivityAttributes.ContentState
    let activityID: String

    var body: some View {
        if !state.position.isEmpty {
            // 30 pt circles: at 34 the island's 160 pt cap cut the van off and
            // the camera's edge bit into ‹ (2026-12-17).
            HStack(spacing: 4) {
                FlipButton(activityID: activityID, step: -1, shown: state.hasPrevious, size: 30, filled: true)
                Text(state.position)
                    .font(.caption.weight(.medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    // One line: "2 of 2" broke in two in the island (2026-10-17).
                    .lineLimit(1)
                    .fixedSize()
                    .accessibilityLabel("Order \(state.position)")
                FlipButton(activityID: activityID, step: 1, shown: state.hasNext, size: 30, filled: true)
            }
            .padding(.trailing, 2)
        }
    }
}

/// The expanded island under the camera: the status as a small tinted pill,
/// the arrival time as the headline ("By 2:30 PM"; the status itself when
/// the carrier gave no time), brand and item on one line with the brand
/// never cut, the order's photo on the right, and the van on its line.
struct IslandTimeFirst: View {
    let order: DeliveryOrder?
    let activityID: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    if let pill = order?.islandPill(street: DeliveryStreet.read()) {
                        Text(pill)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(tint)
                            .lineLimit(1)
                            .padding(.horizontal, 7).padding(.vertical, 1)
                            .background(Capsule().fill(tint.opacity(0.2)))
                    }
                    Text(headline)
                        .font(.system(size: 24, weight: .medium).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 4) {
                        Text(order?.brand ?? String(localized: "Your orders", comment: "Live Activity title when no order is selected"))
                            .layoutPriority(1)
                        if let item = order?.item, !item.isEmpty {
                            Text(verbatim: "·").accessibilityHidden(true)
                            Text(item)
                        }
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                IslandPhoto(order: order)
            }
            if let order {
                IslandTrack(order: order, activityID: activityID)
            }
        }
        .padding(.horizontal, 6)
    }

    private var tint: Color {
        switch order?.status {
        case "delivered": .green
        case "problem": .orange
        default: .blue
        }
    }

    /// The carrier's time when it gave one, else the step in words.
    private var headline: String {
        order?.islandHeadline ?? ""
    }
}

/// The order's first photo, from the thumbnails the app keeps for its
/// widgets (WidgetSync, App Group): a Live Activity can't fetch a URL. An
/// order the app didn't place (found in email) has none, and the text takes
/// the room: the logo is already beside the camera.
struct IslandPhoto: View {
    let order: DeliveryOrder?
    var size: CGFloat = 52
    /// The Lock Screen list keeps its row shape with no photo: the order's
    /// status mark in the same rounded square. The island shows nothing.
    var fallback = false

    var body: some View {
        if let image = photo {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .background(Color.white)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.25, style: .continuous))
                .accessibilityHidden(true)
        } else if fallback, let order {
            Image(systemName: order.symbol)
                .font(.system(size: size * 0.36, weight: .medium))
                .foregroundStyle(statusTint(order) == .primary ? Color.secondary : statusTint(order))
                .frame(width: size, height: size)
                .background(RoundedRectangle(cornerRadius: size * 0.25, style: .continuous).fill(.white.opacity(0.12)))
                .accessibilityHidden(true)
        }
    }

    private var photo: UIImage? {
        let match = WidgetTimeline.order(forDelivery: order?.link, in: WidgetStore.read())
        return WidgetStore.thumbURL(match?.thumb).flatMap { UIImage(contentsOfFile: $0.path) }
    }
}

/// A line from the left to the house, solid behind the van and faint ahead
/// of it. Delivered fills it green and puts Dismiss where the house was.
struct IslandTrack: View {
    let order: DeliveryOrder
    let activityID: String

    var body: some View {
        let t = order.progress
        let tint: Color = order.status == "delivered" ? .green : order.status == "problem" ? .orange : .blue
        HStack(spacing: 8) {
            GeometryReader { geo in
                let x = max(11, min(geo.size.width - 11, geo.size.width * t))
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.18)).frame(height: 4)
                    Capsule()
                        .fill(LinearGradient(colors: [tint.opacity(0.3), tint], startPoint: .leading, endPoint: .trailing))
                        .frame(width: x, height: 4)
                    Image(systemName: order.status == "delivered" ? "checkmark" : "box.truck.fill")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(tint))
                        .position(x: x, y: geo.size.height / 2)
                }
            }
            .frame(height: 22)
            .accessibilityElement()
            .accessibilityLabel(order.spoken)
            if order.status == DeliveryOrder.delivered {
                Button(intent: DismissDeliveryIntent(activityID: activityID, orderID: order.id)) {
                    Text(String(localized: "Dismiss", comment: "Live Activity button: take a delivered order off the card"))
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 10).frame(height: 22)
                        .background(Capsule().fill(.white.opacity(0.18)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss \(order.title)")
            } else {
                Image(systemName: "house.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
    }
}

#Preview("Lock Screen", as: .content, using: DeliveryActivityAttributes(kind: "deliveries")) {
    DeliveryLiveActivity()
} contentStates: {
    DeliveryActivityAttributes.ContentState(orders: [
        DeliveryOrder(id: "a", brand: "Ripl Efek", item: "Laundry Detergent", status: "out_for_delivery", carrier: "UPS", eta: "By 2:30 PM", link: nil),
        DeliveryOrder(id: "b", brand: "KOBA", item: "Keep It Together Headband", status: "nearby", carrier: "USPS", eta: "2 stops away", link: nil),
    ], index: 0)
}
