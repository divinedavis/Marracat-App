import UIKit
import os

/// Main-thread stalls once Home is on screen, for the scroll-hitch perf test
/// (PerformanceTests.testHomeFlingAfterLaunch, 2026-10-11). Owner, build 132:
/// a fling down Home ~1.75 s after it appeared froze for ~280 ms. A display
/// link fires every frame; a callback that comes late means the main thread
/// was busy, and the lateness is hitch time, the same measure as Apple's
/// hitch-time ratio (ms of hitch per second).
///
/// Off unless the app is launched with -HITCH_PROBE. The numbers are read by
/// the UI test from a 1-pt accessibility element, "hitchProbe", whose label
/// is worked out only when asked, so the probe adds no work per frame beyond
/// a subtraction. Stalls over 50 ms are also logged (category "launch").
@MainActor
final class HitchProbe: NSObject {
    static let shared = HitchProbe()
    static let enabled = ProcessInfo.processInfo.arguments.contains("-HITCH_PROBE")

    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var since: CFTimeInterval = 0
    private var hitch: CFTimeInterval = 0
    private var longest: CFTimeInterval = 0
    private var interactiveMs = -1
    /// The longest stall since the last tab tap (`tabTapped`), -1 before one.
    private var tabStall: CFTimeInterval = -1
    /// The longest stall since the last pull to refresh began
    /// (`refreshStarted`), -1 before one.
    private var refreshStall: CFTimeInterval = -1
    private var view: ProbeView?

    func start() {
        guard Self.enabled, link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    /// Home is in front of the shopper: count from here.
    func homeShown() {
        guard Self.enabled, since == 0 else { return }
        since = CACurrentMediaTime()
        hitch = 0; longest = 0
        interactiveMs = LaunchTiming.sinceStart()
        attach()
        scheduleAutoRefresh()
    }

    /// `-AUTO_REFRESH <seconds>` (with -HITCH_PROBE): that long after Home
    /// shows, Home's pull to refresh starts as a pull past the threshold
    /// starts it (the refresh control's valueChanged), with no XCUITest
    /// attached. XCUITest's own accessibility snapshots stall the app during
    /// a synthesized drag, and SwiftUI keeps an accessibility tree up to date
    /// only while one is attached, so this measures the refresh as a
    /// shopper's phone runs it. The reading is logged four seconds later.
    private func scheduleAutoRefresh() {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-AUTO_REFRESH"), i + 1 < args.count, let delay = Double(args[i + 1]) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            MainActor.assumeIsolated { HitchProbe.shared.startRefresh() }
        }
    }

    private func startRefresh() {
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        guard let window, let scroll = Self.refreshable(in: window), let control = scroll.refreshControl else {
            LaunchTiming.log.notice("hitch: no pull-to-refresh on screen to start")
            return
        }
        LaunchTiming.log.notice("hitch: starting a pull to refresh at \(LaunchTiming.sinceStart(), privacy: .public) ms")
        scroll.setContentOffset(CGPoint(x: 0, y: -scroll.adjustedContentInset.top - MarkRefresh.heldGap), animated: true)
        control.beginRefreshing()
        control.sendActions(for: .valueChanged)
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            MainActor.assumeIsolated { LaunchTiming.log.notice("hitch: reading \(HitchProbe.shared.summary, privacy: .public)") }
        }
    }

    /// The scroll view on screen that has a refresh control (Home's feed).
    private static func refreshable(in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView, scroll.refreshControl != nil, scroll.window != nil, !scroll.isHidden,
           scroll.convert(scroll.bounds, to: nil).intersects(scroll.window!.bounds) { return scroll }
        for sub in view.subviews where !sub.isHidden {
            if let found = refreshable(in: sub) { return found }
        }
        return nil
    }

    /// A tab was tapped: the stall that follows is how long the app froze on
    /// the way to it (PerformanceTests.testFirstTabSwitchAfterLaunch).
    func tabTapped() {
        guard Self.enabled, since > 0 else { return }
        tabStall = 0
    }

    /// A pull to refresh began: the stalls that follow, while the M travels
    /// and the page is swapped, are what the shopper sees as a frozen M
    /// (PerformanceTests.testPullToRefreshLongestStall).
    func refreshStarted() {
        guard Self.enabled, since > 0 else { return }
        refreshStall = 0
    }

    @objc private func tick(_ link: CADisplayLink) {
        let now = link.timestamp
        defer { last = now }
        if since > 0, view == nil { attach() }
        guard since > 0, last >= since else { return }
        let frame = link.targetTimestamp > now ? link.targetTimestamp - now : link.duration
        let gap = now - last
        guard frame > 0, gap > frame * 1.5 else { return }
        hitch += gap - frame
        longest = max(longest, gap)
        if tabStall >= 0 { tabStall = max(tabStall, gap) }
        if refreshStall >= 0 { refreshStall = max(refreshStall, gap) }
        if gap > 0.05 {
            LaunchTiming.log.notice("hitch: main thread stalled \(Int(gap * 1000), privacy: .public) ms at \(LaunchTiming.sinceStart(), privacy: .public) ms")
        }
    }

    /// "hitch=<ms per s>;stall=<longest ms>;interactive=<ms from process start>;elapsed=<s>;tab=<longest ms since a tab tap, -1 before one>;refresh=<longest ms since a pull to refresh began, -1 before one>"
    var summary: String {
        let elapsed = since > 0 ? CACurrentMediaTime() - since : 0
        let ratio = elapsed > 0 ? hitch * 1000 / elapsed : 0
        return String(format: "hitch=%.2f;stall=%.1f;interactive=%d;elapsed=%.2f;tab=%.1f;refresh=%.1f", ratio, longest * 1000, interactiveMs, elapsed,
                      tabStall < 0 ? -1 : tabStall * 1000, refreshStall < 0 ? -1 : refreshStall * 1000)
    }

    private func attach() {
        guard view == nil, let window = UIApplication.shared.connectedScenes
            .compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first else { return }
        let v = ProbeView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        v.isUserInteractionEnabled = false
        v.isAccessibilityElement = true
        v.accessibilityIdentifier = "hitchProbe"
        window.addSubview(v)
        view = v
    }

    private final class ProbeView: UIView {
        override var accessibilityLabel: String? {
            get { MainActor.assumeIsolated { HitchProbe.shared.summary } }
            set {}
        }
    }
}
