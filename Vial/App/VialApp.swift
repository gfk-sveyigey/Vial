import SwiftUI
import UIKit
#if DEBUG
import Darwin
import MediaPlayer
import ObjectiveC
#endif

@main
struct VialApp: App {
    var body: some Scene {
        WindowGroup {
            VialRootPage()
                .tint(Color.accentColor)
        }
    }
}

private struct VialRootPage: View {
    @State private var isShowingDebugSheet = false

    var body: some View {
        VialHeaderScrollView(title: "Vial", showDebug: { isShowingDebugSheet = true }) {
            EmptyView()
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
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
}

#if DEBUG
private struct PlayerTransitionPrototype: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> DemoController { DemoController() }

    func updateUIViewController(_ controller: DemoController, context: Context) {}

    final class DemoController: UIViewController {
        private let miniPlayer = UIButton(type: .system)

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .systemGroupedBackground
            var configuration = UIButton.Configuration.filled()
            configuration.title = "展开测试播放器"
            configuration.image = UIImage(systemName: "waveform")
            configuration.imagePadding = 12
            configuration.cornerStyle = .large
            configuration.baseBackgroundColor = .systemIndigo
            miniPlayer.configuration = configuration
            miniPlayer.addTarget(self, action: #selector(openPlayer), for: .touchUpInside)
            miniPlayer.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(miniPlayer)
            let area = view.safeAreaLayoutGuide
            NSLayoutConstraint.activate([
                miniPlayer.leadingAnchor.constraint(equalTo: area.leadingAnchor, constant: 20),
                miniPlayer.trailingAnchor.constraint(equalTo: area.trailingAnchor, constant: -20),
                miniPlayer.bottomAnchor.constraint(equalTo: area.bottomAnchor, constant: -20),
                miniPlayer.heightAnchor.constraint(equalToConstant: 58)
            ])
        }

        @objc private func openPlayer() {
            guard presentedViewController == nil else { return }
            let player = PanelController(source: miniPlayer)
            present(player, animated: false)
        }
    }

    final class PanelController: UIViewController, UIGestureRecognizerDelegate {
        private weak var source: UIView?
        private let panel = UIView()
        private let artwork = UIImageView(image: UIImage(systemName: "waveform"))
        private let close = UIButton(type: .system)
        private var animator: UIViewPropertyAnimator?
        private var opened = false
        private var closing = false

        init(source: UIView) {
            self.source = source
            super.init(nibName: nil, bundle: nil)
            modalPresentationStyle = .overFullScreen
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .clear
            view.accessibilityViewIsModal = true
            panel.backgroundColor = .systemIndigo
            panel.clipsToBounds = true
            view.addSubview(panel)
            artwork.contentMode = .scaleAspectFit
            artwork.tintColor = .white
            artwork.backgroundColor = .white.withAlphaComponent(0.18)
            artwork.clipsToBounds = true
            panel.addSubview(artwork)
            var configuration = UIButton.Configuration.tinted()
            configuration.image = UIImage(systemName: "chevron.down")
            configuration.baseForegroundColor = .white
            close.configuration = configuration
            close.accessibilityLabel = "收起播放器"
            close.addTarget(self, action: #selector(closePlayer), for: .touchUpInside)
            panel.addSubview(close)
            let pan = UIPanGestureRecognizer(target: self, action: #selector(drag(_:)))
            pan.delegate = self
            panel.addGestureRecognizer(pan)
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard !opened else { return }
            opened = true
            layoutPanel(expanded: false)
            source?.alpha = 0
            animatePanel(expanded: true)
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            if !opened { layoutPanel(expanded: false) }
        }

        private func layoutPanel(expanded: Bool) {
            let sourceFrame = source.map { view.convert($0.bounds, from: $0) } ?? view.bounds
            panel.frame = expanded ? view.bounds : sourceFrame
            panel.layer.cornerRadius = expanded ? 0 : 16
            let available = panel.bounds.width - 48
            let side = expanded ? max(1, min(available, panel.bounds.height * 0.44)) : 24
            let x = expanded ? (panel.bounds.width - side) / 2 : 16
            let y = expanded ? view.safeAreaInsets.top + 90 : (panel.bounds.height - side) / 2
            artwork.frame = CGRect(x: x, y: y, width: side, height: side)
            artwork.layer.cornerRadius = expanded ? 24 : 6
            close.frame = CGRect(x: panel.bounds.width - 64, y: view.safeAreaInsets.top + 12, width: 48, height: 44)
            close.alpha = expanded ? 1 : 0
        }

        private func animatePanel(expanded: Bool) {
            let duration: TimeInterval = UIAccessibility.isReduceMotionEnabled ? 0 : 0.35
            let animator = UIViewPropertyAnimator(duration: duration, dampingRatio: 0.87) { [weak self] in
                self?.layoutPanel(expanded: expanded)
            }
            animator.addCompletion { [weak self] _ in
                guard let self else { return }
                self.animator = nil
                if !expanded {
                    self.source?.alpha = 1
                    self.dismiss(animated: false)
                }
            }
            self.animator = animator
            animator.startAnimation()
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard animator == nil, !closing, let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: view)
            return velocity.y > abs(velocity.x)
        }

        @objc private func drag(_ pan: UIPanGestureRecognizer) {
            let offset = max(0, pan.translation(in: view).y)
            switch pan.state {
            case .changed:
                panel.frame.origin.y = offset
            case .ended:
                let projected = offset + max(0, pan.velocity(in: view).y) * 0.2
                if projected > view.bounds.height * 0.4 { closePlayer() }
                else { animatePanel(expanded: true) }
            case .cancelled, .failed:
                animatePanel(expanded: true)
            default:
                break
            }
        }

        @objc private func closePlayer() {
            guard animator == nil, !closing else { return }
            closing = true
            animatePanel(expanded: false)
        }

        override func accessibilityPerformEscape() -> Bool {
            closePlayer()
            return true
        }
    }
}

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
    #endif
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
            NavigationLink("播放器转场测试") {
                PlayerTransitionPrototype()
                    .navigationTitle("播放器转场测试")
                    .navigationBarTitleDisplayMode(.inline)
            }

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
            }
            #endif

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
