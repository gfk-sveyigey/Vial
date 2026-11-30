import SwiftUI
import UIKit
import Observation
import MediaPlayer
import Combine

@main
struct VialApp: App {
    var body: some Scene {
        WindowGroup {
            VialNavigationView()
                .tint(Color.accentColor)
        }
    }
}

private enum VialTab: String, CaseIterable, Hashable, Identifiable {
    case home
    case discover
    case radio
    case library
    case search

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: "主页"
        case .discover: "新发现"
        case .radio: "广播"
        case .library: "资料库"
        case .search: "搜索"
        }
    }

    var symbol: String {
        switch self {
        case .home: "house"
        case .discover: "square.grid.2x2"
        case .radio: "dot.radiowaves.left.and.right"
        case .library: "music.note.square.stack"
        case .search: "magnifyingglass"
        }
    }

    var visibilityKey: String? {
        switch self {
        case .home: "navigation_visible_home"
        case .discover: "navigation_visible_discover"
        case .radio: "navigation_visible_radio"
        case .library: "navigation_visible_library"
        case .search: nil
        }
    }
}

@MainActor
@Observable
private final class VialNavigationPreferences {
    private(set) var tabBarCanMinimize: Bool
    private(set) var visibleTabs: [VialTab]
    private(set) var searchIsIndependent: Bool

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var defaultsObserver: UserDefaultsKeyObserver?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        Self.migrateLegacyKeys(defaults: defaults)
        tabBarCanMinimize = Self.bool("navigation_tabBarCanMinimize", fallback: true, defaults: defaults)
        visibleTabs = Self.readVisibleTabs(defaults: defaults)
        searchIsIndependent = Self.bool("navigation_searchIsIndependent", fallback: false, defaults: defaults)
        defaultsObserver = nil
        defaultsObserver = UserDefaultsKeyObserver(defaults: defaults, keys: Self.observedKeys) { [weak self] in
            Task { @MainActor [weak self] in
                self?.refreshIfNeeded()
            }
        }
    }

    // Settings.app changes these defaults out of process; reconcile on activation without publishing unchanged values.
    func refreshIfNeeded() {
        let newTabBarCanMinimize = Self.bool("navigation_tabBarCanMinimize", fallback: true, defaults: defaults)
        let newVisibleTabs = Self.readVisibleTabs(defaults: defaults)
        let newSearchIsIndependent = Self.bool("navigation_searchIsIndependent", fallback: false, defaults: defaults)

        if tabBarCanMinimize != newTabBarCanMinimize {
            tabBarCanMinimize = newTabBarCanMinimize
        }
        if visibleTabs != newVisibleTabs {
            visibleTabs = newVisibleTabs
        }
        if searchIsIndependent != newSearchIsIndependent {
            searchIsIndependent = newSearchIsIndependent
        }
    }

    private static let observedKeys = [
        "navigation_tabBarCanMinimize",
        "navigation_visible_home",
        "navigation_visible_discover",
        "navigation_visible_radio",
        "navigation_visible_library",
        "navigation_searchIsIndependent"
    ]

    private static let legacyKeyMappings = [
        "navigation.tabBarCanMinimize": "navigation_tabBarCanMinimize",
        "navigation.visible.home": "navigation_visible_home",
        "navigation.visible.discover": "navigation_visible_discover",
        "navigation.visible.radio": "navigation_visible_radio",
        "navigation.visible.library": "navigation_visible_library",
        "navigation.searchIsIndependent": "navigation_searchIsIndependent"
    ]

    private static func migrateLegacyKeys(defaults: UserDefaults) {
        let domainName = Bundle.main.bundleIdentifier ?? "com.aholic.vial"
        let storedValues = defaults.persistentDomain(forName: domainName) ?? [:]
        for (oldKey, newKey) in legacyKeyMappings {
            if let value = storedValues[oldKey], storedValues[newKey] == nil {
                defaults.set(value, forKey: newKey)
            }
            defaults.removeObject(forKey: oldKey)
        }
    }

    private static func readVisibleTabs(defaults: UserDefaults) -> [VialTab] {
        VialTab.allCases.filter { tab in
            guard let key = tab.visibilityKey else { return true }
            return bool(key, fallback: true, defaults: defaults)
        }
    }

    private static func bool(_ key: String, fallback: Bool, defaults: UserDefaults) -> Bool {
        defaults.object(forKey: key) as? Bool ?? fallback
    }
}

private final class UserDefaultsKeyObserver: NSObject, @unchecked Sendable {
    private let defaults: UserDefaults
    private let keys: [String]
    private let onChange: @Sendable () -> Void

    init(defaults: UserDefaults, keys: [String], onChange: @escaping @Sendable () -> Void) {
        self.defaults = defaults
        self.keys = keys
        self.onChange = onChange
        super.init()
        keys.forEach { defaults.addObserver(self, forKeyPath: $0, options: [.new], context: nil) }
    }

    deinit {
        keys.forEach { defaults.removeObserver(self, forKeyPath: $0) }
    }

    override func observeValue(
        forKeyPath keyPath: String?,
        of object: Any?,
        change: [NSKeyValueChangeKey: Any]?,
        context: UnsafeMutableRawPointer?
    ) {
        guard let keyPath, keys.contains(keyPath) else {
            super.observeValue(forKeyPath: keyPath, of: object, change: change, context: context)
            return
        }
        onChange()
    }
}

struct VialNavigationView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var preferences: VialNavigationPreferences
    @State private var selection: VialTab

    init() {
        let preferences = VialNavigationPreferences()
        _preferences = State(initialValue: preferences)
        _selection = State(initialValue: preferences.visibleTabs.first ?? .search)
    }

    var body: some View {
        VialNavigationShell(preferences: preferences, selection: $selection)
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active else { return }
                preferences.refreshIfNeeded()
            }
    }
}

private struct VialNavigationShell: View {
    let preferences: VialNavigationPreferences
    @Binding var selection: VialTab

    var body: some View {
        VialTabsView(preferences: preferences, selection: $selection)
            .tabBarMinimizeBehavior(preferences.tabBarCanMinimize ? .onScrollDown : .never)
    }
}

private struct VialTabsView: View {
    let preferences: VialNavigationPreferences
    @Binding var selection: VialTab
    @State private var playerSource: UIView?
    private var miniArtwork = MiniPlayerArtworkSettings()

    init(preferences: VialNavigationPreferences, selection: Binding<VialTab>) {
        self.preferences = preferences
        self._selection = selection
    }

    var body: some View {
        TabView(selection: $selection) {
            ForEach(preferences.visibleTabs.filter { $0 != .search }) { tab in
                Tab(tab.title, systemImage: tab.symbol, value: tab) {
                    NavigationStack { VialRootPage(tab: tab) }
                }
            }
            if preferences.searchIsIndependent {
                Tab("搜索", systemImage: "magnifyingglass", value: VialTab.search, role: .search) {
                    NavigationStack { VialRootPage(tab: .search) }
                }
            } else {
                Tab("搜索", systemImage: "magnifyingglass", value: VialTab.search) {
                    NavigationStack { VialRootPage(tab: .search) }
                }
            }
        }
        .tabViewBottomAccessory {
            HStack(spacing: 8) {
                Button {
                    openPlayer()
                } label: {
                    HStack(alignment: .center, spacing: 0) {
                        PlayerArtworkPlaceholder(side: CGFloat(miniArtwork.side))
                        .accessibilityHidden(true)
                        .padding(.leading, CGFloat(miniArtwork.leading))
                        .padding(.trailing, CGFloat(miniArtwork.trailing))
                        Text("未在播放")
                            .font(.system(size: 14, weight: .medium))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .accessibilityHint("打开全屏播放器")

                Button("播放", systemImage: "play.fill") {}
                    .frame(minWidth: 44, minHeight: 44)
                    .disabled(true)
                Button("下一首", systemImage: "forward.fill") {}
                    .frame(minWidth: 44, minHeight: 44)
                    .disabled(true)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            .padding(.trailing, 12)
            .background {
                PlayerSourceMarker { playerSource = $0 }
            }
        }
        .onChange(of: preferences.visibleTabs) { _, tabs in
            if !tabs.contains(selection) { selection = tabs.first ?? .search }
        }
    }

    private func openPlayer() {
        guard let source = playerSource, let window = source.window,
              let presenter = window.rootViewController,
              presenter.presentedViewController == nil, !source.bounds.isEmpty else { return }
        let controller = PlayerPanelController(
            source: source,
            artworkSide: CGFloat(miniArtwork.side),
            artworkLeading: CGFloat(miniArtwork.leading)
        )
        if !UIAccessibility.isReduceMotionEnabled {
            controller.preferredTransition = .zoom { [weak source] _ in source }
        }
        presenter.present(controller, animated: !UIAccessibility.isReduceMotionEnabled)
    }
}

private struct MiniPlayerArtworkSettings: DynamicProperty {
    private static let defaultLeading = 12
    private static let defaultTrailing = 8
    private static let defaultSide = 32

    @AppStorage("debug.miniPlayerArtwork.leading") var leading = MiniPlayerArtworkSettings.defaultLeading
    @AppStorage("debug.miniPlayerArtwork.trailing") var trailing = MiniPlayerArtworkSettings.defaultTrailing
    @AppStorage("debug.miniPlayerArtwork.side") var side = MiniPlayerArtworkSettings.defaultSide

    func reset() {
        leading = Self.defaultLeading
        trailing = Self.defaultTrailing
        side = Self.defaultSide
    }
}

private struct PlayerGrabberSettings: DynamicProperty {
    private static let defaultTopGap = 7
    private static let defaultLength = 60
    private static let defaultThickness = 4
    private static let defaultColor = "#FFFFFF"

    @AppStorage("debug.playerGrabber.topGap") var topGap = PlayerGrabberSettings.defaultTopGap
    @AppStorage("debug.playerGrabber.length") var length = PlayerGrabberSettings.defaultLength
    @AppStorage("debug.playerGrabber.thickness") var thickness = PlayerGrabberSettings.defaultThickness
    @AppStorage("debug.playerGrabber.color") var color = PlayerGrabberSettings.defaultColor
    @AppStorage("debug.playerGrabber.opacity") var opacity = 85

    func reset() {
        topGap = Self.defaultTopGap
        length = Self.defaultLength
        thickness = Self.defaultThickness
        color = Self.defaultColor
        opacity = 85
    }
}

private struct VialPlayerView: View {
    let dismiss: () -> Void
    let artworkHeight: CGFloat
    let updateArtwork: (UIImage?) -> Void
    @State private var item: MPMediaItem?
    @State private var artworkImage: UIImage?
    @Environment(\.displayScale) private var displayScale
    private let clock = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()
    private var grabberSettings = PlayerGrabberSettings()

    init(dismiss: @escaping () -> Void, artworkHeight: CGFloat, updateArtwork: @escaping (UIImage?) -> Void) {
        self.dismiss = dismiss
        self.artworkHeight = artworkHeight
        self.updateArtwork = updateArtwork
    }

    var body: some View {
        GeometryReader { viewport in
            let layout = AppleMusicPlayerLayout(
                size: viewport.size,
                safeArea: viewport.safeAreaInsets
            )
            VStack(spacing: layout.sectionSpacing) {
                Color.clear.frame(height: artworkHeight)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    Text(item?.title ?? "未在播放").font(.title2.bold()).lineLimit(1)
                    if let artist = item?.artist {
                        Text(artist).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .frame(maxWidth: layout.contentWidth, alignment: .leading)
                .padding(.horizontal, layout.horizontalPadding)
            }
            .frame(maxWidth: .infinity)
            .frame(maxHeight: .infinity, alignment: .top)
            .background {
                LinearGradient(
                    stops: (0...24).map { index in
                        let position = Double(index) / 24
                        let gray = (107 - 43 * position * position) / 255
                        return Gradient.Stop(
                            color: Color(red: gray, green: gray, blue: gray),
                            location: CGFloat(position)
                        )
                    },
                    startPoint: .top,
                    endPoint: .bottom
                )
                .overlay {
                    if let artworkImage {
                        GeometryReader { background in
                            Image(uiImage: artworkImage)
                                .resizable()
                                .scaledToFill()
                                .frame(width: background.size.width, height: background.size.height)
                                .clipped()
                                .scaleEffect(1.2)
                                .blur(radius: 55, opaque: true)
                                .overlay {
                                    LinearGradient(colors: [.black.opacity(0.2), .black.opacity(0.65)],
                                                   startPoint: .top, endPoint: .bottom)
                                }
                                .clipped()
                        }
                    }
                }
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .overlay(alignment: .top) { grabber }
        }
            .environment(\.colorScheme, .dark)
            .accessibilityAddTraits(.isModal)
            .onAppear(perform: refresh)
            .onReceive(clock) { _ in refresh() }
    }

    private func refresh() {
        let currentItem = MPMediaLibrary.authorizationStatus() == .authorized
            ? MPMusicPlayerController.systemMusicPlayer.nowPlayingItem
            : nil
        if item?.persistentID != currentItem?.persistentID {
            item = currentItem
            let side = max(1, artworkHeight - 48) * displayScale
            let image = currentItem?.artwork?.image(at: CGSize(width: side, height: side))
            artworkImage = image
            updateArtwork(image)
        }
    }

    private var grabber: some View {
        Button {
            dismiss()
        } label: {
            Capsule()
                .fill(VialHeaderTint.color(grabberSettings.color).opacity(Double(grabberSettings.opacity) / 100))
                .frame(width: CGFloat(grabberSettings.length), height: CGFloat(grabberSettings.thickness))
                .frame(minWidth: 96, minHeight: 44, alignment: .top)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("收起播放器")
        .padding(.top, CGFloat(grabberSettings.topGap))
    }
}

private struct AppleMusicPlayerLayout {
    let size: CGSize
    let safeArea: EdgeInsets

    var availableHeight: CGFloat {
        max(1, size.height - safeArea.top - safeArea.bottom)
    }

    var isCompact: Bool {
        availableHeight < 660 || size.width < 375
    }

    var horizontalPadding: CGFloat {
        min(32, max(24, size.width * 0.06))
    }

    var contentWidth: CGFloat {
        min(440, max(0, size.width - horizontalPadding * 2))
    }

    var sectionSpacing: CGFloat { isCompact ? 12.0 : 24.0 }
    var artworkSide: CGFloat {
        // Keep the established artwork size while the control area is empty.
        let reservedHeight: CGFloat = isCompact ? 368 : 464
        let availableWidth = max(0, size.width - horizontalPadding * 2)
        let remainingHeight = availableHeight - reservedHeight
        let candidate = min(availableWidth, remainingHeight)
        return max(1, candidate)
    }
}

private struct PlayerArtworkPlaceholder: View {
    let side: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: side * 7 / 32)
            .fill(Color(uiColor: .systemGray4))
            .overlay {
                Image(systemName: "music.note")
                    .font(.system(size: max(1, side * 15 / 32), weight: .medium))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .frame(width: side, height: side)
    }
}

private struct VialRootPage: View {
    let tab: VialTab

    @State private var isShowingDebugSheet = false
    @State private var searchQuery = ""

    var body: some View {
        VialHeaderScrollView(title: tab.title, showDebug: { isShowingDebugSheet = true }) {
            pageContent
                .padding(.horizontal, 20)
                .padding(.bottom, 32)
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $isShowingDebugSheet) {
            NavigationStack {
                VialDebugSettingsView()
                    .navigationTitle("调试功能")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { isShowingDebugSheet = false }
                        }
                    }
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
    }

    @ViewBuilder
    private var pageContent: some View {
        switch tab {
        case .home, .discover, .radio, .library:
            EmptyView()
        case .search:
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("搜索内容或频道", text: $searchQuery)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            .padding(14)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
        }
    }
}

private struct PlayerSourceMarker: UIViewRepresentable {
    let resolve: (UIView) -> Void

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        Task { @MainActor in resolve(view) }
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {}
}

private final class PlayerPanelController: UIViewController, UIGestureRecognizerDelegate {
    private weak var source: UIView?
    private let artworkSide: CGFloat
    private let artworkLeading: CGFloat
    private let panel = UIView()
    private let artwork = UIView()
    private let symbol = UIImageView(image: UIImage(systemName: "music.note"))
    private var content: UIHostingController<VialPlayerView>?
    private var animator: UIViewPropertyAnimator?
    private var opened = false
    private var closing = false
    private var isDragging = false
    private var lastLayoutSize: CGSize = .zero
    private var lastSafeAreaInsets: UIEdgeInsets = .zero

    init(source: UIView, artworkSide: CGFloat, artworkLeading: CGFloat) {
        self.source = source
        self.artworkSide = artworkSide
        self.artworkLeading = artworkLeading
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        overrideUserInterfaceStyle = .dark
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.accessibilityViewIsModal = true
        panel.backgroundColor = UIColor(white: 0.25, alpha: 1)
        panel.clipsToBounds = true
        view.addSubview(panel)

        artwork.clipsToBounds = true
        symbol.tintColor = .secondaryLabel
        symbol.contentMode = .scaleAspectFit
        artwork.addSubview(symbol)
        artwork.isAccessibilityElement = true
        artwork.accessibilityLabel = "歌曲封面"

        let pan = UIPanGestureRecognizer(target: self, action: #selector(drag(_:)))
        pan.delegate = self
        panel.addGestureRecognizer(pan)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        guard !opened else { return }
        opened = true
        let host = UIHostingController(rootView: playerContent)
        host.view.backgroundColor = .clear
        host.view.alpha = 0
        addChild(host)
        panel.addSubview(host.view)
        host.didMove(toParent: self)
        content = host
        panel.addSubview(artwork)
        layoutPanel(expanded: true)
        lastLayoutSize = view.bounds.size
        lastSafeAreaInsets = view.safeAreaInsets
    }


    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard opened, animator == nil, !closing, !isDragging,
              lastLayoutSize != view.bounds.size || lastSafeAreaInsets != view.safeAreaInsets else { return }
        lastLayoutSize = view.bounds.size
        lastSafeAreaInsets = view.safeAreaInsets
        content?.rootView = playerContent
        layoutPanel(expanded: true)
    }

    private var expandedArtworkSide: CGFloat {
        AppleMusicPlayerLayout(
            size: view.bounds.size,
            safeArea: EdgeInsets(
                top: view.safeAreaInsets.top,
                leading: view.safeAreaInsets.left,
                bottom: view.safeAreaInsets.bottom,
                trailing: view.safeAreaInsets.right
            )
        ).artworkSide
    }

    private var playerContent: VialPlayerView {
        VialPlayerView(
            dismiss: { [weak self] in self?.closePlayer() },
            artworkHeight: expandedArtworkSide + 48,
            updateArtwork: { [weak self] artwork in self?.setArtwork(artwork) }
        )
    }

    private func setArtwork(_ image: UIImage?) {
        symbol.image = image ?? UIImage(systemName: "music.note")
        symbol.contentMode = image == nil ? .scaleAspectFit : .scaleAspectFill
        layoutArtworkImage(side: artwork.bounds.width)
    }

    private func layoutArtworkImage(side: CGFloat) {
        let imageSide = symbol.image?.isSymbolImage == false ? side : side * 15 / 32
        let inset = (side - imageSide) / 2
        symbol.frame = CGRect(x: inset, y: inset, width: imageSide, height: imageSide)
    }

    private func layoutPanel(expanded: Bool) {
        let sourceFrame = source.map { view.convert($0.bounds, from: $0) } ?? view.bounds
        panel.transform = .identity
        panel.frame = expanded ? view.bounds : sourceFrame
        panel.layer.cornerRadius = expanded ? 0 : sourceFrame.height / 2

        let fullBounds = view.bounds
        content?.view.frame = fullBounds
        content?.view.alpha = expanded ? 1 : 0

        let side = expanded ? expandedArtworkSide : artworkSide
        let x = expanded ? (panel.bounds.width - side) / 2 : artworkLeading
        let y = expanded ? view.safeAreaInsets.top + 48 : (panel.bounds.height - side) / 2
        artwork.frame = CGRect(x: x, y: y, width: side, height: side)
        artwork.layer.cornerRadius = side * 7 / 32
        layoutArtworkImage(side: side)
    }

    private func animate(_ changes: @escaping () -> Void, completion: (() -> Void)? = nil) {
        if UIAccessibility.isReduceMotionEnabled {
            changes()
            completion?()
            return
        }
        let animation = UIViewPropertyAnimator(duration: 0.35, dampingRatio: 0.87, animations: changes)
        animation.addCompletion { [weak self] _ in
            self?.animator = nil
            completion?()
        }
        animator = animation
        animation.startAnimation()
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard animator == nil, !closing, let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
        let velocity = pan.velocity(in: view)
        return velocity.y > abs(velocity.x) && pan.location(in: panel).y < artwork.frame.maxY
    }

    @objc private func drag(_ pan: UIPanGestureRecognizer) {
        let offset = max(0, pan.translation(in: view).y)
        switch pan.state {
        case .began:
            isDragging = true
        case .changed:
            panel.transform = CGAffineTransform(translationX: 0, y: offset)
        case .ended:
            isDragging = false
            let projected = offset + max(0, pan.velocity(in: view).y) * 0.2
            if projected > view.bounds.height * 0.4 {
                closePlayer()
            } else {
                bounceBack()
            }
        case .cancelled, .failed:
            isDragging = false
            bounceBack()
        default:
            break
        }
    }

    private func bounceBack() {
        animate({ self.panel.transform = .identity })
    }

    private func closePlayer() {
        guard animator == nil, !closing else { return }
        closing = true
        dismiss(animated: !UIAccessibility.isReduceMotionEnabled)
    }

    override func accessibilityPerformEscape() -> Bool {
        closePlayer()
        return true
    }
}

private struct VialDebugSettingsView: View {
    @State private var libraryAuthorization = MPMediaLibrary.authorizationStatus()
    private var miniArtwork = MiniPlayerArtworkSettings()
    private var grabberSettings = PlayerGrabberSettings()
    @ObservedObject private var layout = VialHeaderSettings.shared
    @AppStorage("debug.header.lightTint") private var lightTint = "#FFFFFF"
    @AppStorage("debug.header.darkTint") private var darkTint = "#000000"

    var body: some View {
        Form {
            Section {
                Button {
                    guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                    UIApplication.shared.open(url)
                } label: {
                    Label("系统设置", systemImage: "gearshape")
                }
            }

            if libraryAuthorization == .notDetermined {
                Section {
                    Button("授权访问媒体资料库") {
                        MPMediaLibrary.requestAuthorization { status in
                            Task { @MainActor in libraryAuthorization = status }
                        }
                    }
                }
            }

            Section {
                DisclosureGroup("迷你播放器封面") {
                    Stepper("左边距 \(miniArtwork.leading) pt", value: miniArtwork.$leading, in: 0...32)
                    Stepper("右边距 \(miniArtwork.trailing) pt", value: miniArtwork.$trailing, in: 0...32)
                    Stepper("封面边长 \(miniArtwork.side) pt", value: miniArtwork.$side, in: 16...44)
                    Button("恢复默认值", systemImage: "arrow.counterclockwise") {
                        miniArtwork.reset()
                    }
                }
            }

            Section {
                DisclosureGroup("播放器白条") {
                    Stepper("距顶部安全区 \(grabberSettings.topGap) pt", value: grabberSettings.$topGap, in: 0...80)
                    Stepper("横向长度 \(grabberSettings.length) pt", value: grabberSettings.$length, in: 12...160)
                    Stepper("厚度 \(grabberSettings.thickness) pt", value: grabberSettings.$thickness, in: 1...16)
                    ColorPicker("颜色", selection: VialHeaderTint.binding(grabberSettings.$color), supportsOpacity: false)
                    Stepper("不透明度 \(grabberSettings.opacity)%", value: grabberSettings.$opacity, in: 0...100)
                    Button("恢复默认值", systemImage: "arrow.counterclockwise") {
                        grabberSettings.reset()
                    }
                }
            }

            Section {
                DisclosureGroup("导航栏 Header") {
                    ForEach(VialHeaderSettings.Metric.allCases, id: \.rawValue) { metric in
                        control(for: metric)
                    }
                    ColorPicker("浅色毛玻璃色调", selection: VialHeaderTint.binding($lightTint), supportsOpacity: false)
                    ColorPicker("深色毛玻璃色调", selection: VialHeaderTint.binding($darkTint), supportsOpacity: false)
                    Button("恢复默认值", systemImage: "arrow.counterclockwise") {
                        layout.reset()
                        lightTint = "#FFFFFF"
                        darkTint = "#000000"
                    }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            libraryAuthorization = MPMediaLibrary.authorizationStatus()
        }
    }

    @ViewBuilder
    private func control(for metric: VialHeaderSettings.Metric) -> some View {
        let value = Binding(get: { layout[metric] }, set: { layout[metric] = $0 })
        switch metric {
        case .mediaSnapConflict:
            Picker(metric.label, selection: value) {
                Text("根据滚动方向").tag(0)
                Text("根据距离").tag(1)
            }
        case .mediaContentOpacityCurve, .mediaContentBlurCurve, .mediaSnapCurve, .mediaEdgeHeightCurve, .mediaEdgeCurve:
            Picker(metric.label, selection: value) {
                Text("线性").tag(0)
                Text("缓入缓出").tag(1)
                Text("缓入").tag(2)
                Text("缓出").tag(3)
                Text("平滑阶梯").tag(4)
            }
        default:
            Stepper(value: value, in: metric.range) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(metric.label)
                    metricValue(metric)
                        .font(.footnote)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func metricValue(_ metric: VialHeaderSettings.Metric) -> Text {
        switch metric {
        case .mediaGlassBorderWidth:
            Text("\(layout.mediaGlassBorderWidth, format: .number.precision(.fractionLength(2))) pt")
        case .mediaSnapDuration:
            Text("\(layout[metric]) ms")
        case .mediaGlassStrength, .mediaGlassTint, .mediaGlassBorderOpacity, .mediaSnapThreshold,
             .mediaSnapCollapsedThreshold, .mediaEdgeTopStrength, .mediaEdgeTopMaxStrength,
             .mediaEdgeBottomStrength, .mediaEdgeTint:
            Text(Double(layout[metric]) / 100, format: .percent)
        default:
            Text("\(layout[metric]) pt")
        }
    }
}
