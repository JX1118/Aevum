import SwiftUI
import UIKit

enum AppTab: Int, CaseIterable {
    case courses, add, settings

    var title: String {
        switch self {
        case .courses: "课&程"
        case .settings: "设置"
        case .add: "添加"
        }
    }
}

struct AnimatedTabBar<Courses: View, Settings: View>: UIViewControllerRepresentable {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var selection: AppTab
    let sheetTouches: ScheduleSheetTouches
    let adding: Bool
    let hidesTabBar: Bool
    let onAdd: () -> Void
    let onExam: () -> Void
    let courses: Courses
    let settings: Settings

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> UITabBarController {
        let controller = UITabBarController()
        controller.overrideUserInterfaceStyle = colorScheme == .dark ? .dark : .light
        let children = [UIHostingController(rootView: courses), UIViewController(), UIHostingController(rootView: settings)]
        for (child, tab) in zip(children, AppTab.allCases) {
            let image = tab == .add
                ? TabArtwork.addIcon(dark: colorScheme == .dark)
                : TabArtwork.image(for: tab, progress: 1)
            let item = UITabBarItem(title: nil, image: image, tag: tab.rawValue)
            item.accessibilityLabel = tab.title
            child.tabBarItem = item
        }
        controller.viewControllers = children
        controller.tabBar.tintColor = .label
        controller.delegate = context.coordinator
        controller.selectedIndex = selection.rawValue
        controller.setTabBarHidden(hidesTabBar, animated: false)
        context.coordinator.connectAddButton(in: controller)
        return controller
    }

    func updateUIViewController(_ controller: UITabBarController, context: Context) {
        if context.coordinator.parent.colorScheme != colorScheme || context.coordinator.parent.adding != adding {
            controller.overrideUserInterfaceStyle = colorScheme == .dark ? .dark : .light
            controller.viewControllers?[AppTab.add.rawValue].tabBarItem.image = adding ? TabArtwork.empty : TabArtwork.addIcon(dark: colorScheme == .dark)
        }
        context.coordinator.parent = self
        (controller.viewControllers?[AppTab.courses.rawValue] as? UIHostingController<Courses>)?.rootView = courses
        (controller.viewControllers?[AppTab.settings.rawValue] as? UIHostingController<Settings>)?.rootView = settings
        if controller.selectedIndex != selection.rawValue {
            controller.selectedIndex = selection.rawValue
        }
        if controller.isTabBarHidden != hidesTabBar {
            controller.setTabBarHidden(hidesTabBar, animated: !reduceMotion)
        }
    }

    static func dismantleUIViewController(_ controller: UITabBarController, coordinator: Coordinator) {
        coordinator.stop()
        controller.delegate = nil
    }

    final class Coordinator: NSObject, UITabBarControllerDelegate, UIGestureRecognizerDelegate {
        var parent: AnimatedTabBar
        private struct Playback {
            let item: UITabBarItem
            let start: CFTimeInterval
            var frame = -1
        }
        private var animations: [AppTab: Playback] = [:]
        private var displayLink: CADisplayLink?
        private var longPress: UILongPressGestureRecognizer?
        @objc private func examShortcut(_ sender: UILongPressGestureRecognizer) {
            if sender.state == .began { parent.onExam() }
        }
        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard gesture === longPress, let window = gesture.view?.window,
                  let center = parent.sheetTouches.addCenter() else { return false }
            let point = gesture.location(in: window)
            return abs(point.x - center.x) <= 32 && abs(point.y - center.y) <= 28
        }
        init(_ parent: AnimatedTabBar) { self.parent = parent }

        func tabBarController(_ tabBarController: UITabBarController, shouldSelect viewController: UIViewController) -> Bool {
            guard viewController.tabBarItem.tag == AppTab.add.rawValue else { return true }
            parent.onAdd()
            // Add presents over the live page. It never becomes a selected tab.
            return false
        }

        func connectAddButton(in controller: UITabBarController) {
            guard let item = controller.viewControllers?[AppTab.add.rawValue].tabBarItem else { return }
            let hold = UILongPressGestureRecognizer(target: self, action: #selector(examShortcut(_:)))
            hold.minimumPressDuration = 0.45
            hold.delegate = self
            controller.tabBar.addGestureRecognizer(hold)
            longPress = hold
            item.accessibilityHint = "点按添加日程，长按添加考试"
            parent.sheetTouches.setTabBar(controller, item: item) { [weak self] in self?.parent.onAdd() }
        }

        func tabBarController(_ tabBarController: UITabBarController, didSelect viewController: UIViewController) {
            guard let tab = AppTab(rawValue: viewController.tabBarItem.tag), tab != .add else { return }
            parent.selection = tab
            if !UIAccessibility.isReduceMotionEnabled { play(tab, on: viewController.tabBarItem) }
        }

        private func play(_ tab: AppTab, on item: UITabBarItem) {
            guard animations[tab] == nil else { return }
            animations[tab] = Playback(item: item, start: CACurrentMediaTime())
            if displayLink == nil {
                let link = CADisplayLink(target: self, selector: #selector(advance(_:)))
                link.add(to: .main, forMode: .common)
                displayLink = link
            }
        }

        @objc private func advance(_ link: CADisplayLink) {
            for (tab, playback) in animations {
                let duration: Double = tab == .settings ? 0.36 : 0.32
                let count = Int((duration * 120).rounded())
                let progress = UIAccessibility.isReduceMotionEnabled ? 1 : min(1, max(0, (link.targetTimestamp - playback.start) / duration))
                let frame = Int(progress * Double(count))
                guard frame != playback.frame else { continue }
                let image = TabArtwork.frame(for: tab, index: frame, count: count)
                playback.item.image = image
                playback.item.selectedImage = image
                if frame == count { animations[tab] = nil }
                else { animations[tab]?.frame = frame }
            }
            if animations.isEmpty {
                link.invalidate()
                displayLink = nil
            }
        }

        func stop() {
            displayLink?.invalidate()
            displayLink = nil
            animations.removeAll()
            if let longPress { longPress.view?.removeGestureRecognizer(longPress) }
            parent.sheetTouches.disconnect()
        }
    }
}

@MainActor
final class ScheduleSheetTouches: NSObject, UIGestureRecognizerDelegate {
    private enum Phase { case idle, opening, openingSettled, closing, dismissed }

    private var phase = Phase.idle
    private var acceptsCoveredTargets = false
    private var closingButtonFrame = CGRect.null
    private weak var tabs: UITabBarController?
    private weak var addItem: UITabBarItem?
    private var add: (() -> Void)?
    private weak var sheetView: UIView?
    private let targets = NSHashTable<ScheduleSheetTapTarget.Anchor>.weakObjects()
    private var trackingTap: (() -> Void)?
    private var queuedTap: (() -> Void)?
    private var openingClose: (() -> Void)?
    private var closeRequestedWhileOpening = false
    private var replay: Task<Void, Never>?
    private lazy var dismissalTouchView = DismissalTouchView(touches: self)
    private lazy var tap: UITapGestureRecognizer = {
        let gesture = UITapGestureRecognizer(target: self, action: #selector(tapped))
        gesture.delegate = self
        gesture.cancelsTouchesInView = false
        gesture.delaysTouchesBegan = false
        gesture.delaysTouchesEnded = false
        return gesture
    }()

    func setTabBar(_ controller: UITabBarController, item: UITabBarItem, add: @escaping () -> Void) {
        tabs = controller
        addItem = item
        self.add = add
    }

    func addCenter() -> CGPoint? {
        guard let tabs, let item = addItem, let window = tabs.tabBar.window else { return nil }
        let frame = addTabFrame(in: tabs.tabBar, item: item, window: window)
        return CGPoint(x: frame.midX, y: frame.midY)
    }

    func register(_ anchor: ScheduleSheetTapTarget.Anchor) { targets.add(anchor) }

    func presented(_ view: UIView) {
        sheetView = view
    }

    func beginPresentation(onClose: @escaping () -> Void) {
        guard phase != .opening, let window = sheetView?.window ?? tabs?.viewIfLoaded?.window else { return }
        finishDismissal(replayTap: false)
        phase = .opening
        openingClose = onClose
        observeTaps(in: window)
        dismissalTouchView.frame = window.bounds
        window.addSubview(dismissalTouchView)
    }

    func finishPresentation() {
        guard phase == .opening else { return }
        if trackingTap != nil, !closeRequestedWhileOpening {
            phase = .openingSettled
            return
        }
        let close = closeRequestedWhileOpening ? openingClose : nil
        finishDismissal(replayTap: false)
        if let close { Task { @MainActor in close() } }
    }

    private func observeTaps(in window: UIWindow) {
        guard tap.view !== window else { return }
        tap.view?.removeGestureRecognizer(tap)
        window.addGestureRecognizer(tap)
    }

    func beginDismissal(acceptsCoveredTargets: Bool = false) {
        guard phase != .closing,
              let window = sheetView?.window ?? tabs?.viewIfLoaded?.window else { return }
        finishDismissal(replayTap: false)
        phase = .closing
        self.acceptsCoveredTargets = acceptsCoveredTargets
        closingButtonFrame = .null
        observeTaps(in: window)
        if acceptsCoveredTargets {
            if let close = targets.allObjects.first(where: { $0.isCloseButton && $0.window === window }) {
                closingButtonFrame = close.convert(close.bounds, to: window).insetBy(dx: -4, dy: -4)
            }
            dismissalTouchView.frame = window.bounds
            window.addSubview(dismissalTouchView)
        }
    }

    func finishDismissal(replayTap: Bool) {
        openingClose = nil
        closeRequestedWhileOpening = false
        phase = replayTap && phase == .closing ? .dismissed : .idle
        let action = queuedTap
        queuedTap = nil
        if phase == .idle || trackingTap == nil { removeTouchSurface() }
        if phase == .dismissed, let action { performAfterDismissal(action) }
        else if phase == .idle {
            trackingTap = nil
            replay?.cancel()
            replay = nil
        }
    }

    func disconnect() {
        finishDismissal(replayTap: false)
        tap.view?.removeGestureRecognizer(tap)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if phase == .openingSettled { finishDismissal(replayTap: false) }
        trackingTap = nil
        guard let window = tap.view as? UIWindow else { return false }
        let point = touch.location(in: window)
        if phase == .opening {
            guard isOpeningCloseTarget(at: point, in: window) else { return false }
            trackingTap = { [weak self] in self?.closeRequestedWhileOpening = true }
            return true
        }
        guard phase == .closing else { return false }
        if let workspace = tabs?.viewIfLoaded, touch.view?.isDescendant(of: workspace) == true { return false }

        let covered = sheetFrame(in: window)?.contains(point) == true

        if !covered || acceptsCoveredTargets { trackingTap = action(at: point, in: window) }
        return trackingTap != nil
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }

    @objc private func tapped() {
        guard let action = trackingTap else { return }
        trackingTap = nil
        if phase == .opening { action() }
        else if phase == .openingSettled {
            let close = openingClose
            finishDismissal(replayTap: false)
            close?()
        }
        else if phase == .closing { queuedTap = action }
        else if phase == .dismissed {
            removeTouchSurface()
            performAfterDismissal(action)
        }
    }

    private func removeTouchSurface() {
        dismissalTouchView.removeFromSuperview()
    }

    private func sheetFrame(in window: UIWindow) -> CGRect? {
        guard let view = sheetView, view.window === window else { return nil }
        let layer = view.layer.presentation() ?? view.layer
        return layer.convert(layer.bounds, to: window.layer.presentation() ?? window.layer)
    }

    private func isOpeningCloseTarget(at point: CGPoint, in window: UIWindow) -> Bool {
        if targets.allObjects.contains(where: { $0.isCloseButton && $0.contains(point, in: window) }) { return true }
        guard let frame = sheetFrame(in: window), !frame.isEmpty else { return false }
        return point.y < frame.minY
    }

    private func action(at point: CGPoint, in window: UIWindow) -> (() -> Void)? {
        guard !closingButtonFrame.contains(point) else { return nil }
        if let tabs, !tabs.isTabBarHidden, let item = addItem, tabs.tabBar.window === window,
           addTabFrame(in: tabs.tabBar, item: item, window: window).contains(point) { return add }
        return targets.allObjects.first { !$0.isCloseButton && $0.contains(point, in: window) }?.action
    }

    private final class DismissalTouchView: UIView {
        weak var touches: ScheduleSheetTouches?

        init(touches: ScheduleSheetTouches) {
            self.touches = touches
            super.init(frame: .zero)
            autoresizingMask = [.flexibleWidth, .flexibleHeight]
            accessibilityElementsHidden = true
        }

        required init?(coder: NSCoder) { nil }

        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
            guard let window, let touches else { return false }
            let location = convert(point, to: window)
            if touches.phase == .opening { return touches.isOpeningCloseTarget(at: location, in: window) }
            guard touches.phase == .closing, touches.acceptsCoveredTargets else { return false }
            return touches.action(at: location, in: window) != nil
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            super.touchesCancelled(touches, with: event)
            if self.touches?.phase != .closing { removeFromSuperview() }
        }
    }

    private func performAfterDismissal(_ action: @escaping () -> Void) {
        replay?.cancel()
        replay = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled, phase == .dismissed else { return }
            phase = .idle
            action()
        }
    }

    private func addTabFrame(in bar: UITabBar, item: UITabBarItem, window: UIWindow) -> CGRect {
        let frame = window.convert(item.accessibilityFrame, from: window.screen.coordinateSpace)
        let barFrame = bar.convert(bar.bounds, to: window)
        if !frame.isEmpty, barFrame.contains(CGPoint(x: frame.midX, y: frame.midY)) {
            return frame.intersection(barFrame)
        }
        let width = min(barFrame.width / 3, 76)
        return CGRect(x: barFrame.midX - width / 2, y: barFrame.minY, width: width, height: barFrame.height)
    }
}

struct ScheduleSheetTapTarget: UIViewRepresentable {
    let touches: ScheduleSheetTouches
    var isCloseButton = false
    let action: () -> Void

    func makeUIView(context: Context) -> Anchor {
        let anchor = Anchor()
        anchor.isUserInteractionEnabled = false
        touches.register(anchor)
        return anchor
    }

    func updateUIView(_ anchor: Anchor, context: Context) {
        anchor.isCloseButton = isCloseButton
        anchor.action = action
    }

    final class Anchor: UIView {
        var isCloseButton = false
        var action: () -> Void = {}

        func contains(_ point: CGPoint, in window: UIWindow) -> Bool {
            guard self.window === window, bounds.contains(convert(point, from: window)) else { return false }
            var node: UIView? = self
            while let view = node {
                guard !view.isHidden, view.alpha > 0.01,
                      !view.clipsToBounds || view.bounds.contains(view.convert(point, from: window)) else { return false }
                node = view.superview
            }
            return true
        }
    }
}

struct ScheduleSheetLifecycle: UIViewControllerRepresentable {
    let touches: ScheduleSheetTouches
    let onEarlyClose: () -> Void

    func makeUIViewController(context: Context) -> Observer { Observer() }

    func updateUIViewController(_ observer: Observer, context: Context) {
        observer.touches = touches
        observer.onEarlyClose = onEarlyClose
    }

    final class Observer: UIViewController {
        weak var touches: ScheduleSheetTouches?
        var onEarlyClose: (() -> Void)?
        private weak var presented: UIViewController?

        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            connect()
            if animated, presented?.isBeingPresented == true, let onEarlyClose {
                touches?.beginPresentation(onClose: onEarlyClose)
            }
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            connect()
            touches?.finishPresentation()
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            guard let presented, presented.isBeingDismissed else { return }
            touches?.beginDismissal(acceptsCoveredTargets: true)
            let transition = presented.transitionCoordinator
            transition?.animate(alongsideTransition: nil) { [weak touches] context in
                if context.isCancelled { touches?.finishDismissal(replayTap: false) }
            }
        }

        private func connect() {
            var node = parent
            while let controller = node {
                if let presentation = controller.presentationController, controller.presentingViewController != nil,
                   presentation.presentedViewController === controller, let sheet = presentation.presentedView {
                    presented = controller
                    touches?.presented(sheet)
                    return
                }
                node = controller.parent
            }
        }
    }
}

@MainActor
private enum TabArtwork {
    private static var cachedFrames: [AppTab: [Int: UIImage]] = [:]
    static let empty = UIGraphicsImageRenderer(size: CGSize(width: 26, height: 26)).image { _ in }
    private static let lightAddIcon = image(for: .add, progress: 1)
    private static let darkAddIcon = image(for: .add, progress: 1, tint: .white)
    static func addIcon(dark: Bool) -> UIImage { dark ? darkAddIcon : lightAddIcon }

    static func frame(for tab: AppTab, index: Int, count: Int) -> UIImage {
        if let frame = cachedFrames[tab]?[index] { return frame }
        let frame = image(for: tab, progress: CGFloat(index) / CGFloat(count))
        cachedFrames[tab, default: [:]][index] = frame
        return frame
    }

    static func image(for tab: AppTab, progress: CGFloat, tint: UIColor = .black) -> UIImage {
        let size = CGSize(width: 26, height: 26)
        let art = UIGraphicsImageRenderer(size: size).image { renderer in
            let context = renderer.cgContext
            UIColor.black.setStroke()
            UIColor.black.setFill()
            let center = size.width / 2
            let scale = 1 + 0.08 * sin(progress * .pi)
            context.translateBy(x: center, y: center)
            context.scaleBy(x: scale, y: scale)
            if tab == .courses {
                context.translateBy(x: -center, y: -center)
                drawCalendar(in: context, progress: progress)
                return
            }

            let name = tab == .settings ? "gearshape" : "plus"
            let configuration = UIImage.SymbolConfiguration(pointSize: 22, weight: .semibold)
            guard let symbol = UIImage(systemName: name, withConfiguration: configuration)?
                .withTintColor(tint, renderingMode: .alwaysOriginal) else { return }
            let rotation = tab == .settings ? CGFloat.pi : CGFloat.pi / 2
            let angle = (0.5 - 0.5 * cos(progress * .pi)) * rotation
            context.rotate(by: angle)
            symbol.draw(at: CGPoint(x: -symbol.size.width / 2, y: -symbol.size.height / 2))
        }
        return art.withRenderingMode(tab == .add ? .alwaysOriginal : .alwaysTemplate)
    }

    private static func drawCalendar(in context: CGContext, progress: CGFloat) {
        context.translateBy(x: 2, y: 2)
        context.scaleBy(x: 22 / 16, y: 22 / 16)
        context.setLineWidth(1.25)
        context.setLineCap(.round)
        context.addPath(UIBezierPath(roundedRect: CGRect(x: 1.65, y: 3.1, width: 12.7, height: 11.65),
                                     cornerRadius: 2.05).cgPath)
        context.move(to: CGPoint(x: 1.65, y: 6.15))
        context.addLine(to: CGPoint(x: 14.35, y: 6.15))
        for x in [5.2, 10.8] {
            context.move(to: CGPoint(x: x, y: 1.35))
            context.addLine(to: CGPoint(x: x, y: 4.15))
        }
        context.strokePath()
        for index in 0..<9 {
            let alpha = min(1, max(0, progress * 9 - CGFloat(index)))
            let x = 4.6 + CGFloat(index % 3) * 3.4
            let y = 8.35 + CGFloat(index / 3) * 2.2
            context.setAlpha(alpha * alpha * (3 - 2 * alpha))
            context.fillEllipse(in: CGRect(x: x - 0.68, y: y - 0.68, width: 1.36, height: 1.36))
        }
    }
}

struct SettingsTabBarTransition: UIViewControllerRepresentable {
    let hidden: Bool

    func makeUIViewController(context: Context) -> Observer { Observer(hidden: hidden) }

    func updateUIViewController(_ controller: Observer, context: Context) { controller.hidden = hidden }

    final class Observer: UIViewController {
        var hidden: Bool

        init(hidden: Bool) {
            self.hidden = hidden
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) { nil }

        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            guard animated, !UIAccessibility.isReduceMotionEnabled,
                  let tabs = tabBarController, tabs.selectedIndex == AppTab.settings.rawValue,
                  let navigation = navigationController, let transition = navigation.transitionCoordinator else { return }
            let previous = tabs.isTabBarHidden
            guard previous != hidden else { return }
            let target = hidden
            if transition.isInteractive {
                transition.notifyWhenInteractionChanges { context in
                    if context.isCancelled { tabs.setTabBarHidden(previous, animated: false) }
                }
            }
            transition.animate(alongsideTransition: { _ in
                tabs.setTabBarHidden(target, animated: false)
            }, completion: { context in
                tabs.setTabBarHidden(context.isCancelled ? previous : target, animated: false)
            })
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard let tabs = tabBarController, tabs.selectedIndex == AppTab.settings.rawValue,
                  let parent, let top = navigationController?.topViewController,
                  sequence(first: parent, next: { $0.parent }).contains(where: { $0 === top }),
                  tabs.isTabBarHidden != hidden else { return }
            tabs.setTabBarHidden(hidden, animated: false)
        }
    }
}
