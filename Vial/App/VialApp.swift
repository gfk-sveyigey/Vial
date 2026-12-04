import SwiftUI
import UIKit
import CoreImage
import QuartzCore
import Observation
import MediaPlayer
import Combine
import ObjectiveC
import Darwin
import MachO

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
    @State private var miniArtworkSource: UIView?
    @State private var playback = VialPlayback()
    @AppStorage("debug.playerPreview") private var playerPreview = PlayerPreview.system
    private let playbackClock = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()
    private var miniButtons = MiniPlayerButtonSettings()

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
            HStack(spacing: CGFloat(miniButtons.leading)) {
                Button {
                    openPlayer()
                } label: {
                    HStack(alignment: .center, spacing: 0) {
                        PlayerArtworkPlaceholder(side: 30, image: playback.artwork)
                            .background { PlayerSourceMarker { miniArtworkSource = $0 } }
                            .accessibilityHidden(true)
                            .padding(.leading, 16)
                            .padding(.trailing, 8)
                        MiniPlayerTitle(playback: playback)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .accessibilityHint("打开全屏播放器")

                HStack(spacing: CGFloat(miniButtons.spacing)) {
                    MediaPlayerButton(title: playback.isPlaying ? "暂停" : "播放",
                                      symbol: playback.isPlaying ? "pause.fill" : "play.fill",
                                      isEnabled: playback.hasTrack, transport: .playPause,
                                      symbolSize: CGFloat(min(miniButtons.playIcon, miniButtons.playSize)),
                                      action: { playback.toggle() })
                        .frame(width: CGFloat(miniButtons.playSize), height: CGFloat(miniButtons.playSize))
                    MediaPlayerButton(title: "下一首", symbol: "forward.fill",
                                      isEnabled: playback.hasTrack, transport: .skip,
                                      symbolSize: CGFloat(min(miniButtons.nextIcon, miniButtons.nextSize)),
                                      action: { playback.next() })
                        .frame(width: CGFloat(miniButtons.nextSize), height: CGFloat(miniButtons.nextSize))
                }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            .padding(.trailing, CGFloat(miniButtons.trailing))
            .background {
                PlayerSourceMarker { playerSource = $0 }
            }
        }
        .onAppear { playback.setPreview(playerPreview) }
        .onChange(of: playerPreview) { _, mode in playback.setPreview(mode) }
        .onReceive(playbackClock) { _ in playback.refresh() }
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
            sourceArtwork: miniArtworkSource,
            playback: playback
        )
        // Own the transition and its gestures; UIKit's zoom installs its own dismissal gestures.
        presenter.present(controller, animated: false)
    }
}

private struct MiniPlayerTitle: View {
    let playback: VialPlayback
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var dragOffset: CGFloat = 0
    @State private var insertionEdge: Edge = .trailing

    var body: some View {
        Text(playback.title ?? "未在播放")
            .font(.system(size: 14, weight: .medium))
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .id(playback.trackID)
            .transition(reduceMotion ? .identity : .push(from: insertionEdge))
            .offset(x: reduceMotion ? 0 : dragOffset)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .clipped()
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 12)
                    .updating($dragOffset) { value, offset, _ in
                        guard playback.hasTrack, isHorizontal(value.translation) else { return }
                        offset = value.translation.width
                    }
                    .onEnded { value in
                        let distance = value.translation.width
                        guard playback.hasTrack, isHorizontal(value.translation),
                              abs(distance) >= 24, abs(value.predictedEndTranslation.width) >= 55 else { return }
                        let next = (distance < 0) == (layoutDirection == .leftToRight)
                        insertionEdge = next ? .trailing : .leading
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.24)) {
                            if next { playback.next() } else { playback.previous() }
                        }
                    },
                isEnabled: playback.hasTrack
            )
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: dragOffset == 0)
    }

    private func isHorizontal(_ translation: CGSize) -> Bool {
        abs(translation.width) > abs(translation.height)
    }
}

private struct MiniPlayerButtonSettings: DynamicProperty {
    @AppStorage("debug.miniButtons.playSize") var playSize = 44
    @AppStorage("debug.miniButtons.nextSize") var nextSize = 44
    @AppStorage("debug.miniButtons.playIcon") var playIcon = 22
    @AppStorage("debug.miniButtons.nextIcon") var nextIcon = 21
    @AppStorage("debug.miniButtons.leading") var leading = 8
    @AppStorage("debug.miniButtons.spacing") var spacing = 8
    @AppStorage("debug.miniButtons.trailing") var trailing = 12

    func reset() {
        playSize = 44
        nextSize = 44
        playIcon = 22
        nextIcon = 21
        leading = 8
        spacing = 8
        trailing = 12
    }
}

private enum PlayerTransitionEffect: String, CaseIterable {
    case morph, slide, fade, none

    var title: String {
        switch self {
        case .morph: "迷你栏缩放"
        case .slide: "垂直滑动"
        case .fade: "淡入淡出"
        case .none: "无动画"
        }
    }
}

private enum PlayerTransitionCurve: String, CaseIterable {
    case spring, easeInOut, easeIn, easeOut, easeOutWithMomentum, linear

    var title: String {
        switch self {
        case .spring: "弹簧"
        case .easeInOut: "先加速后减速"
        case .easeIn: "加速"
        case .easeOut: "减速"
        case .easeOutWithMomentum: "缓出＋惯性"
        case .linear: "线性"
        }
    }

    var timing: UIView.AnimationCurve {
        switch self {
        case .spring, .easeInOut: .easeInOut
        case .easeIn: .easeIn
        case .easeOut, .easeOutWithMomentum: .easeOut
        case .linear: .linear
        }
    }
}

private struct PlayerTransitionSettings: DynamicProperty {
    @AppStorage var milliseconds: Int
    @AppStorage var effect: PlayerTransitionEffect
    @AppStorage var curve: PlayerTransitionCurve

    init(opening: Bool) {
        let key = opening ? "debug.playerTransition.open" : "debug.playerTransition.close"
        _milliseconds = AppStorage(wrappedValue: 350, key + ".milliseconds")
        _effect = AppStorage(wrappedValue: .morph, key + ".effect")
        _curve = AppStorage(wrappedValue: .spring, key + ".curve")
    }

    func reset() {
        milliseconds = 350
        effect = .morph
        curve = .spring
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

private enum PlayerPreview: String, CaseIterable {
    case system, empty, paused, playing

    var title: String {
        switch self {
        case .system: "系统播放状态"
        case .empty: "无曲目"
        case .paused: "暂停"
        case .playing: "播放"
        }
    }
}

@MainActor
@Observable
private final class VialPlayback {
    private var preview = PlayerPreview.system
    private var previewIndex = 0
    private var previewTick = Date()
    private static let titles = ["Midnight Signal", "First Light", "After Hours"]

    var title: String? { preview == .system ? item?.title : hasTrack ? Self.titles[previewIndex] : nil }
    var artist: String? { preview == .system ? item?.artist : hasTrack ? "Vial" : nil }
    var trackID: UInt64? { preview == .system ? item?.persistentID : hasTrack ? UInt64(previewIndex + 1) : nil }
    var hasTrack: Bool { preview == .system ? item != nil : preview != .empty }

    func setPreview(_ mode: PlayerPreview) {
        if preview != mode {
            preview = mode
            item = nil
            previewIndex = 0
            position = 0
            shuffles = false
            repeatMode = .none
            updatePreviewArtwork()
        }
        previewTick = Date()
        refresh()
    }

    private func updatePreviewArtwork() {
        guard preview == .paused || preview == .playing else { artwork = nil; return }
        let size = CGSize(width: 360, height: 360)
        artwork = UIGraphicsImageRenderer(size: size).image { context in
            (previewIndex == 0 ? UIColor.systemTeal : UIColor.systemOrange).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            (previewIndex == 0 ? UIColor.systemIndigo : UIColor.systemPink).setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 70, y: 70, width: 220, height: 220))
        }
    }

    private func skipPreview(_ direction: Int = 1) {
        guard hasTrack else { return }
        let count = Self.titles.count
        previewIndex = (previewIndex + count + direction) % count
        position = 0
        previewTick = Date()
        updatePreviewArtwork()
    }
    private var player: MPMusicPlayerController { .systemMusicPlayer }
    private(set) var item: MPMediaItem?
    private(set) var artwork: UIImage?
    private(set) var isPlaying = false
    private(set) var position = 0.0
    private(set) var canSeek = false
    private(set) var shuffles = false
    private(set) var repeatMode: MPMusicRepeatMode = .none

    var duration: Double {
        let duration = preview == .system ? (item?.playbackDuration ?? 0) : (hasTrack ? 222 : 0)
        return duration.isFinite ? max(0, duration) : 0
    }

    func refresh() {
        if preview != .system {
            let now = Date()
            canSeek = hasTrack
            PlayerControlDiagnostics.recordPlaybackPreview(hasTrack: hasTrack)
            isPlaying = preview == .playing
            if isPlaying {
                position = min(duration, position + max(0, now.timeIntervalSince(previewTick)))
                if position >= duration {
                    switch repeatMode {
                    case .one: position = 0
                    case .all: skipPreview()
                    default:
                        preview = .paused
                        isPlaying = false
                    }
                }
            }
            previewTick = now
            return
        }
        let authorized = MPMediaLibrary.authorizationStatus() == .authorized
        let nowPlaying = authorized ? Self.privateObject(player, "_nowPlaying") : nil
        let current = nowPlaying.flatMap { Self.privateObject($0, "item") } as? MPMediaItem
        if current?.persistentID != item?.persistentID {
            item = current
            artwork = current?.artwork?.image(at: CGSize(width: 1000, height: 1000))
        }
        PlayerControlDiagnostics.recordPlayback(authorized: authorized, hasItem: current != nil, hasArtwork: artwork != nil)
        let snapshot = current == nil ? nil : Self.privateObject(player, "serverTimeSnapshot")
        isPlaying = current != nil && player.playbackState == .playing
        let selector = NSSelectorFromString("currentTime")
        var time = 0.0
        canSeek = false
        if let snapshot, let method = Self.privateMethod(snapshot, selector, returns: ["d"]) {
            typealias Getter = @convention(c) (AnyObject, Selector) -> Double
            time = unsafeBitCast(method_getImplementation(method), to: Getter.self)(snapshot, selector)
            canSeek = duration > 0 && time.isFinite
        }
        position = time.isFinite ? min(duration, max(0, time)) : 0
        shuffles = current != nil && (player.shuffleMode == .songs || player.shuffleMode == .albums)
        repeatMode = current == nil ? .none : player.repeatMode
    }

    func toggle() {
        if preview != .system {
            if hasTrack {
                if position >= duration { position = 0 }
                preview = isPlaying ? .paused : .playing
                previewTick = Date()
                refresh()
            }
            return
        }
        guard item != nil else { return }
        if isPlaying {
            let selector = NSSelectorFromString("pauseWithFadeoutDuration:")
            guard let method = Self.privateMethod(player, selector, returns: ["v"], argument: ["d"]) else { return }
            typealias Pause = @convention(c) (AnyObject, Selector, Double) -> Void
            unsafeBitCast(method_getImplementation(method), to: Pause.self)(player, selector, 0)
        } else {
            player.play()
        }
        refresh()
    }

    func previous() {
        if preview != .system {
            skipPreview(-1)
            return
        }
        guard item != nil else { return }
        let selector = NSSelectorFromString("skipToBeginningOrPreviousItem")
        guard let method = Self.privateMethod(player, selector, returns: ["v"]) else { return }
        typealias Action = @convention(c) (AnyObject, Selector) -> Void
        unsafeBitCast(method_getImplementation(method), to: Action.self)(player, selector)
        refresh()
    }

    func next() {
        if preview != .system {
            skipPreview()
            return
        }
        guard item != nil else { return }
        player.skipToNextItem()
        refresh()
    }

    func seek(to value: Double) {
        guard canSeek, duration > 0, value.isFinite else { return }
        let time = min(duration, max(0, value))
        if preview == .system { player.currentPlaybackTime = time }
        position = time
    }

    private static func privateObject(_ object: NSObject, _ name: String) -> NSObject? {
        let selector = NSSelectorFromString(name)
        guard let method = privateMethod(object, selector, returns: ["@"]) else { return nil }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Unmanaged<AnyObject>?
        return unsafeBitCast(method_getImplementation(method), to: Getter.self)(object, selector)?
            .takeUnretainedValue() as? NSObject
    }

    struct QueueEntry: Identifiable {
        let id: UInt
        let title: String
        let artist: String?
    }

    func upcomingItems() -> [QueueEntry]? {
        if preview != .system {
            guard hasTrack else { return [] }
            return Self.titles.enumerated().filter { $0.offset != previewIndex }.map {
                QueueEntry(id: UInt($0.offset + 1), title: $0.element, artist: "Vial")
            }
        }
        guard item != nil else { return [] }

        let countSelector = NSSelectorFromString("numberOfItems")
        let indexSelector = NSSelectorFromString("indexOfNowPlayingItem")
        let itemSelector = NSSelectorFromString("nowPlayingItemAtIndex:")
        guard let countMethod = Self.privateMethod(player, countSelector, returns: ["q", "Q"]),
              let indexMethod = Self.privateMethod(player, indexSelector, returns: ["Q"]),
              let itemMethod = Self.privateMethod(player, itemSelector, returns: ["@"], argument: ["q", "Q"]) else {
            return nil
        }

        typealias IndexGetter = @convention(c) (AnyObject, Selector) -> UInt
        typealias ItemGetter = @convention(c) (AnyObject, Selector, UInt) -> Unmanaged<AnyObject>?
        let count = unsafeBitCast(method_getImplementation(countMethod), to: IndexGetter.self)(player, countSelector)
        let current = unsafeBitCast(method_getImplementation(indexMethod), to: IndexGetter.self)(player, indexSelector)
        guard count <= UInt(Int.max), current < count else { return nil }
        let first = current + 1
        let end = first + min(count - first, 50)
        let lookup = unsafeBitCast(method_getImplementation(itemMethod), to: ItemGetter.self)

        var entries: [QueueEntry] = []
        for index in first..<end {
            guard let queued = lookup(player, itemSelector, index)?.takeUnretainedValue() as? MPMediaItem else {
                return nil
            }
            entries.append(QueueEntry(id: index, title: queued.title ?? "未知曲目", artist: queued.artist))
        }
        return entries
    }

    fileprivate static func privateMethod(_ object: NSObject, _ selector: Selector, returns: [String],
                                          argument: [String] = []) -> Method? {
        guard let method = class_getInstanceMethod(type(of: object), selector),
              method_getNumberOfArguments(method) == (argument.isEmpty ? 2 : 3) else { return nil }
        let returnType = method_copyReturnType(method)
        defer { free(returnType) }
        guard returns.contains(String(cString: returnType)) else { return nil }
        if !argument.isEmpty {
            guard let argumentType = method_copyArgumentType(method, 2) else { return nil }
            defer { free(argumentType) }
            guard argument.contains(String(cString: argumentType)) else { return nil }
        }
        return method
    }

    func toggleShuffle() {
        if preview != .system {
            if hasTrack { shuffles.toggle() }
            return
        }
        guard item != nil else { return }
        player.shuffleMode = shuffles ? .off : .songs
        refresh()
    }

    func cycleRepeat() {
        if preview != .system {
            if hasTrack { repeatMode = repeatMode == .none ? .all : repeatMode == .all ? .one : .none }
            return
        }
        guard item != nil else { return }
        switch repeatMode {
        case .all: player.repeatMode = .one
        case .one: player.repeatMode = .none
        default: player.repeatMode = .all
        }
        refresh()
    }
}

private struct VialPlayerView: View {
    let playback: VialPlayback
    let dismiss: () -> Void
    let artworkHeight: CGFloat
    let updateArtwork: (UIImage?) -> Void
    let updateArtworkScale: (Bool, Bool) -> Void
    let updateQueueVisibility: (Bool) -> Void
    @State private var seekPosition: Double?
    @State private var showsQueue = false
    @State private var queueEntries: [VialPlayback.QueueEntry]?
    private var grabberSettings = PlayerGrabberSettings()

    let panelSafeArea: EdgeInsets

    init(playback: VialPlayback, dismiss: @escaping () -> Void, artworkHeight: CGFloat,
         updateArtwork: @escaping (UIImage?) -> Void,
         updateArtworkScale: @escaping (Bool, Bool) -> Void,
         updateQueueVisibility: @escaping (Bool) -> Void, panelSafeArea: EdgeInsets) {
        self.playback = playback
        self.dismiss = dismiss
        self.artworkHeight = artworkHeight
        self.updateArtwork = updateArtwork
        self.updateArtworkScale = updateArtworkScale
        self.updateQueueVisibility = updateQueueVisibility
        self.panelSafeArea = panelSafeArea
    }

    var body: some View {
        GeometryReader { viewport in
            let layout = VialPlayerLayout(
                size: viewport.size,
                safeArea: panelSafeArea
            )
            VStack(spacing: layout.sectionSpacing) {
                if !showsQueue {
                    Color.clear.frame(height: artworkHeight)
                        .accessibilityHidden(true)
                } else {
                    Color.clear.frame(height: 44)
                        .accessibilityHidden(true)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(playback.title ?? "未在播放")
                        .font(.headline)
                        .foregroundStyle(Color(uiColor: .label))
                        .lineLimit(1)
                    if let artist = playback.artist {
                        Text(artist)
                            .font(.subheadline)
                            .foregroundStyle(Color(uiColor: .secondaryLabel))
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: layout.contentWidth, alignment: .leading)
                .padding(.horizontal, layout.horizontalPadding)
                if showsQueue {
                    queueContent
                        .frame(maxWidth: layout.contentWidth)
                        .padding(.horizontal, layout.horizontalPadding)
                }
                playbackDeck(compact: layout.isCompact || showsQueue)
                    .frame(maxWidth: layout.contentWidth)
                    .padding(.horizontal, layout.horizontalPadding)
            }
            .frame(maxWidth: .infinity)
            .frame(maxHeight: .infinity, alignment: .top)
            .overlay(alignment: .top) { grabber }
            .padding(panelSafeArea)
            .background {
                if playback.hasTrack {
                    playingBackground
                }
            }
        }
            .ignoresSafeArea(.container)
            .accessibilityAddTraits(.isModal)
            .onChange(of: playback.artwork, initial: true) { _, image in updateArtwork(image) }
            .onChange(of: playback.hasTrack && !playback.isPlaying) { _, compact in
                updateArtworkScale(compact, true)
            }
            .onChange(of: playback.trackID) { _, _ in
                seekPosition = nil
                if showsQueue { queueEntries = playback.upcomingItems() }
            }
            .onChange(of: showsQueue) { _, visible in
                updateQueueVisibility(visible)
            }
    }

    private var playingBackground: some View {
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
            if let artworkImage = playback.artwork {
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
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func playbackDeck(compact: Bool) -> some View {
        VStack(spacing: compact ? 6 : 12) {
            PlayerProgressTrack(
                position: seekPosition ?? playback.position,
                duration: playback.duration,
                canSeek: playback.canSeek,
                onScrub: { seekPosition = $0 },
                onCommit: {
                    playback.seek(to: $0)
                    seekPosition = nil
                }
            )
            .accessibilityValue("\(timeLabel(seekPosition ?? playback.position)) / \(timeLabel(playback.duration))")

            HStack {
                Text(timeLabel(seekPosition ?? playback.position))
                Spacer()
                Text(timeLabel(playback.duration))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)

            HStack(spacing: 0) {
                MediaPlayerButton(title: "随机播放", symbol: "shuffle", isEnabled: playback.hasTrack,
                                  isSelected: playback.shuffles, symbolSize: 18, action: { playback.toggleShuffle() })
                    .frame(maxWidth: .infinity, minHeight: 44)
                MediaPlayerButton(title: "上一首", symbol: "backward.end.fill",
                                  isEnabled: playback.hasTrack, transport: .skip, symbolSize: 30, action: { playback.previous() })
                    .frame(maxWidth: .infinity, minHeight: 52)
                MediaPlayerButton(title: playback.isPlaying ? "暂停" : "播放",
                                  symbol: playback.isPlaying ? "pause.fill" : "play.fill",
                                  isEnabled: playback.hasTrack, transport: .playPause, symbolSize: 44, action: { playback.toggle() })
                    .frame(maxWidth: .infinity, minHeight: 60)
                MediaPlayerButton(title: "下一首", symbol: "forward.end.fill",
                                  isEnabled: playback.hasTrack, transport: .skip, symbolSize: 30, action: { playback.next() })
                    .frame(maxWidth: .infinity, minHeight: 52)
                MediaPlayerButton(title: "循环播放", symbol: playback.repeatMode == .one ? "repeat.1" : "repeat",
                                  isEnabled: playback.hasTrack,
                                  isSelected: playback.repeatMode == .one || playback.repeatMode == .all,
                                  value: playback.repeatMode == .one ? "单曲循环" : playback.repeatMode == .all ? "全部循环" : "关闭",
                                  symbolSize: 18,
                                  action: { playback.cycleRepeat() })
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .padding(.vertical, compact ? 4 : 10)

            MediaPlayerVolumeSlider()
                .frame(maxWidth: .infinity)
                .frame(height: 44)

            HStack(spacing: 8) {
                Spacer()
                VialAudioRoutePicker()
                    .frame(width: 44, height: 44)
                Spacer()
                MediaPlayerButton(title: "播放队列", symbol: "list.bullet", isEnabled: playback.hasTrack || showsQueue,
                                  isSelected: showsQueue) {
                    if !showsQueue { queueEntries = playback.upcomingItems() }
                    withAnimation(UIAccessibility.isReduceMotionEnabled ? nil : .easeInOut(duration: 0.25)) {
                        showsQueue.toggle()
                    }
                }
                .frame(width: 44, height: 44)

                Spacer()
            }
        }
    }

    private var queueContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("接下来播放").font(.title3.bold()).accessibilityAddTraits(.isHeader)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if let queueEntries, !queueEntries.isEmpty {
                        ForEach(queueEntries) { entry in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(entry.title).lineLimit(1)
                                if let artist = entry.artist {
                                    Text(artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                            Divider()
                        }
                    } else {
                        Text(queueEntries == nil ? "暂时无法读取队列" : "没有后续曲目")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .transition(.opacity)
    }

    private func timeLabel(_ time: Double) -> String {
        let seconds = Int(time.rounded(.down))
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

private struct VialPlayerLayout {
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
        let reservedHeight: CGFloat = isCompact ? 368 : 464
        let availableWidth = max(0, size.width - horizontalPadding * 2)
        let remainingHeight = availableHeight - reservedHeight
        let candidate = min(availableWidth, remainingHeight)
        return max(1, candidate)
    }
}

@MainActor
private enum PlayerControlDiagnostics {
    private static var constructed: [String: String] = [:]
    private static var playback = "尚未读取"
    #if DEBUG
    private static var frameworkHandles: [String: UnsafeMutableRawPointer] = [:]

    static func probeFrameworks() -> String {
        let firmwareDependencies = """
        strong /usr/lib/libMobileGestalt.dylib
        strong /System/Library/PrivateFrameworks/MusicCarDisplayUI.framework/MusicCarDisplayUI
        strong /System/Library/PrivateFrameworks/CarPlayServices.framework/CarPlayServices
        strong /System/Library/PrivateFrameworks/CarPlayUI.framework/CarPlayUI
        strong /System/Library/PrivateFrameworks/CarPlayUIServices.framework/CarPlayUIServices
        strong /System/Library/Frameworks/Intents.framework/Intents
        strong /System/Library/Frameworks/MediaPlayer.framework/MediaPlayer
        strong /System/Library/PrivateFrameworks/MusicKitInternal.framework/MusicKitInternal
        strong /usr/lib/libicucore.A.dylib
        strong /System/Library/Frameworks/AppIntents.framework/AppIntents
        strong /System/Library/PrivateFrameworks/MusicUI.framework/MusicUI
        strong /System/Library/Frameworks/UIKit.framework/UIKit
        strong /System/Library/PrivateFrameworks/MusicLibrary.framework/MusicLibrary
        strong /System/Library/PrivateFrameworks/VFX.framework/VFX
        strong /System/Library/PrivateFrameworks/SpringBoardServices.framework/SpringBoardServices
        strong /System/Library/PrivateFrameworks/MediaCoreUI.framework/MediaCoreUI
        strong /System/Library/PrivateFrameworks/iTunesCloud.framework/iTunesCloud
        strong /System/Library/PrivateFrameworks/ManagedConfiguration.framework/ManagedConfiguration
        strong /System/Library/Frameworks/MusicKit.framework/MusicKit
        strong /System/Library/Frameworks/Foundation.framework/Foundation
        strong /usr/lib/libobjc.A.dylib
        strong /usr/lib/libSystem.B.dylib
        strong /System/Library/Frameworks/AVFoundation.framework/AVFoundation
        strong /System/Library/Frameworks/Accelerate.framework/Accelerate
        strong /System/Library/Frameworks/Accessibility.framework/Accessibility
        strong /System/Library/Frameworks/Accounts.framework/Accounts
        strong /System/Library/Frameworks/BackgroundTasks.framework/BackgroundTasks
        strong /System/Library/Frameworks/Combine.framework/Combine
        strong /System/Library/Frameworks/Contacts.framework/Contacts
        strong /System/Library/Frameworks/ContactsUI.framework/ContactsUI
        strong /System/Library/Frameworks/CoreFoundation.framework/CoreFoundation
        strong /System/Library/Frameworks/CoreGraphics.framework/CoreGraphics
        strong /System/Library/Frameworks/CoreImage.framework/CoreImage
        strong /System/Library/Frameworks/CoreMedia.framework/CoreMedia
        strong /System/Library/Frameworks/CoreMotion.framework/CoreMotion
        strong /System/Library/Frameworks/CoreServices.framework/CoreServices
        strong /System/Library/Frameworks/CoreSpotlight.framework/CoreSpotlight
        strong /System/Library/Frameworks/CoreText.framework/CoreText
        strong /System/Library/Frameworks/CoreTransferable.framework/CoreTransferable
        strong /System/Library/Frameworks/CryptoKit.framework/CryptoKit
        strong /System/Library/Frameworks/FoundationModels.framework/FoundationModels
        strong /System/Library/Frameworks/GroupActivities.framework/GroupActivities
        strong /System/Library/Frameworks/ImagePlayground.framework/ImagePlayground
        strong /System/Library/Frameworks/JavaScriptCore.framework/JavaScriptCore
        strong /System/Library/Frameworks/LinkPresentation.framework/LinkPresentation
        strong /System/Library/Frameworks/MediaAccessibility.framework/MediaAccessibility
        strong /System/Library/Frameworks/MediaToolbox.framework/MediaToolbox
        strong /System/Library/Frameworks/Metal.framework/Metal
        strong /System/Library/Frameworks/MetalKit.framework/MetalKit
        strong /System/Library/Frameworks/ModelIO.framework/ModelIO
        strong /System/Library/Frameworks/NaturalLanguage.framework/NaturalLanguage
        strong /System/Library/Frameworks/Photos.framework/Photos
        strong /System/Library/Frameworks/PhotosUI.framework/PhotosUI
        strong /System/Library/Frameworks/QuartzCore.framework/QuartzCore
        strong /System/Library/Frameworks/StoreKit.framework/StoreKit
        strong /System/Library/Frameworks/SwiftUI.framework/SwiftUI
        strong /System/Library/Frameworks/Symbols.framework/Symbols
        strong /System/Library/Frameworks/UserNotifications.framework/UserNotifications
        strong /System/Library/Frameworks/WebKit.framework/WebKit
        strong /System/Library/Frameworks/WidgetKit.framework/WidgetKit
        strong /System/Library/Frameworks/_AppIntents_HealthKit.framework/_AppIntents_HealthKit
        strong /System/Library/Frameworks/_AppIntents_UIKit.framework/_AppIntents_UIKit
        strong /System/Library/Frameworks/_GroupActivities_UIKit.framework/_GroupActivities_UIKit
        strong /System/Library/Frameworks/_MusicKit_SwiftUI.framework/_MusicKit_SwiftUI
        strong /System/Library/PrivateFrameworks/AXCoreUtilities.framework/AXCoreUtilities
        strong /System/Library/PrivateFrameworks/AccessibilityUtilities.framework/AccessibilityUtilities
        strong /System/Library/PrivateFrameworks/AppleIDSSOAuthentication.framework/AppleIDSSOAuthentication
        strong /System/Library/PrivateFrameworks/AppleMediaServices.framework/AppleMediaServices
        strong /System/Library/PrivateFrameworks/AppleMediaServicesUI.framework/AppleMediaServicesUI
        strong /System/Library/PrivateFrameworks/ApplePushService.framework/ApplePushService
        strong /System/Library/PrivateFrameworks/AssistantServices.framework/AssistantServices
        strong /System/Library/PrivateFrameworks/AsyncAlgorithmsInternal.framework/AsyncAlgorithmsInternal
        strong /System/Library/PrivateFrameworks/AudioToolboxCore.framework/AudioToolboxCore
        strong /System/Library/PrivateFrameworks/AuthKit.framework/AuthKit
        strong /System/Library/PrivateFrameworks/AuthKitUI.framework/AuthKitUI
        strong /System/Library/PrivateFrameworks/CarKit.framework/CarKit
        strong /System/Library/PrivateFrameworks/ClarityFoundation.framework/ClarityFoundation
        strong /System/Library/PrivateFrameworks/CollectionsInternal.framework/CollectionsInternal
        strong /System/Library/PrivateFrameworks/CoreAnalytics.framework/CoreAnalytics
        strong /System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness
        strong /System/Library/PrivateFrameworks/FeatureFlags.framework/FeatureFlags
        strong /System/Library/PrivateFrameworks/IconFoundation.framework/IconFoundation
        strong /System/Library/PrivateFrameworks/IconServices.framework/IconServices
        strong /System/Library/PrivateFrameworks/InAppFeedback.framework/InAppFeedback
        strong /System/Library/PrivateFrameworks/InAppMessagesCore.framework/InAppMessagesCore
        strong /System/Library/PrivateFrameworks/MPUFoundation.framework/MPUFoundation
        strong /System/Library/PrivateFrameworks/MediaControls.framework/MediaControls
        strong /System/Library/PrivateFrameworks/MediaPlaybackCore.framework/MediaPlaybackCore
        strong /System/Library/PrivateFrameworks/MediaPlayerUI.framework/MediaPlayerUI
        strong /System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote
        strong /System/Library/PrivateFrameworks/MediaServices.framework/MediaServices
        strong /System/Library/PrivateFrameworks/Radio.framework/Radio
        strong /System/Library/PrivateFrameworks/RecapPerformanceTesting.framework/RecapPerformanceTesting
        strong /System/Library/PrivateFrameworks/RunningBoardServices.framework/RunningBoardServices
        strong /System/Library/PrivateFrameworks/SAObjects.framework/SAObjects
        strong /System/Library/PrivateFrameworks/ShareSheet.framework/ShareSheet
        strong /System/Library/PrivateFrameworks/SiriActivation.framework/SiriActivation
        strong /System/Library/PrivateFrameworks/SiriKitInvocation.framework/SiriKitInvocation
        strong /System/Library/PrivateFrameworks/SocialLayer.framework/SocialLayer
        strong /System/Library/PrivateFrameworks/StoreServices.framework/StoreServices
        strong /System/Library/PrivateFrameworks/SwiftMedia.framework/SwiftMedia
        strong /System/Library/PrivateFrameworks/UIFoundation.framework/UIFoundation
        strong /System/Library/PrivateFrameworks/UIKitServices.framework/UIKitServices
        strong /System/Library/PrivateFrameworks/_MusicKitInternal_AppIntents.framework/_MusicKitInternal_AppIntents
        strong /System/Library/PrivateFrameworks/_MusicKitInternal_MediaPlaybackCore.framework/_MusicKitInternal_MediaPlaybackCore
        strong /System/Library/PrivateFrameworks/_MusicKitInternal_MediaPlayer.framework/_MusicKitInternal_MediaPlayer
        strong /System/Library/PrivateFrameworks/_MusicKitInternal_SwiftUI.framework/_MusicKitInternal_SwiftUI
        weak /usr/lib/swift/libswiftAVFoundation.dylib
        strong /usr/lib/swift/libswiftAccelerate.dylib
        weak /usr/lib/swift/libswiftAppleArchive.dylib
        weak /usr/lib/swift/libswiftCallKit.dylib
        weak /usr/lib/swift/libswiftCompression.dylib
        strong /usr/lib/swift/libswiftCore.dylib
        weak /usr/lib/swift/libswiftCoreAudio.dylib
        weak /usr/lib/swift/libswiftCoreAudio_Private.dylib
        strong /usr/lib/swift/libswiftCoreFoundation.dylib
        weak /usr/lib/swift/libswiftCoreImage.dylib
        weak /usr/lib/swift/libswiftCoreLocation.dylib
        weak /usr/lib/swift/libswiftCoreMIDI.dylib
        strong /usr/lib/swift/libswiftDarwin.dylib
        strong /usr/lib/swift/libswiftDispatch.dylib
        weak /usr/lib/swift/libswiftGLKit.dylib
        weak /usr/lib/swift/libswiftIntents.dylib
        weak /usr/lib/swift/libswiftMLCompute.dylib
        weak /usr/lib/swift/libswiftMetal.dylib
        weak /usr/lib/swift/libswiftMetalKit.dylib
        weak /usr/lib/swift/libswiftModelIO.dylib
        strong /usr/lib/swift/libswiftNaturalLanguage.dylib
        weak /usr/lib/swift/libswiftOSLog.dylib
        strong /usr/lib/swift/libswiftObjectiveC.dylib
        strong /usr/lib/swift/libswiftObservation.dylib
        strong /usr/lib/swift/libswiftQuartzCore.dylib
        strong /usr/lib/swift/libswiftRegexBuilder.dylib
        weak /usr/lib/swift/libswiftSceneKit.dylib
        weak /usr/lib/swift/libswiftSpatial.dylib
        strong /usr/lib/swift/libswiftSystem.dylib
        strong /usr/lib/swift/libswiftUniformTypeIdentifiers.dylib
        weak /usr/lib/swift/libswiftXPC.dylib
        weak /usr/lib/swift/libswift_Builtin_float.dylib
        strong /usr/lib/swift/libswift_Concurrency.dylib
        strong /usr/lib/swift/libswift_DarwinFoundation1.dylib
        strong /usr/lib/swift/libswiftos.dylib
        weak /usr/lib/swift/libswiftsimd.dylib
        """
        // Supplemental candidates are not imports of the Music executable.
        let supplemental = [
            "/System/Library/PrivateFrameworks/MusicCoreUI.framework/MusicCoreUI",
            "/Applications/Music.app/Frameworks/MusicApplication.framework/MusicApplication",
            "/private/var/staged_system_apps/Music.app/Frameworks/MusicApplication.framework/MusicApplication",
        ]
        let imports = firmwareDependencies.split(separator: "\n").compactMap { line -> (String, String)? in
            let fields = line.split(separator: " ", maxSplits: 1)
            guard fields.count == 2 else { return nil }
            return (String(fields[0]), String(fields[1]))
        }
        let targets = imports + supplemental.map { ("补充", $0) }
        let baseline = loadedImages()
        var succeeded = 0
        let results = targets.map { kind, path -> String in
            let label = "[\(kind)] \(path)"
            if frameworkHandles[path] != nil {
                succeeded += 1
                return "\(label)\n已保留加载句柄"
            }
            let before = loadedImages()
            _ = dlerror()
            if let handle = dlopen(path, RTLD_NOW | RTLD_LOCAL) {
                frameworkHandles[path] = handle
                succeeded += 1
                let added = loadedImages().subtracting(before).sorted()
                let status = before.contains(path) ? "扫描此项前已加载" : "dlopen 成功"
                return ([label, status] + added.map { "  + \($0)" }).joined(separator: "\n")
            }
            let reason = dlerror().map { String(cString: $0) } ?? "未知错误"
            return "\(label)\n失败：\(reason)"
        }
        let added = loadedImages().subtracting(baseline).count
        let summary = "Music 24A446：\(imports.count) 项直接依赖，\(supplemental.count) 项补充候选。成功 \(succeeded)/\(targets.count)，新增 \(added) 个 dyld 镜像。"
        return ([summary, report()] + results).joined(separator: "\n\n")
    }

    private static func loadedImages() -> Set<String> {
        Set((0..<_dyld_image_count()).compactMap { index in
            _dyld_get_image_name(index).map { String(cString: $0) }
        })
    }
    #endif

    static func record(_ requested: String, view: UIView?) {
        constructed[requested] = view.map { "已构造 \(NSStringFromClass(type(of: $0)))" } ?? "构造失败"
    }

    static func recordTransport(_ name: String, mounted: Bool) {
        constructed[name] = mounted ? "已挂载 CAAR 并提交状态，待真机确认绘制" : "CAAR 不可用，使用静态图标"
    }

    static func recordPlaybackPreview(hasTrack: Bool) {
        playback = hasTrack ? "本地预览：有模拟曲目及封面" : "本地预览：无当前曲目"
    }

    static func recordPlayback(authorized: Bool, hasItem: Bool, hasArtwork: Bool) {
        playback = !authorized ? "未授权读取媒体资料库" :
            !hasItem ? "无当前曲目，使用系统底色" :
            hasArtwork ? "有当前曲目及封面" : "有当前曲目，但未取得封面"
    }

    static func report() -> String {
        let classes = [
            "MPButton", "MPRouteButton", "MPVolumeSlider", "MPMediaControls",
            "PlayPauseStop", "ForwardBackward",
            "_TtC11MediaCoreUI37NowPlayingCustomArtworkBackgroundView",
            "NowPlayingTrackTitleStackView", "_TtC11MusicCoreUI10SliderView",
            "_TtC5Music17PlayerTimeControl", "_TtC5Music25NowPlayingTransportButton",
            "_TtC5Music23NowPlayingShuffleButton", "_TtC5Music22NowPlayingRepeatButton",
            "_TtC5Music12VolumeSlider",
        ]
        return (["iOS \(UIDevice.current.systemVersion)", "播放背景: \(playback)"] + classes.map { name in
            if let actual = constructed[name] { return "\(name): \(actual)" }
            guard let type = NSClassFromString(name) else { return "\(name): 类不可解析" }
            let image = class_getImageName(type).map {
                URL(fileURLWithPath: String(cString: $0)).lastPathComponent
            } ?? "镜像未知"
            return "\(name): 可解析，未挂载（\(image)）"
        }).joined(separator: "\n")
    }
}

@MainActor
private func makePrivateMediaView<T: UIView>(_ name: String, as _: T.Type) -> T? {
    let selector = NSSelectorFromString("new")
    guard let type = NSClassFromString(name) as? UIView.Type,
          let method = class_getClassMethod(type, selector) else { return nil }
    typealias Factory = @convention(c) (AnyObject, Selector) -> Unmanaged<AnyObject>?
    let create = unsafeBitCast(method_getImplementation(method), to: Factory.self)
    return create(type as AnyObject, selector)?.takeRetainedValue() as? T
}

private enum TransportArtwork: String {
    case playPause = "PlayPauseStop"
    case skip = "ForwardBackward"
}

/// The button retains a fresh package so each surface has independent layer state.
@MainActor
private final class TransportArtworkView: UIView {
    private let package: NSObject
    private let controller: NSObject
    private let root: CALayer
    private let nativeSize: CGSize
    private let applyState: (NSObject, NSObject, CALayer, Double) -> Void
    private let artwork: TransportArtwork
    private var currentState: String?
    private var skipIndex = 0

    init?(_ artwork: TransportArtwork) {
        let loadSelector = NSSelectorFromString("packageWithData:type:options:error:")
        guard let url = Bundle.main.url(forResource: artwork.rawValue, withExtension: "caar",
                                        subdirectory: "TransportArtwork"),
              let data = try? Data(contentsOf: url),
              let packageClass = NSClassFromString("CAPackage"),
              let load = class_getClassMethod(packageClass, loadSelector),
              method_getNumberOfArguments(load) == 6,
              let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "kCAPackageTypeArchive"),
              let archiveType = symbol.assumingMemoryBound(to: Optional<Unmanaged<NSString>>.self)
                .pointee?.takeUnretainedValue() else { return nil }
        typealias Load = @convention(c) (AnyObject, Selector, NSData, NSString, AnyObject?,
                                         AutoreleasingUnsafeMutablePointer<NSError?>?) -> Unmanaged<NSObject>?
        let loadPackage = unsafeBitCast(method_getImplementation(load), to: Load.self)
        guard let package = loadPackage(packageClass as AnyObject, loadSelector, data as NSData,
                                        archiveType, nil, nil)?.takeUnretainedValue(),
              package.responds(to: NSSelectorFromString("rootLayer")),
              let root = package.perform(NSSelectorFromString("rootLayer"))?.takeUnretainedValue() as? CALayer,
              root.bounds.width > 0, root.bounds.height > 0,
              let stateClass = NSClassFromString("CAStateController") else { return nil }

        let update = NSSelectorFromString("setState:ofLayer:transitionSpeed:")
        guard let method = class_getInstanceMethod(stateClass, update),
              method_getNumberOfArguments(method) == 5,
              let speedType = method_copyArgumentType(method, 4) else { return nil }
        defer { free(speedType) }
        let applyState: (NSObject, NSObject, CALayer, Double) -> Void
        switch String(cString: speedType) {
        case "f":
            typealias Apply = @convention(c) (NSObject, Selector, NSObject, CALayer, Float) -> Void
            let apply = unsafeBitCast(method_getImplementation(method), to: Apply.self)
            applyState = { apply($0, update, $1, $2, Float($3)) }
        case "d":
            typealias Apply = @convention(c) (NSObject, Selector, NSObject, CALayer, Double) -> Void
            let apply = unsafeBitCast(method_getImplementation(method), to: Apply.self)
            applyState = { apply($0, update, $1, $2, $3) }
        default: return nil
        }

        let alloc = NSSelectorFromString("alloc")
        let initialize = NSSelectorFromString("initWithLayer:")
        guard let allocator = class_getClassMethod(stateClass, alloc),
              let initializer = class_getInstanceMethod(stateClass, initialize),
              method_getNumberOfArguments(initializer) == 3 else { return nil }
        typealias Allocate = @convention(c) (AnyObject, Selector) -> Unmanaged<NSObject>?
        typealias Initialize = @convention(c) (UnsafeMutableRawPointer, Selector, CALayer) -> Unmanaged<NSObject>?
        let allocate = unsafeBitCast(method_getImplementation(allocator), to: Allocate.self)
        let initializeState = unsafeBitCast(method_getImplementation(initializer), to: Initialize.self)
        guard let allocated = allocate(stateClass as AnyObject, alloc),
              let controller = initializeState(allocated.toOpaque(), initialize, root)?.takeRetainedValue()
        else { return nil }

        self.artwork = artwork
        self.package = package
        self.root = root
        self.nativeSize = root.bounds.size
        self.controller = controller
        self.applyState = applyState
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        layer.addSublayer(root)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        let scale = min(bounds.width / nativeSize.width, bounds.height / nativeSize.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        root.position = CGPoint(x: bounds.midX, y: bounds.midY)
        root.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
        CATransaction.commit()
    }

    func update(symbol: String) -> Bool {
        switch artwork {
        case .playPause:
            return setState(symbol == "pause.fill" ? "pause" : "play", animated: currentState != nil)
        case .skip:
            transform = CGAffineTransform(scaleX: symbol.hasPrefix("backward") ? -1 : 1, y: 1)
            return currentState != nil || setState("State 1", animated: false)
        }
    }

    func didActivate() {
        guard artwork == .skip, !UIAccessibility.isReduceMotionEnabled else { return }
        skipIndex = (skipIndex + 1) % 4
        _ = setState("State \(skipIndex + 1)", animated: true)
    }

    private func setState(_ name: String, animated: Bool) -> Bool {
        if currentState == name { return true }
        let lookup = NSSelectorFromString("stateWithName:")
        guard root.responds(to: lookup),
              let state = root.perform(lookup, with: name as NSString)?.takeUnretainedValue() as? NSObject
        else { return false }
        let animate = animated && !UIAccessibility.isReduceMotionEnabled
        CATransaction.begin()
        CATransaction.setDisableActions(!animate)
        applyState(controller, state, root, animate ? 1 : 0)
        if !animate {
            removeAnimations(from: root)
        }
        CATransaction.commit()
        currentState = name
        return true
    }

    private func removeAnimations(from layer: CALayer) {
        layer.removeAllAnimations()
        for child in layer.sublayers ?? [] { removeAnimations(from: child) }
    }
}

private struct MediaPlayerButton: UIViewRepresentable {
    let title: String
    let symbol: String
    let isEnabled: Bool
    var isSelected = false
    var value: String? = nil
    var transport: TransportArtwork? = nil
    var symbolSize: CGFloat? = nil
    let action: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let button = makePrivateMediaView("MPButton", as: UIButton.self)
        PlayerControlDiagnostics.record("MPButton", view: button)
        guard let button else { return UIView() }
        button.addTarget(context.coordinator, action: #selector(Coordinator.activate), for: .touchUpInside)
        if let transport {
            let animation = TransportArtworkView(transport)
            PlayerControlDiagnostics.record(transport.rawValue, view: animation)
            if let animation {
                animation.translatesAutoresizingMaskIntoConstraints = false
                button.addSubview(animation)
                let dimensions = symbolSize.map { size in
                    [animation.widthAnchor.constraint(equalToConstant: size),
                     animation.heightAnchor.constraint(equalToConstant: size)]
                } ?? [animation.widthAnchor.constraint(equalTo: button.widthAnchor),
                      animation.heightAnchor.constraint(equalTo: button.heightAnchor)]
                NSLayoutConstraint.activate([
                    animation.centerXAnchor.constraint(equalTo: button.centerXAnchor),
                    animation.centerYAnchor.constraint(equalTo: button.centerYAnchor),
                ] + dimensions)
                context.coordinator.transportDimensions = dimensions
                context.coordinator.transport = animation
            }
        }
        return button
    }

    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.action = action
        guard let button = view as? UIButton else { return }
        let animation = context.coordinator.transport
        if let symbolSize {
            for constraint in context.coordinator.transportDimensions {
                constraint.constant = symbolSize
            }
        }
        let mounted = animation?.update(symbol: symbol) == true
        animation?.isHidden = !mounted
        animation?.alpha = isEnabled ? 1 : 0.35
        if let transport {
            PlayerControlDiagnostics.recordTransport(transport.rawValue, mounted: mounted)
        }
        let configuration = symbolSize.map { UIImage.SymbolConfiguration(pointSize: $0) }
        button.setImage(mounted ? nil : UIImage(systemName: symbol, withConfiguration: configuration), for: .normal)
        button.tintColor = isSelected ? .systemIndigo : .label
        button.isEnabled = isEnabled
        button.isSelected = isSelected
        button.accessibilityLabel = title
        button.accessibilityValue = value
    }

    final class Coordinator: NSObject {
        var action: (() -> Void)?
        weak var transport: TransportArtworkView?
        var transportDimensions: [NSLayoutConstraint] = []

        @MainActor @objc func activate() {
            if transport?.isHidden == false { transport?.didActivate() }
            action?()
        }
    }
}

private struct PlayerProgressTrack: View {
    let position: Double
    let duration: Double
    let canSeek: Bool
    let onScrub: (Double) -> Void
    let onCommit: (Double) -> Void
    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let fraction = duration > 0 ? min(1, max(0, position / duration)) : 0
            ZStack(alignment: .leading) {
                Capsule().fill(Color(uiColor: .secondarySystemFill))
                Capsule().fill(Color(uiColor: .label))
                    .frame(width: width * CGFloat(fraction))
            }
            .frame(height: 7)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { if canSeek { onScrub(time(at: $0.location.x, width: width)) } }
                .onEnded { if canSeek { onCommit(time(at: $0.location.x, width: width)) } })
        }
        .frame(height: 44)
        .disabled(!canSeek)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("播放进度")
        .accessibilityAdjustableAction { direction in
            guard canSeek else { return }
            let step = min(10, duration)
            switch direction {
            case .increment: onCommit(min(duration, position + step))
            case .decrement: onCommit(max(0, position - step))
            @unknown default: break
            }
        }
    }

    private func time(at x: CGFloat, width: CGFloat) -> Double {
        guard width > 0 else { return 0 }
        let fraction = min(1, max(0, x / width))
        return duration * Double(layoutDirection == .rightToLeft ? 1 - fraction : fraction)
    }
}

private struct MediaPlayerVolumeSlider: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let slider = makePrivateMediaView("MPVolumeSlider", as: UISlider.self)
        PlayerControlDiagnostics.record("MPVolumeSlider", view: slider)
        guard let slider else { return UIView() }
        let configuration = UIImage.SymbolConfiguration(pointSize: 14)
        slider.minimumValueImage = UIImage(systemName: "speaker.fill", withConfiguration: configuration)
        slider.maximumValueImage = UIImage(systemName: "speaker.3.fill", withConfiguration: configuration)
        slider.accessibilityLabel = "音量"
        return slider
    }

    func updateUIView(_ view: UIView, context: Context) {}
}

private struct VialAudioRoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> RouteHost {
        let host = RouteHost(frame: .zero)
        let button = makePrivateMediaView("MPRouteButton", as: UIControl.self)
        PlayerControlDiagnostics.record("MPRouteButton", view: button)
        guard let button else { return host }

        let imageSelector = NSSelectorFromString("setAccessoryImage:")
        guard let setImage = VialPlayback.privateMethod(button, imageSelector, returns: ["v"], argument: ["@"]),
              let image = UIImage(systemName: "airplay.audio") else { return host }
        typealias ImageSetter = @convention(c) (AnyObject, Selector, AnyObject) -> Void
        unsafeBitCast(method_getImplementation(setImage), to: ImageSetter.self)(button, imageSelector, image)
        button.accessibilityLabel = "音频输出"
        button.accessibilityTraits.insert(.button)
        button.isEnabled = NSClassFromString("MPMediaControls") != nil
        button.addTarget(host, action: #selector(RouteHost.openRoutePicker), for: .touchUpInside)
        button.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(button)
        NSLayoutConstraint.activate([
            button.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            button.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            button.topAnchor.constraint(equalTo: host.topAnchor),
            button.bottomAnchor.constraint(equalTo: host.bottomAnchor),
        ])
        return host
    }

    func updateUIView(_ view: RouteHost, context: Context) {}

    final class RouteHost: UIView {
        private var mediaControls: NSObject?

        @objc func openRoutePicker() {
            guard window != nil else { return }
            if mediaControls == nil, let type = NSClassFromString("MPMediaControls") {
                let selector = NSSelectorFromString("new")
                guard let method = class_getClassMethod(type, selector) else { return }
                typealias Factory = @convention(c) (AnyObject, Selector) -> Unmanaged<AnyObject>?
                mediaControls = unsafeBitCast(method_getImplementation(method), to: Factory.self)(
                    type as AnyObject, selector
                )?.takeRetainedValue() as? NSObject
            }
            guard let mediaControls else { return }
            let sourceSelector = NSSelectorFromString("setSourceView:")
            let presentSelector = NSSelectorFromString("present")
            guard let setSource = VialPlayback.privateMethod(mediaControls, sourceSelector, returns: ["v"], argument: ["@"]),
                  let present = VialPlayback.privateMethod(mediaControls, presentSelector, returns: ["v"]) else { return }

            typealias SetSource = @convention(c) (AnyObject, Selector, AnyObject?) -> Void
            typealias Present = @convention(c) (AnyObject, Selector) -> Void
            let assignSource = unsafeBitCast(method_getImplementation(setSource), to: SetSource.self)
            // The picker retains the control. Its target does not retain this host.
            assignSource(mediaControls, sourceSelector, subviews.first)
            unsafeBitCast(method_getImplementation(present), to: Present.self)(mediaControls, presentSelector)
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window == nil, let mediaControls else { return }
            let sourceSelector = NSSelectorFromString("setSourceView:")
            if let source = VialPlayback.privateMethod(mediaControls, sourceSelector, returns: ["v"], argument: ["@"]) {
                typealias SetSource = @convention(c) (AnyObject, Selector, AnyObject?) -> Void
                unsafeBitCast(method_getImplementation(source), to: SetSource.self)(mediaControls, sourceSelector, nil)
            }
            self.mediaControls = nil
        }
    }
}

@MainActor
private enum PlayerArtworkStyle {
    static let symbolScale: CGFloat = 0.46
    static let symbolWeight = UIImage.SymbolWeight(rawValue: 3) ?? .light

    static func placeholderSymbol() -> UIImage? {
        let selector = NSSelectorFromString("_systemImageNamed:")
        if let method = class_getClassMethod(UIImage.self, selector) {
            typealias Lookup = @convention(c) (AnyObject, Selector, NSString) -> Unmanaged<UIImage>?
            let lookup = unsafeBitCast(method_getImplementation(method), to: Lookup.self)
            if let image = lookup(UIImage.self, selector, "music" as NSString)?.takeUnretainedValue() {
                return image
            }
        }
        return UIImage(systemName: "music")
    }
}

private struct PlayerArtworkPlaceholder: View {
    let side: CGFloat
    let image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Color(uiColor: .secondarySystemFill)
                if let symbol = PlayerArtworkStyle.placeholderSymbol() {
                    let configuration = UIImage.SymbolConfiguration(
                        pointSize: max(1, side * PlayerArtworkStyle.symbolScale), weight: PlayerArtworkStyle.symbolWeight
                    )
                    Image(uiImage: symbol.applyingSymbolConfiguration(configuration) ?? symbol)
                        .renderingMode(.template)
                        .foregroundStyle(Color(uiColor: .secondaryLabel))
                }
            }
        }
        .frame(width: side, height: side)
        .clipShape(.rect(cornerRadius: side * 7 / 32))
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
        case .home:
            HomeTextEditor()
        case .discover, .radio, .library:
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

private struct HomeTextEditor: View {
    @AppStorage("home.text.value") private var text = ""
    @AppStorage("home.text.typeface") private var typeface = Typeface.standard
    @AppStorage("home.text.size") private var size = 24.0
    @AppStorage("home.text.trackingTenths") private var trackingTenths = 0
    @AppStorage("home.text.weight") private var weight = Weight.regular
    @AppStorage("home.text.customWeight") private var customWeight = 450
    @AppStorage("home.text.ink") private var ink = Ink.primary
    @AppStorage("home.text.customInk") private var customInk = "#3468C0"
    @AppStorage("home.text.background") private var background = TextBackground.secondaryGrouped

    private var tracking: Double { Double(trackingTenths) / 10 }

    private var editorFont: Font {
        guard weight == .custom else {
            return .system(size: CGFloat(size), weight: weight.value, design: typeface.design)
        }
        let weights: [UIFont.Weight] = [.ultraLight, .thin, .light, .regular, .medium,
                                       .semibold, .bold, .heavy, .black]
        let index = Double(min(900, max(100, customWeight)) - 100) / 100
        let lower = Int(index)
        let low = weights[lower].rawValue
        let high = weights[min(lower + 1, weights.count - 1)].rawValue
        let rawWeight = low + (high - low) * CGFloat(index - Double(lower))
        let font = UIFont.systemFont(ofSize: CGFloat(size), weight: UIFont.Weight(rawValue: rawWeight))
        let descriptor = font.fontDescriptor.withDesign(typeface.uiDesign) ?? font.fontDescriptor
        return Font(UIFont(descriptor: descriptor, size: CGFloat(size)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            TextField("输入文字", text: $text, axis: .vertical)
                .font(editorFont)
                .tracking(CGFloat(tracking))
                .foregroundStyle(ink == .custom ? VialHeaderTint.color(customInk) : Color(uiColor: ink.color))
                .padding(12)
                .frame(maxWidth: .infinity, minHeight: 120, alignment: .topLeading)
                .background(Color(uiColor: background.color), in: .rect(cornerRadius: 8))
                .accessibilityLabel("主页文字")

            VStack(spacing: 8) {
                styleMenu("字体", icon: "textformat", selection: $typeface, options: Typeface.allCases)
                HStack {
                    ManualStyleInput(title: "字号（pt）", value: number(size), keyboard: .decimalPad) { input in
                        guard let value = parseNumber(input), (10...72).contains(value) else { return }
                        size = (value * 2).rounded() / 2
                    }
                    Stepper("字号", value: $size, in: 10...72, step: 0.5).labelsHidden()
                }
                HStack {
                    ManualStyleInput(title: "字距（pt）", value: number(tracking), keyboard: .numbersAndPunctuation) { input in
                        guard let value = parseNumber(input), (-3...10).contains(value) else { return }
                        trackingTenths = Int((value * 10).rounded())
                    }
                    Stepper("字距", value: $trackingTenths, in: -30...100).labelsHidden()
                }
                styleMenu("字重", icon: "bold", selection: $weight, options: Weight.allCases)
                if weight == .custom {
                    ManualStyleInput(title: "自定义字重（100–900）", value: String(customWeight), keyboard: .numberPad) { input in
                        guard let value = Int(input), (100...900).contains(value) else { return }
                        customWeight = value
                    }
                }
                styleMenu("文字颜色", icon: "paintpalette", selection: $ink, options: Ink.allCases)
                if ink == .custom {
                    ColorPicker("自定义文字颜色", selection: VialHeaderTint.binding($customInk), supportsOpacity: false)
                    ManualStyleInput(title: "HEX 色值", value: customInk, keyboard: .asciiCapable) { input in
                        let hex = input.hasPrefix("#") ? String(input.dropFirst()) : input
                        guard hex.utf8.count == 6,
                              hex.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) })
                        else { return }
                        customInk = "#" + hex.uppercased()
                    }
                }
                styleMenu("背景颜色", icon: "paintbrush", selection: $background, options: TextBackground.allCases)
            }
            .font(.subheadline)
        }
    }

    private func number(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...1)))
    }

    private func parseNumber(_ input: String) -> Double? {
        Double(input.replacingOccurrences(of: Locale.current.decimalSeparator ?? ".", with: "."))
    }

    private func styleMenu<Value: Hashable & RawRepresentable>(
        _ title: String, icon: String, selection: Binding<Value>, options: [Value]
    ) -> some View where Value.RawValue == String {
        Menu {
            Picker(title, selection: selection) {
                ForEach(options, id: \.self) { Text($0.rawValue).tag($0) }
            }
        } label: {
            HStack {
                Label(title, systemImage: icon)
                Spacer(minLength: 8)
                Text(selection.wrappedValue.rawValue)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 28)
        }
        .menuIndicator(.hidden)
        .buttonStyle(.glass)
        .accessibilityLabel(title)
        .accessibilityValue(selection.wrappedValue.rawValue)
    }

    private enum Typeface: String, CaseIterable {
        case standard = "系统默认"
        case rounded = "圆体"
        case serif = "衬线"
        case monospaced = "等宽"

        var design: Font.Design {
            switch self {
            case .standard: .default
            case .rounded: .rounded
            case .serif: .serif
            case .monospaced: .monospaced
            }
        }

        var uiDesign: UIFontDescriptor.SystemDesign {
            switch self {
            case .standard: .default
            case .rounded: .rounded
            case .serif: .serif
            case .monospaced: .monospaced
            }
        }
    }

    private enum Weight: String, CaseIterable {
        case light = "细体"
        case regular = "常规"
        case medium = "中等"
        case semibold = "半粗"
        case bold = "粗体"
        case heavy = "特粗"
        case custom = "自定义"

        var value: Font.Weight {
            switch self {
            case .light: .light
            case .regular, .custom: .regular
            case .medium: .medium
            case .semibold: .semibold
            case .bold: .bold
            case .heavy: .heavy
            }
        }
    }

    private enum Ink: String, CaseIterable {
        case primary = "主要文字"
        case secondary = "次要文字"
        case link = "链接"
        case blue = "系统蓝"
        case green = "系统绿"
        case red = "系统红"
        case purple = "系统紫"
        case custom = "自定义"

        var color: UIColor {
            switch self {
            case .primary, .custom: .label
            case .secondary: .secondaryLabel
            case .link: .link
            case .blue: .systemBlue
            case .green: .systemGreen
            case .red: .systemRed
            case .purple: .systemPurple
            }
        }
    }

    private enum TextBackground: String, CaseIterable {
        case secondaryGrouped = "分组内容背景"
        case standard = "系统背景"
        case secondary = "次级背景"
        case tertiary = "三级背景"
        case fill = "系统填充"
        case clear = "透明"

        var color: UIColor {
            switch self {
            case .secondaryGrouped: .secondarySystemGroupedBackground
            case .standard: .systemBackground
            case .secondary: .secondarySystemBackground
            case .tertiary: .tertiarySystemBackground
            case .fill: .systemFill
            case .clear: .clear
            }
        }
    }
}

private struct ManualStyleInput: View {
    let title: String
    let value: String
    let keyboard: UIKeyboardType
    let update: (String) -> Void
    @State private var draft = ""
    @FocusState private var isEditing: Bool

    var body: some View {
        HStack {
            Text(title)
            Spacer(minLength: 8)
            TextField(title, text: Binding(
                get: { isEditing ? draft : value },
                set: { draft = $0; update($0) }
            ))
            .labelsHidden()
            .multilineTextAlignment(.trailing)
            .keyboardType(keyboard)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .textFieldStyle(.roundedBorder)
            .frame(width: 88)
            .focused($isEditing)
            .onChange(of: isEditing) { _, focused in
                if focused { draft = value }
            }
            .onSubmit { isEditing = false }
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
    private weak var sourceArtwork: UIView?
    private let playback: VialPlayback
    private let panel = UIView()
    private let backdrop = UIView()
    private let backdropImage = UIImageView()
    private let backdropShade = UIView()
    private let dimmingView = UIView()
    private static let backdropContext = CIContext()
    private weak var backdropArtwork: UIImage?
    private let artwork = UIView()
    private let symbol = UIImageView()
    private var showsArtworkImage = false
    private var content: UIHostingController<VialPlayerView>?
    private var animator: UIViewPropertyAnimator?
    private var opened = false
    private var didAnimateOpening = false
    private var openingSettings: PlayerTransitionSettings?
    private var closing = false
    private var isDragging = false
    private var lastLayoutSize: CGSize = .zero
    private var lastSafeAreaInsets: UIEdgeInsets = .zero

    init(source: UIView, sourceArtwork: UIView?, playback: VialPlayback) {
        self.source = source
        self.sourceArtwork = sourceArtwork
        self.playback = playback
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        overrideUserInterfaceStyle = source.traitCollection.accessibilityContrast == .high ? .unspecified : .dark
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.accessibilityViewIsModal = true
        panel.backgroundColor = .clear
        panel.clipsToBounds = true
        panel.layer.cornerCurve = .continuous
        backdrop.isUserInteractionEnabled = false
        backdrop.backgroundColor = UIColor.systemBackground.resolvedColor(with: source?.traitCollection ?? traitCollection)
        backdropImage.contentMode = .scaleAspectFill
        backdrop.clipsToBounds = true
        backdrop.layer.cornerCurve = .continuous
        backdropShade.backgroundColor = UIColor.black.withAlphaComponent(0.44)
        backdropImage.addSubview(backdropShade)
        backdrop.addSubview(backdropImage)
        view.addSubview(backdrop)
        dimmingView.isUserInteractionEnabled = false
        dimmingView.backgroundColor = UIColor.black.withAlphaComponent(0.12)
        view.addSubview(dimmingView)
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
        setArtwork(playback.artwork)
        let settings = PlayerTransitionSettings(opening: true)
        if !UIAccessibility.isReduceMotionEnabled, settings.effect != .none {
            openingSettings = settings
        }
        layoutPanel()
        prepareOpeningAppearance()
        lastLayoutSize = view.bounds.size
        lastSafeAreaInsets = view.safeAreaInsets
    }

    private func prepareOpeningAppearance() {
        guard let settings = openingSettings else { return }
        backdropImage.alpha = 0
        switch settings.effect {
        case .none:
            break
        case .fade:
            panel.alpha = 0
            backdrop.alpha = 0
            dimmingView.alpha = 0
        case .slide:
            movePanel(by: view.bounds.height)
            dimmingView.alpha = 0
        case .morph:
            let target = miniPlayerFrame
            panel.clipsToBounds = false
            setCollapsedAppearance()
            setBackdropFrame(target, radius: target.height / 2)
            dimmingView.alpha = 0
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !didAnimateOpening else { return }
        didAnimateOpening = true
        guard let settings = openingSettings else { return }
        openingSettings = nil
        switch settings.effect {
        case .none:
            backdropImage.alpha = 1
            return
        case .fade:
            animate(settings, {
                self.panel.alpha = 1
                self.backdrop.alpha = 1
                self.backdropImage.alpha = 1
                self.dimmingView.alpha = 1
            })
            return
        case .slide:
            animate(settings, {
                self.movePanel(by: 0)
                self.backdropImage.alpha = 1
                self.dimmingView.alpha = 1
            })
            return
        case .morph:
            break
        }
        let compact = playback.hasTrack && !playback.isPlaying
        animate(settings, {
            self.movePanel(by: 0)
            self.backdropImage.alpha = 1
            self.dimmingView.alpha = 1
            self.content?.view.alpha = 1
            self.artwork.alpha = 1
            self.setArtworkScale(compact: compact, animated: false)
            self.artwork.layer.cornerRadius = self.expandedArtworkRadius
        }, completion: { [weak self] in
            guard let self else { return }
            self.panel.clipsToBounds = true
            self.setArtworkScale(compact: self.playback.hasTrack && !self.playback.isPlaying, animated: false)
        })
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard opened, animator == nil, !closing, !isDragging,
              lastLayoutSize != view.bounds.size || lastSafeAreaInsets != view.safeAreaInsets else { return }
        lastLayoutSize = view.bounds.size
        lastSafeAreaInsets = view.safeAreaInsets
        content?.rootView = playerContent
        layoutPanel()
        prepareOpeningAppearance()
    }


    private var panelSafeArea: EdgeInsets {
        let insets = view.safeAreaInsets
        let isRTL = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
        return EdgeInsets(top: insets.top, leading: isRTL ? insets.right : insets.left,
                          bottom: insets.bottom, trailing: isRTL ? insets.left : insets.right)
    }

    private var expandedArtworkSide: CGFloat {
        VialPlayerLayout(size: view.bounds.size, safeArea: panelSafeArea).artworkSide
    }

    private var playerContent: VialPlayerView {
        VialPlayerView(
            playback: playback,
            dismiss: { [weak self] in self?.closePlayer() },
            artworkHeight: expandedArtworkSide + 48,
            updateArtwork: { [weak self] artwork in self?.setArtwork(artwork) },
            updateArtworkScale: { [weak self] compact, animated in
                self?.setArtworkScale(compact: compact, animated: animated)
            },
            updateQueueVisibility: { [weak self] visible in
                self?.artwork.isHidden = visible
            },
            panelSafeArea: panelSafeArea
        )
    }

    private func setArtwork(_ image: UIImage?) {
        if backdropArtwork !== image {
            backdropArtwork = image
            backdropImage.image = image.flatMap { Self.blurredBackdrop($0) }
        }
        backdropShade.isHidden = backdropImage.image == nil
        showsArtworkImage = image != nil
        artwork.backgroundColor = image == nil ? .secondarySystemFill : .clear
        symbol.image = image ?? PlayerArtworkStyle.placeholderSymbol()?.withRenderingMode(.alwaysTemplate)
        if showsArtworkImage { symbol.preferredSymbolConfiguration = nil }
        artwork.accessibilityLabel = image == nil ? "封面占位" : "歌曲封面"
        symbol.contentMode = image == nil ? .scaleAspectFit : .scaleAspectFill
        layoutArtworkImage(side: artwork.bounds.width)
    }

    private static func blurredBackdrop(_ image: UIImage) -> UIImage? {
        guard image.size.width > 0, image.size.height > 0 else { return nil }
        let factor = 128 / max(image.size.width, image.size.height)
        let size = CGSize(width: max(1, image.size.width * factor),
                          height: max(1, image.size.height * factor))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let thumbnail = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        guard let cgImage = thumbnail.cgImage else { return nil }
        let input = CIImage(cgImage: cgImage)
        let blurred = input.clampedToExtent().applyingGaussianBlur(sigma: 12).cropped(to: input.extent)
        return backdropContext.createCGImage(blurred, from: input.extent).map { UIImage(cgImage: $0) }
    }

    private func layoutArtworkImage(side: CGFloat) {
        if showsArtworkImage {
            symbol.frame = artwork.bounds
        } else {
            let pointSize = side * PlayerArtworkStyle.symbolScale
            symbol.preferredSymbolConfiguration = UIImage.SymbolConfiguration(
                pointSize: max(1, pointSize), weight: PlayerArtworkStyle.symbolWeight
            )
            let size = symbol.sizeThatFits(artwork.bounds.size)
            symbol.frame = CGRect(x: (side - size.width) / 2, y: (side - size.height) / 2,
                                  width: size.width, height: size.height)
        }
    }

    private func layoutPanel() {
        panel.transform = .identity
        panel.frame = view.bounds
        dimmingView.frame = view.bounds
        panel.layer.cornerRadius = 0
        setBackdropFrame(panel.frame, radius: 0)
        content?.view.frame = panel.bounds
        content?.view.alpha = 1

        let side = expandedArtworkSide
        artwork.transform = .identity
        artwork.frame = CGRect(x: (panel.bounds.width - side) / 2, y: view.safeAreaInsets.top + 48,
                               width: side, height: side)
        artwork.layer.cornerRadius = expandedArtworkRadius
        layoutArtworkImage(side: side)
        setArtworkScale(compact: playback.hasTrack && !playback.isPlaying, animated: false)
    }

    private func setArtworkScale(compact: Bool, animated: Bool) {
        let scale: CGFloat = compact ? 0.82 : 1
        let transform = CGAffineTransform(scaleX: scale, y: scale)
        guard artwork.transform != transform else { return }
        if animated && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: 0.3, delay: 0,
                           options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.artwork.transform = transform
            }
        } else {
            artwork.transform = transform
        }
    }

    private var dragCornerRadius: CGFloat { min(32, panel.bounds.width * 0.08) }
    private var expandedArtworkRadius: CGFloat { traitCollection.horizontalSizeClass == .regular ? 7 : 5.5 }

    private var miniPlayerFrame: CGRect {
        guard let source, source.window != nil else { return .zero }
        return view.convert(source.bounds, from: source)
    }

    private func setCollapsedAppearance() {
        content?.view.alpha = 0
        guard let sourceArtwork, sourceArtwork.window != nil, artwork.bounds.width > 0 else {
            artwork.alpha = 0
            return
        }
        let target = view.convert(sourceArtwork.bounds, from: sourceArtwork)
        guard !target.isEmpty else {
            artwork.alpha = 0
            return
        }
        let scale = target.width / artwork.bounds.width
        artwork.transform = CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
                                              tx: target.midX - artwork.center.x,
                                              ty: target.midY - artwork.center.y)
        artwork.layer.cornerRadius = artwork.bounds.width * 7 / 32
    }

    private func movePanel(by offset: CGFloat) {
        panel.transform = CGAffineTransform(translationX: 0, y: offset)
        panel.layer.cornerRadius = dragCornerRadius * min(1, offset / 24)
        setBackdropFrame(panel.frame, radius: panel.layer.cornerRadius)
    }

    private func setBackdropFrame(_ frame: CGRect, radius: CGFloat) {
        backdrop.frame = frame
        backdrop.layer.cornerRadius = radius
        backdropImage.frame = backdrop.bounds
        backdropShade.frame = backdropImage.bounds
    }


    private func animate(_ settings: PlayerTransitionSettings?,
                         _ changes: @escaping () -> Void,
                         finalQuarter: (() -> Void)? = nil,
                         momentumLayers: [CALayer] = [],
                         completion: (() -> Void)? = nil) {
        let duration = Double(settings?.milliseconds ?? 350) / 1000
        if UIAccessibility.isReduceMotionEnabled || duration <= 0 {
            changes()
            finalQuarter?()
            completion?()
            return
        }
        let curve = settings?.curve ?? .spring
        let animation = curve == .spring
            ? UIViewPropertyAnimator(duration: duration, dampingRatio: 0.87, animations: changes)
            : UIViewPropertyAnimator(duration: duration, curve: curve.timing, animations: changes)
        if let finalQuarter {
            animation.addAnimations(finalQuarter, delayFactor: 0.75)
        }
        animation.addCompletion { [weak self] _ in
            self?.animator = nil
            completion?()
        }
        animator = animation
        animation.startAnimation()
        if curve == .easeOutWithMomentum {
            for layer in momentumLayers {
                let dip = CAKeyframeAnimation(keyPath: "position.y")
                dip.isAdditive = true
                dip.values = [0, 0, 8, 0]
                dip.keyTimes = [0, 0.70, 0.87, 1]
                dip.timingFunctions = [
                    CAMediaTimingFunction(name: .linear),
                    CAMediaTimingFunction(name: .easeIn),
                    CAMediaTimingFunction(name: .easeOut),
                ]
                dip.duration = duration
                layer.add(dip, forKey: "playerClosingMomentum")
            }
        }
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard animator == nil, !closing, let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
        let velocity = pan.velocity(in: view)
        let dragLimit = artwork.isHidden ? view.safeAreaInsets.top + 44 : artwork.frame.maxY
        return velocity.y > abs(velocity.x) && pan.location(in: panel).y < dragLimit
    }

    @objc private func drag(_ pan: UIPanGestureRecognizer) {
        let offset = max(0, pan.translation(in: view).y)
        switch pan.state {
        case .began:
            isDragging = true
            updateDismissalDrag(offset)
        case .changed:
            updateDismissalDrag(offset)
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

    private func updateDismissalDrag(_ offset: CGFloat) {
        let effect = PlayerTransitionSettings(opening: false).effect
        if effect == .morph {
            let radius = dragCornerRadius * min(1, offset / 24)
            setBackdropFrame(view.bounds.offsetBy(dx: 0, dy: offset), radius: radius)
            let scale: CGFloat = playback.hasTrack && !playback.isPlaying ? 0.82 : 1
            artwork.transform = CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: 0, ty: offset)
        } else {
            movePanel(by: offset)
        }
    }

    private func bounceBack() {
        animate(nil, {
            self.movePanel(by: 0)
            self.setArtworkScale(compact: self.playback.hasTrack && !self.playback.isPlaying, animated: false)
        })
    }

    private func closePlayer() {
        guard animator == nil, !closing else { return }
        closing = true
        let settings = PlayerTransitionSettings(opening: false)
        let finish: () -> Void = { [weak self] in
            self?.dismiss(animated: false)
        }
        switch settings.effect {
        case .none:
            finish()
            return
        case .fade:
            animate(settings, {
                self.panel.alpha = 0
                self.backdrop.alpha = 0
                self.backdropImage.alpha = 0
                self.dimmingView.alpha = 0
            }, completion: finish)
            return
        case .slide:
            animate(settings, {
                self.movePanel(by: self.view.bounds.height)
                self.backdropImage.alpha = 0
                self.dimmingView.alpha = 0
            }, completion: finish)
            return
        case .morph:
            break
        }
        let target = miniPlayerFrame
        guard !target.isEmpty else {
            animate(settings, {
                self.panel.alpha = 0
                self.backdrop.alpha = 0
                self.backdropImage.alpha = 0
                self.dimmingView.alpha = 0
            }, completion: finish)
            return
        }
        panel.clipsToBounds = false
        animate(settings, {
            self.setBackdropFrame(target, radius: target.height / 2)
            self.backdropImage.alpha = 0
            self.setCollapsedAppearance()
            self.dimmingView.alpha = 0
        }, finalQuarter: {
            self.backdrop.alpha = 0
        }, momentumLayers: [backdrop.layer, artwork.layer], completion: finish)
    }

    override func accessibilityPerformEscape() -> Bool {
        closePlayer()
        return true
    }
}

private struct PlayerTransitionDebugControls: View {
    let title: String
    var settings: PlayerTransitionSettings

    var body: some View {
        DisclosureGroup(title) {
            Picker("效果", selection: settings.$effect) {
                ForEach(PlayerTransitionEffect.allCases, id: \.self) { effect in
                    Text(effect.title).tag(effect)
                }
            }
            Stepper("时长 \(settings.milliseconds) ms", value: settings.$milliseconds,
                    in: 50...2000, step: 25)
                .disabled(settings.effect == .none)
            Picker("曲线", selection: settings.$curve) {
                ForEach(PlayerTransitionCurve.allCases, id: \.self) { curve in
                    Text(curve.title).tag(curve)
                }
            }
            .disabled(settings.effect == .none)
            Button("恢复默认值", systemImage: "arrow.counterclockwise") { settings.reset() }
        }
    }
}

private struct VialDebugSettingsView: View {
    @AppStorage("debug.playerPreview") private var playerPreview = PlayerPreview.system
    @State private var playerControlReport: String?
    @State private var libraryAuthorization = MPMediaLibrary.authorizationStatus()
    private var miniButtons = MiniPlayerButtonSettings()
    private var grabberSettings = PlayerGrabberSettings()
    @ObservedObject private var layout = VialHeaderSettings.shared
    @AppStorage("debug.header.lightTint") private var lightTint = "#FFFFFF"
    @AppStorage("debug.header.darkTint") private var darkTint = "#000000"

    var body: some View {
        Form {
            Section {
                Picker("播放器预览", selection: $playerPreview) {
                    ForEach(PlayerPreview.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                Button("检查播放器控件", systemImage: "waveform") {
                    playerControlReport = PlayerControlDiagnostics.report()
                }
                #if DEBUG
                Button("扫描 Music 全部直接依赖", systemImage: "magnifyingglass") {
                    playerControlReport = PlayerControlDiagnostics.probeFrameworks()
                }
                #endif
                if let playerControlReport {
                    Text(verbatim: playerControlReport)
                        .font(.footnote.monospaced())
                        .textSelection(.enabled)
                }
            }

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
                DisclosureGroup("迷你播放器按钮") {
                    Stepper("播放按钮边长 \(miniButtons.playSize) pt", value: miniButtons.$playSize, in: 24...64)
                    Stepper("播放图标 \(miniButtons.playIcon) pt", value: miniButtons.$playIcon, in: 10...44)
                    Stepper("下一首按钮边长 \(miniButtons.nextSize) pt", value: miniButtons.$nextSize, in: 24...64)
                    Stepper("下一首图标 \(miniButtons.nextIcon) pt", value: miniButtons.$nextIcon, in: 10...44)
                    Stepper("标题与按钮间距 \(miniButtons.leading) pt", value: miniButtons.$leading, in: 0...24)
                    Stepper("按钮间距 \(miniButtons.spacing) pt", value: miniButtons.$spacing, in: 0...24)
                    Stepper("按钮右边距 \(miniButtons.trailing) pt", value: miniButtons.$trailing, in: 0...32)
                    Button("恢复默认值", systemImage: "arrow.counterclockwise") {
                        miniButtons.reset()
                    }
                }
            }

            Section {
                PlayerTransitionDebugControls(title: "展开动画", settings: .init(opening: true))
                PlayerTransitionDebugControls(title: "收起动画", settings: .init(opening: false))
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
