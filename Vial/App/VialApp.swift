import SwiftUI
import UIKit
import Observation
import MediaPlayer
import AVKit
import Combine
#if DEBUG
import Darwin
import ObjectiveC
import OSLog
#endif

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
    let showsPanelGradient: Bool
    @State private var item: MPMediaItem?
    @State private var elapsed = 0.0
    @State private var playing = false
    @State private var seeking = false
    @GestureState private var isScrubbing = false
    @State private var isAdjustingVolume = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var shuffled = false
    @State private var repeatMode: MPMusicRepeatMode = .none
    @State private var libraryAuthorization = MPMediaLibrary.authorizationStatus()
    let updateArtwork: (MPMediaItemArtwork?) -> Void
    private let clock = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()
    private var player: MPMusicPlayerController { .systemMusicPlayer }
    private var duration: Double {
        let value = item?.playbackDuration ?? 0
        return value.isFinite ? max(0, value) : 0
    }
    private var grabberSettings = PlayerGrabberSettings()

    init(dismiss: @escaping () -> Void, artworkHeight: CGFloat, showsPanelGradient: Bool,
         updateArtwork: @escaping (MPMediaItemArtwork?) -> Void) {
        self.dismiss = dismiss
        self.artworkHeight = artworkHeight
        self.showsPanelGradient = showsPanelGradient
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

                VStack(spacing: layout.controlSpacing) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item?.title ?? "未在播放").font(.title2.bold()).lineLimit(1)
                        if let artist = item?.artist {
                            Text(artist).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    progressControls
                    transportControls
                    HStack(spacing: 12) {
                        Image(systemName: "speaker.fill").accessibilityHidden(true)
                        PlayerVolumeControl(isAdjusting: $isAdjustingVolume).frame(height: 32)
                        Image(systemName: "speaker.wave.3.fill").accessibilityHidden(true)
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .brightness(isAdjustingVolume ? 0.14 : 0)
                    .scaleEffect(isAdjustingVolume && !reduceMotion ? 1.04 : 1)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isAdjustingVolume)
                    playbackOptions
                    if libraryAuthorization == .notDetermined {
                        Button("连接系统音乐") {
                            MPMediaLibrary.requestAuthorization { _ in
                                Task { @MainActor in refresh() }
                            }
                        }
                        .font(.footnote)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: layout.contentWidth)
                .padding(.horizontal, layout.horizontalPadding)
                .padding(.bottom, layout.bottomPadding)
            }
            .frame(maxWidth: .infinity)
            .frame(maxHeight: .infinity, alignment: .top)
            .background {
                if showsPanelGradient {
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
                    .ignoresSafeArea()
                }
            }
            .overlay(alignment: .top) { grabber }
        }
            .environment(\.colorScheme, .dark)
            .accessibilityAddTraits(.isModal)
            .onAppear(perform: refresh)
            .onReceive(clock) { _ in refresh() }
    }

    private var progressControls: some View {
        VStack(spacing: 4) {
            GeometryReader { geometry in
                let fraction = duration > 0 ? min(1, max(0, elapsed / duration)) : 0
                let thickness: CGFloat = isScrubbing ? 12 : 6
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.23))
                    Capsule()
                        .fill(isScrubbing ? Color.white : Color.indigo)
                        .frame(width: geometry.size.width * CGFloat(fraction))
                }
                .frame(height: thickness)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .updating($isScrubbing) { _, active, _ in active = duration > 0 }
                        .onChanged { value in
                            guard duration > 0 else { return }
                            seeking = true
                            elapsed = scrubTime(at: value.location.x, width: geometry.size.width)
                        }
                        .onEnded { value in
                            defer { seeking = false }
                            guard duration > 0 else { return }
                            seek(to: scrubTime(at: value.location.x, width: geometry.size.width))
                        }
                )
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: isScrubbing)
            }
            .frame(height: 32)
            .disabled(duration <= 0)
            .onChange(of: isScrubbing) { _, active in
                if !active { seeking = false }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("播放进度")
            .accessibilityValue(duration > 0 ? timeLabel(elapsed) : "不可用")
            .accessibilityAdjustableAction { direction in
                guard duration > 0 else { return }
                switch direction {
                case .increment: seek(to: elapsed + 10)
                case .decrement: seek(to: elapsed - 10)
                @unknown default: break
                }
            }
            HStack {
                Text(duration > 0 ? timeLabel(elapsed) : "—:—")
                Spacer()
                Text(duration > 0 ? "−" + timeLabel(duration - elapsed) : "—:—")
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }

    private func scrubTime(at x: CGFloat, width: CGFloat) -> Double {
        let fraction = Double(min(1, max(0, x / max(1, width))))
        return (layoutDirection == .rightToLeft ? 1 - fraction : fraction) * duration
    }

    private func seek(to time: Double) {
        guard item != nil, duration > 0 else { return }
        elapsed = min(duration, max(0, time))
        player.currentPlaybackTime = elapsed
    }

    private var transportControls: some View {
        HStack(spacing: 16) {
            transportButton("上一首", symbol: "backward.fill") { player.skipToPreviousItem() }
            transportButton(playing ? "暂停" : "播放", symbol: playing ? "pause.fill" : "play.fill", prominent: true) {
                if playing { player.pause() } else { player.play() }
                refresh()
            }
            transportButton("下一首", symbol: "forward.fill") { player.skipToNextItem() }
        }
        .disabled(item == nil)
    }

    private func transportButton(
        _ title: String,
        symbol: String,
        prominent: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: prominent ? 27 : 22, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: prominent ? 72 : 52, height: 52)
                .background(Color.white.opacity(prominent ? 0.16 : 0.07), in: .rect(cornerRadius: 16))
        }
        .buttonStyle(PlayerTransportButtonStyle())
        .accessibilityLabel(title)
    }

    private var playbackOptions: some View {
        HStack {
            Button("随机播放", systemImage: "shuffle") {
                player.shuffleMode = shuffled ? .off : .songs
                refresh()
            }
            .tint(shuffled ? Color.indigo : Color.secondary)
            .accessibilityAddTraits(shuffled ? .isSelected : [])
            .disabled(item == nil)

            Spacer()
            PlayerRoutePicker().frame(width: 44, height: 44)
            Spacer()

            Button("循环播放", systemImage: repeatMode == .one ? "repeat.1" : "repeat") {
                switch repeatMode {
                case .none, .default: player.repeatMode = .all
                case .all: player.repeatMode = .one
                case .one: player.repeatMode = .none
                @unknown default: player.repeatMode = .none
                }
                refresh()
            }
            .tint(repeatMode == .all || repeatMode == .one ? Color.indigo : Color.secondary)
            .accessibilityValue(repeatMode == .one ? "单曲循环" : repeatMode == .all ? "全部循环" : "关闭")
            .disabled(item == nil)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle)
    }

    private func refresh() {
        libraryAuthorization = MPMediaLibrary.authorizationStatus()
        guard libraryAuthorization == .authorized else {
            if item != nil { updateArtwork(nil) }
            item = nil
            elapsed = 0
            playing = false
            shuffled = false
            repeatMode = .none
            return
        }
        let currentItem = player.nowPlayingItem
        if item?.persistentID != currentItem?.persistentID {
            item = currentItem
            updateArtwork(currentItem?.artwork)
        }
        if !seeking {
            let time = player.currentPlaybackTime
            elapsed = time.isFinite ? min(max(0, time), max(0, duration)) : 0
        }
        playing = player.playbackState == .playing
        shuffled = player.shuffleMode == .songs || player.shuffleMode == .albums
        repeatMode = player.repeatMode
    }

    private func timeLabel(_ time: Double) -> String {
        let seconds = Int(max(0, time))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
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
    var controlSpacing: CGFloat { isCompact ? 8.0 : 16.0 }
    var bottomPadding: CGFloat { isCompact ? 4.0 : 12.0 }

    var artworkSide: CGFloat {
        let controls: CGFloat = isCompact ? 320 : 368
        let verticalGaps = sectionSpacing * 2 + controlSpacing * 3
        let availableWidth = max(0, size.width - horizontalPadding * 2)
        let remainingHeight = availableHeight - controls - verticalGaps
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

private struct PlayerTransportButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Color.white.opacity(isEnabled ? 1 : 0.38))
            .brightness(configuration.isPressed ? 0.14 : 0)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.94 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

private struct PlayerVolumeControl: UIViewRepresentable {
    @Binding var isAdjusting: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(isAdjusting: $isAdjusting)
    }

    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView()
        view.showsRouteButton = false
        view.tintColor = .white
        let clearThumb = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24))
            .image { _ in }
        view.setVolumeThumbImage(clearThumb, for: .normal)
        view.setVolumeThumbImage(clearThumb, for: .highlighted)
        if let slider = view.subviews.compactMap({ $0 as? UISlider }).first {
            slider.addTarget(context.coordinator, action: #selector(Coordinator.begin), for: .touchDown)
            slider.addTarget(context.coordinator, action: #selector(Coordinator.end),
                             for: [.touchUpInside, .touchUpOutside, .touchCancel])
        }
        return view
    }

    func updateUIView(_ view: MPVolumeView, context: Context) {}

    @MainActor
    final class Coordinator: NSObject {
        private let isAdjusting: Binding<Bool>

        init(isAdjusting: Binding<Bool>) {
            self.isAdjusting = isAdjusting
        }

        @objc func begin() { isAdjusting.wrappedValue = true }
        @objc func end() { isAdjusting.wrappedValue = false }
    }
}

private struct PlayerRoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .white
        view.activeTintColor = .systemIndigo
        return view
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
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
    #if DEBUG
    private var artworkBackground: UIView?
    #endif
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
        #if DEBUG
        if let background = MediaCoreUIProbe.makeArtworkBackground() {
            background.isUserInteractionEnabled = false
            background.accessibilityElementsHidden = true
            panel.addSubview(background)
            artworkBackground = background
        }
        #endif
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

    #if DEBUG
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard let artworkBackground, !artworkBackground.bounds.isEmpty else { return }
        MediaCoreUIProbe.submitFixedArtwork(to: artworkBackground)
    }
    #endif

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
        #if DEBUG
        let showsPanelGradient = artworkBackground == nil
        #else
        let showsPanelGradient = true
        #endif
        return VialPlayerView(
            dismiss: { [weak self] in self?.closePlayer() },
            artworkHeight: expandedArtworkSide + 48,
            showsPanelGradient: showsPanelGradient,
            updateArtwork: { [weak self] artwork in self?.setArtwork(artwork) }
        )
    }

    private func setArtwork(_ mediaArtwork: MPMediaItemArtwork?) {
        let side = expandedArtworkSide * view.traitCollection.displayScale
        let image = mediaArtwork?.image(at: CGSize(width: side, height: side))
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
        #if DEBUG
        artworkBackground?.frame = panel.bounds
        #endif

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

#if DEBUG
private struct SystemMusicPlaybackPrototype: View {
    @State private var status = MPMediaLibrary.authorizationStatus()
    @State private var title = ""
    @State private var playing = false
    private var player: MPMusicPlayerController { .systemMusicPlayer }

    var body: some View {
        Section("系统音乐播放测试") {
            if status == .authorized {
                LabeledContent("当前曲目", value: title.isEmpty ? "无" : title)
                Button(playing ? "暂停" : "播放", systemImage: playing ? "pause.fill" : "play.fill") {
                    if playing { player.pause() } else { player.play() }
                }
                .disabled(title.isEmpty)
                Button("刷新状态", systemImage: "arrow.clockwise", action: refresh)
            } else if status == .notDetermined {
                Button("授权访问媒体资料库") {
                    MPMediaLibrary.requestAuthorization { result in
                        Task { @MainActor in
                            status = result
                            refresh()
                        }
                    }
                }
            } else {
                Text("可在系统设置中更改媒体资料库权限。")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .MPMusicPlayerControllerPlaybackStateDidChange)) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: .MPMusicPlayerControllerNowPlayingItemDidChange)) { _ in refresh() }
        .task(id: status == .authorized) {
            guard status == .authorized else { return }
            player.beginGeneratingPlaybackNotifications()
            defer { player.endGeneratingPlaybackNotifications() }
            refresh()
            try? await Task.sleep(for: .seconds(86_400))
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            status = MPMediaLibrary.authorizationStatus()
            refresh()
        }
    }

    private func refresh() {
        guard status == .authorized else { return }
        title = player.nowPlayingItem.map { $0.title ?? "未知曲目" } ?? ""
        playing = player.playbackState == .playing
    }
}

@MainActor
private enum MediaCoreUIProbe {
    private static var handle: UnsafeMutableRawPointer?
    private static var mediaControlsHandle: UnsafeMutableRawPointer?
    private static var musicApplicationHandle: UnsafeMutableRawPointer?

    static func inspectControls() -> String {
        _ = run()
        if mediaControlsHandle == nil {
            let path = "/System/Library/PrivateFrameworks/MediaControls.framework/MediaControls"
            mediaControlsHandle = dlopen(path, RTLD_NOW | RTLD_LOCAL)
        }
        let mediaControlsStatus: String
        if mediaControlsHandle != nil {
            mediaControlsStatus = "MediaControls.framework · 加载成功"
        } else {
            let error = dlerror().map { String(cString: $0) } ?? "未知错误"
            mediaControlsStatus = "MediaControls.framework · 加载失败\n\(error)"
        }
        let musicApplicationStatus = inspectMusicApplication()
        let controls = [
            ("封面背景", "_TtC11MediaCoreUI37NowPlayingCustomArtworkBackgroundView"),
            ("歌名", "NowPlayingTrackTitleStackView"),
            ("进度", "_TtC5Music17PlayerTimeControl"),
            ("进度滑轨", "_TtC11MusicCoreUI10SliderView"),
            ("播放按钮", "_TtC5Music25NowPlayingTransportButton"),
            ("音量", "_TtC5Music12VolumeSlider"),
            ("播放按钮基类", "MPButton"),
            ("音量控制器", "MPVolumeController"),
            ("输出路由按钮", "MPRouteButton"),
            ("收起白条", "_UIGrabber"),
            ("系统媒体进度", "MRUNowPlayingTimeControlsView"),
            ("系统媒体播放按钮", "MRUNowPlayingTransportControlsView"),
            ("系统媒体音量", "MRUNowPlayingVolumeControlsView"),
            ("封面图像视图", "MusicArtworkComponentImageView"),
        ]
        let results = controls.map { label, name in
            guard let type = NSClassFromString(name) else {
                return "\(label) · 类不可解析"
            }
            guard let imageName = class_getImageName(type) else {
                return "\(label) · 类可解析"
            }
            let image = URL(fileURLWithPath: String(cString: imageName)).lastPathComponent
            return "\(label) · 类可解析 · \(image)"
        }
        return ([mediaControlsStatus, musicApplicationStatus] + results).joined(separator: "\n")
    }

    private static func inspectMusicApplication() -> String {
        if musicApplicationHandle != nil {
            return "MusicApplication.framework · 加载成功"
        }

        let relativePath = "Music.app/Frameworks/MusicApplication.framework/MusicApplication"
        let paths = [
            "/Applications/" + relativePath,
            "/private/var/staged_system_apps/" + relativePath,
        ]
        var failures: [String] = []
        for path in paths {
            musicApplicationHandle = dlopen(path, RTLD_NOW | RTLD_LOCAL)
            if musicApplicationHandle != nil {
                return "MusicApplication.framework · 加载成功\n" + path
            }
            let error = dlerror().map { String(cString: $0) } ?? "未知错误"
            failures.append(path + "\n" + error)
        }
        return (["MusicApplication.framework · 加载失败"] + failures).joined(separator: "\n")
    }

    static func makeArtworkBackground() -> UIView? {
        _ = run()
        let className = "_TtC11MediaCoreUI37NowPlayingCustomArtworkBackgroundView"
        guard let type = NSClassFromString(className) as? UIView.Type else { return nil }
        let selector = NSSelectorFromString("new")
        guard let method = class_getClassMethod(type, selector) else { return nil }
        typealias NewView = @convention(c) (AnyObject, Selector) -> Unmanaged<AnyObject>?
        let create = unsafeBitCast(method_getImplementation(method), to: NewView.self)
        return create(type as AnyObject, selector)?.takeRetainedValue() as? UIView
    }

    private static let setArtworkSymbol = "$s11MediaCoreUI37NowPlayingCustomArtworkBackgroundViewC03setG006staticG08videoURL17maximumMotionSizeySo7UIImageC_10Foundation0M0VSgSo6CGSizeVtF"

    static func submitFixedArtwork(to background: UIView) {
        let logger = Logger(subsystem: "com.aholic.vial", category: "MediaCoreUI")
        guard let handle, let symbol = dlsym(handle, setArtworkSymbol) else {
            logger.error("setArtwork symbol unavailable")
            return
        }

        let image = UIGraphicsImageRenderer(size: CGSize(width: 256, height: 256)).image { context in
            UIColor.systemPink.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 256, height: 256))
            UIColor.systemCyan.setFill()
            context.fill(CGRect(x: 128, y: 0, width: 128, height: 128))
            UIColor.systemYellow.setFill()
            context.fill(CGRect(x: 0, y: 128, width: 128, height: 128))
        }
        let videoURL: URL? = nil
        let size = background.bounds.size
        logger.info("Calling setArtwork with fixed image, bounds \(size.width)x\(size.height)")
        let called = withUnsafePointer(to: videoURL) { url in
            VialSetStaticArtwork(symbol, Unmanaged.passUnretained(background).toOpaque(),
                                 Unmanaged.passUnretained(image).toOpaque(), url,
                                 Double(size.width), Double(size.height))
        }
        withExtendedLifetime((background, image)) {}
        logger.info("setArtwork call returned: \(called)")
    }

    static func run() -> String {
        let path = "/System/Library/PrivateFrameworks/MediaCoreUI.framework/MediaCoreUI"
        let runtime = "iOS \(UIDevice.current.systemVersion)"
        if handle == nil {
            handle = dlopen(path, RTLD_NOW | RTLD_LOCAL)
        }
        guard let handle else {
            let error = dlerror().map { String(cString: $0) } ?? "未知错误"
            return "\(runtime)\n加载失败\n\(error)"
        }

        // Mach-O adds an underscore to the Swift symbols shown in the export dump.
        let symbols: [(String, String)] = [
            ("setArtwork(staticArtwork:videoURL:maximumMotionSize:)", setArtworkSymbol),
            ("NowPlayingController 协议描述符", "$s11MediaCoreUI20NowPlayingControllerMp"),
            ("makeMiniPlayer(configuration:)", "$s11MediaCoreUI20NowPlayingControllerPAAE14makeMiniPlayer13configurationSo06UIViewF0CAA0de10StandalonehI13ConfigurationV_tF"),
            ("makeFullWindowPlayer(configuration:)", "$s11MediaCoreUI20NowPlayingControllerPAAE20makeFullWindowPlayer13configurationSo06UIViewF0CAA0de10StandalonehiJ13ConfigurationV_tF"),
            ("install(in:configuration:)", "$s11MediaCoreUI20NowPlayingControllerPAAE7install2in13configurationAA0dE12InstallationCyxGSo08UITabBarF0C_AA0deJ13ConfigurationVtF"),
        ]
        let results = symbols.map { label, symbol in
            let status = dlsym(handle, symbol) == nil ? "未解析" : "已解析"
            return "\(label) · \(status)"
        }
        return ([runtime, "加载成功"] + results).joined(separator: "\n")
    }
}

private struct MusicArtworkBackgroundPreview: UIViewRepresentable {
    let artworkBackground: UIView

    func makeUIView(context: Context) -> UIView { artworkBackground }

    func updateUIView(_ view: UIView, context: Context) {}
}

@MainActor
private enum MusicUIProbe {
    private static let imagePath = "/System/Library/PrivateFrameworks/MusicUI.framework/MusicUI"
    private static var handle: UnsafeMutableRawPointer?

    static func run() -> String {
        let runtime = "iOS \(UIDevice.current.systemVersion)"
        if handle == nil {
            handle = dlopen(imagePath, RTLD_NOW | RTLD_LOCAL)
        }
        guard handle != nil else {
            let error = dlerror().map { String(cString: $0) } ?? "未知错误"
            return "\(runtime)\n加载失败\n\(error)"
        }

        var count: UInt32 = 0
        guard let names = objc_copyClassNamesForImage(imagePath, &count) else {
            return "\(runtime)\n加载成功；未发现可枚举的 Objective-C 类。"
        }
        defer { free(UnsafeMutableRawPointer(mutating: names)) }

        let classNames = (0..<Int(count)).map { String(cString: names[$0]) }.sorted()
        let candidates = classNames.filter { name in
            let key = name.lowercased()
            return key.contains("player") || key.contains("nowplaying") || key.contains("playback")
        }
        var chains: [String: [AnyClass]] = [:]
        for name in classNames {
            guard let type = NSClassFromString(name) ?? name.withCString({ objc_lookUpClass($0) }) else { continue }
            var chain: [AnyClass] = []
            var current: AnyClass? = type
            while let ancestor = current {
                chain.append(ancestor)
                current = class_getSuperclass(ancestor)
            }
            chains[name] = chain
        }

        let controllers = classNames.filter { name in
            chains[name]?.contains { $0 == UIViewController.self } == true
        }
        let views = classNames.filter { name in
            chains[name]?.contains { $0 == UIView.self } == true
        }
        let inheritance = candidates.map { name in
            guard let chain = chains[name] else { return "\(name)：无法解析" }
            return chain.map { NSStringFromClass($0) }.joined(separator: " → ")
        }
        return [
            runtime,
            "加载成功；Objective-C 类：\(count)，已解析：\(chains.count)。",
            reportSection("播放器相关类的继承链", entries: inheritance),
            reportSection("UIViewController 子类", entries: controllers),
            reportSection("UIView 子类", entries: views),
        ].joined(separator: "\n\n")
    }

    private static func reportSection(_ title: String, entries: [String]) -> String {
        let body = entries.isEmpty ? "无" : entries.joined(separator: "\n")
        return "\(title)（\(entries.count)）\n\(body)"
    }
}
#endif

private struct VialDebugSettingsView: View {
    #if DEBUG
    @State private var musicUIProbeResult: String?
    @State private var mediaCoreUIProbeResult: String?
    @State private var musicControlProbeResult: String?
    @State private var musicArtworkBackground: UIView?
    #endif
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

            #if DEBUG
            SystemMusicPlaybackPrototype()
            Section("MusicUI.framework") {
                Button("测试框架加载", systemImage: "checkmark.circle") {
                    musicUIProbeResult = MusicUIProbe.run()
                }
                if let musicUIProbeResult {
                    Text(verbatim: musicUIProbeResult)
                        .font(.footnote.monospaced())
                        .textSelection(.enabled)
                }
            }
            Section("MediaCoreUI.framework") {
                Button("检查播放器入口", systemImage: "checkmark.circle") {
                    mediaCoreUIProbeResult = MediaCoreUIProbe.run()
                }
                if let mediaCoreUIProbeResult {
                    Text(verbatim: mediaCoreUIProbeResult)
                        .font(.footnote.monospaced())
                        .textSelection(.enabled)
                }
                Button("检查 Apple Music 专用控件") {
                    let classes = MediaCoreUIProbe.inspectControls()
                    let background = MediaCoreUIProbe.makeArtworkBackground()
                    let construction = background == nil ? "封面背景构造失败" : "封面背景构造成功"
                    musicArtworkBackground = background
                    musicControlProbeResult = classes + "\n" + construction
                }
                if let musicControlProbeResult {
                    Text(verbatim: musicControlProbeResult)
                        .font(.footnote.monospaced())
                        .textSelection(.enabled)
                }
                if let musicArtworkBackground {
                    MusicArtworkBackgroundPreview(artworkBackground: musicArtworkBackground)
                        .id(ObjectIdentifier(musicArtworkBackground))
                        .frame(height: 120)
                        .clipped()
                        .accessibilityLabel("专用封面背景预览")
                }
            }
            #endif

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
