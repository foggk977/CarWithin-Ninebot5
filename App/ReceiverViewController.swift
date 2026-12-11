import UIKit
import CoreLocation
import AVFoundation
import Combine
import NetworkExtension
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// CarWithin — 精简版主界面。
/// 输出仅保留「浏览器」（本机预览/局域网投屏）与「九号 5 寸」仪表。
/// 保留功能：BMS 电池卡片、九号蓝牙配对/自动唤醒、实时活动、HTTPS、Wi-Fi 预设与全部通用设置。
final class ReceiverViewController: UIViewController, UINavigationControllerDelegate,
                                    UIDocumentPickerDelegate, PHPickerViewControllerDelegate,
                                    CLLocationManagerDelegate, UIAdaptivePresentationControllerDelegate {
    private let receiver = NativeReceiver()
    private let antBMS = ANTBMSController()
    private let bluetooth = BLEBootstrap()
    private let sameDevice = SameDeviceProbe()
    private let controlBrowser = CarPlayControlBrowser()
    private let receiverBrowser = TDSCarKitReceiverBrowser()

    private let receiverPicker = UIButton(type: .system)
    private var remoteTarget: TDSCarKitReceiverBrowser.Target?
    private let modeControl = UISegmentedControl(items: [CWL("接收其他设备"), CWL("本机 CarPlay"), CWL("投送到 iPad")])
    private let nameField = UITextField()
    private let ipField = UITextField()
    private let ssidField = UITextField()
    private let passwordField = UITextField()
    private var passwordLoadedForSSID: String?
    private let channelField = UITextField()
    private let openNetworkSwitch = UISwitch()

    private enum SoundOutput: Int, CaseIterable {
        case carWithin, phone, browser
        var title: String {
            switch self {
            case .carWithin: return CWL("接收设备播放")
            case .phone: return CWL("iPhone 输出")
            case .browser: return CWL("Wi-Fi 伴音")
            }
        }
        var explanation: String {
            switch self {
            case .carWithin: return CWL("声音由接收 CarPlay 的设备播放。")
            case .phone: return CWL("声音由 iPhone 本机或蓝牙耳机播放。")
            case .browser: return CWL("声音通过 Wi-Fi 送到浏览器接收页。")
            }
        }
    }
    private var selectedSoundOutput: SoundOutput = {
        UserDefaults.standard.object(forKey: "soundOutput") as? Int
            .flatMap(SoundOutput.init(rawValue:)) ?? .phone
    }()
    private var receivesAudioFromAnotherDevice: Bool { modeControl.selectedSegmentIndex == 0 }
    private var soundOutput: SoundOutput {
        if receivesAudioFromAnotherDevice { return .carWithin }
        if outputMode == .browser && videoOutputSwitch.isOn { return selectedSoundOutput }
        return .phone
    }

    private let videoOutputSwitch = UISwitch()
    private let videoOutputPortField = UITextField()
    private let secureVideoOutputPortField = UITextField()
    private let httpsMode = ChoiceMenu(items: [CWL("本地 IP"), "sslip.io", "DuckDNS"])
    private let httpsDomainField = UITextField()
    private let httpsTokenField = UITextField()
    private let httpsStatus = StatusLabel()
    private let portStatus = StatusLabel()
    private let pictureInPictureButton = UIButton(type: .system)
    private let driveControl = ChoiceMenu(items: [CWL("左舵"), CWL("右舵")])
    private let networkSummary = UILabel()
    private let locationManager = CLLocationManager()
    private var awaitingNetworkPermission = false

    private weak var settingsNavigation: UINavigationController?

    private let orientationControl = ChoiceMenu(items: [CWL("横屏"), CWL("竖屏")])
    private let wifiPathMonitor = NWPathMonitor(requiredInterfaceType: .wifi)
    private var networkStartupTask: Task<Void, Never>?
    private var waitingForNetwork = false
    private var networkRestartCount = 0
    private var localStartupID: UUID?

    private let aspectRatioControl = ChoiceMenu(items: [CWL("预设比例")] + ReceiverConfiguration.aspectRatios.map(\.title))
    private let resolutionControl = ChoiceMenu(items: ReceiverConfiguration.resolutions.map { "\($0.label)（\($0.width)×\($0.height)）" })
    private let frameRateControl = ChoiceMenu(items: [CWL("自动"), "30 FPS", "60 FPS"])
    private let codecControl = ChoiceMenu(items: [CWL("自动"), "H.264", "H.265"])
    private let sizeModeControl = ChoiceMenu(items: [CWL("跟随车机"), CWL("固定尺寸")])
    private let iconSizeControl = ChoiceMenu(items: ReceiverConfiguration.iconSizes.map { "\($0.title)（\($0.widthMM) mm）" })
    private let autoRestartSwitch = UISwitch()
    private let performanceControl = ChoiceMenu(items: BrowserPerformance.allCases.map(\.title))
    private let showTouchesSwitch = UISwitch()
    private let carButtonSwitch = UISwitch()
    private static let customVehicleIconKey = "customVehicleButtonPNG"
    private var customVehicleIcon: Data? { UserDefaults.standard.data(forKey: Self.customVehicleIconKey) }
    private var importingVehicleIcon = false

    private let pictureInPictureTiming = ChoiceMenu(items: [CWL("关闭"), CWL("离开 App 时"), CWL("出画面后立即")])
    private var didRequestImmediatePiP = false

    private var liveDisplay: DisplayPlan?
    private var reportedScreen: CarScreen?
    private var primaryViewer: UUID?
    private var screenAdaptation: DispatchWorkItem?

    private var autoRestarts = 0
    private var lightLevel = 0
    private var restartingAutomatically = false
    private var pendingRestartReason: String?
    private enum BrowserBackgroundRecovery { case ready, awaitingVideo, timedOut }
    private var browserBackgroundRecovery: BrowserBackgroundRecovery = .ready
    private let appearanceControl = ChoiceMenu(items: ReceiverConfiguration.Appearance.allCases.map(\.title))

    private let controlBar = UIStackView()
    private let secureBrowserURLLabel = UILabel()
    private let secureBrowserCopyButton = UIButton(type: .system)
    private let secureBrowserRow = UIStackView()
    private let secureBrowserDisclosure = UIButton(type: .system)
    private let httpsExpandedKey = "browserHTTPSExpanded"
    private var httpsExpanded: Bool { UserDefaults.standard.bool(forKey: httpsExpandedKey) }
    private let browserCard = UIStackView()

    // 九号 5 寸
    private let ninebotCard = UIStackView()
    private static let ninebotVehicleInstructions = CWL("让 iPhone 加入仪表 Wi-Fi。配对并选择车辆后，CarWithin 会在启动投屏时自动开启仪表导航。")
    private var ninebotInstructions: String {
        let base = CWL("iPhone 加入九号仪表 Wi-Fi（5 寸仪表默认 192.168.1.1），打开仪表投屏页面后启动本机 CarPlay。声音由 iPhone 或蓝牙输出，操作在 iPhone 上完成。")
        return base
    }
    private let ninebotCardStatus = UILabel()
    private let ninebotStatus = StatusLabel()
    private let ninebotAddressField = UITextField()
    private var ninebotVehicle: NinebotVehicleConnection?
    private var ninebotCardInstructions: UILabel?
    private let ninebotVehicleAutoWakeSwitch = UISwitch()
    private static let ninebotVehicleAutoWakeKey = "ninebot5VehiclePairingExperiment"
    private let ninebotVehicleButton = UIButton(type: .system)
    private let ninebotQuickRePairButton = UIButton(type: .system)
    private let ninebotVehicleStatus = UILabel()
    private var ninebotVehicleObservation: AnyCancellable?
    private var requestedVehicleProjection = false
    private var supportsNinebotVehicle: Bool { true }
    private var retriesNinebotNavigation: Bool { ninebotVehicleAutoWakeSwitch.isOn }
    private func updateNinebotStatus(_ message: String) { ninebotStatus.text = message; ninebotCardStatus.text = message }
    private func refreshNinebotQuickRePairButton() {
        let can = supportsNinebotVehicle && !running && ninebotVehicle?.canQuickRePair == true
        ninebotQuickRePairButton.isHidden = !can
    }

    private let startButton = UIButton(type: .system)
    private let heading = UILabel()
    private let explanation = UILabel()
    private let statusLabel = UILabel()
    private let startupHint = UILabel()
    private var startupHintTask: DispatchWorkItem?
    private var startupHintGeneration = UUID()
    private let connectionHelp = UILabel()
    private let logView = UITextView()
    private let debugModeSwitch = UISwitch()
    private let videoSurface = H264Surface()
    private let inlineVideoContainer = UIView()
    private var inlineVideoConstraints: [NSLayoutConstraint] = []
    private lazy var pictureInPicture = CarPlayPictureInPicture(surface: videoSurface)
    private let keepAlive = BackgroundKeepAlive()
    private let keepAliveSwitch = UISwitch()
    private let headUnitOutput = ChoiceMenu(items: HeadUnitOutput.menuOrder.map(\.title))

    private enum HeadUnitOutput: Int {
        // 保留旧的持久化 rawValue：0 = 浏览器，5 = 九号 5 寸。
        case browser = 0, ninebot = 5
        static let menuOrder: [Self] = [.browser, .ninebot]
        var menuIndex: Int { Self.menuOrder.firstIndex(of: self)! }
        var title: String {
            switch self {
            case .browser: return CWL("浏览器")
            case .ninebot: return CWL("九号 5 寸")
            }
        }
        var ninebotMode: NinebotOutput.Mode? { self == .ninebot ? .fiveInch : nil }
        var usesInstrumentWiFi: Bool { ninebotMode != nil }
    }

    private var airPlayStreamID: UUID?
    private var projectionPhase: String?
    private var latestProjectionReading: ANTBMSReading?

    private var identity: AccessoryIdentity?
    private var running = false
    private var checkingForUpdates = false
    private var updateCheckTask: Task<Void, Never>?
    private var updateTimer: Timer?
    private weak var updateSheet: UIViewController?
    private var updateSheetAutomatic = false
    private static let projectURL = URL(string: "https://github.com/xmz28/CarWithin")!
    private static let authorURL = URL(string: "https://v.douyin.com/x64M2NbYj0A/")!
    private var lines: [String] = []
    private let logClock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()
    private var launchedTransportTest = false
    enum ProjectionCommand { case start, stop }
    private var pendingProjectionCommand: ProjectionCommand?
    #if os(iOS) && !targetEnvironment(macCatalyst)
    private var projectionActivity: (any Sendable)?
    private var projectionActivityTask: Task<Void, Never>?
    private var projectionLastPhase: String?
    private var projectionLastBattery: [String] = []
    private var projectionLastShowsBattery = false
    private var projectionLastBatteryAt: Date?
    private var projectionBatteryWork: DispatchWorkItem?
    #endif
    private let projectionActivityEnabledKey = "projectionActivityEnabled"
    private let projectionActivityDefaultEnabled = false
    private let projectionBatteryOutputKey = "projectionActivityBMSOutput"
    private let projectionBatteryFields: [ANTBMSCardConfiguration.Field] = [.charge, .voltage, .power]

    private var projectsBatteryToActivity: Bool {
        let defaults = UserDefaults.standard
        return defaults.object(forKey: projectionBatteryOutputKey) as? Bool
            ?? projectionBatteryFields.contains { defaults.bool(forKey: "projectionActivityBMS." + $0.rawValue) }
    }

    private var fullscreenContainer: UIView?
    private var fullscreenConstraints: [NSLayoutConstraint] = []
    private weak var fullscreenExitButton: UIButton?
    private var fullscreenFadeTimer: Timer?
    override var prefersStatusBarHidden: Bool { fullscreenContainer != nil }
    override var prefersHomeIndicatorAutoHidden: Bool { fullscreenContainer != nil }
    private var displayedVideo = false
    private var sessionHasVehicleButton = false
    private var skippedLocalVideo = false
    private var canRunInBackground: Bool { keepAlive.isRunning || pictureInPicture.canKeepSessionInBackground }
    private let fullscreenButton = UIButton(type: .system)
    private let videoActions = UIStackView()
    private let passwordStatus = StatusLabel()
    private var videoHeight: NSLayoutConstraint!

    private var outgoingWiFiCredentials = false
    private var bluetoothSetupSwitch = UISwitch()

    // MARK: - 投影快捷指令

    func handleProjectionURL(_ url: URL) {
        guard url.scheme?.lowercased() == "carwithin",
              url.path.isEmpty, url.query == nil, url.fragment == nil,
              url.user == nil, url.password == nil, url.port == nil else { return }
        switch url.host?.lowercased() {
        case "start": handleProjectionCommand(.start)
        case "stop": handleProjectionCommand(.stop)
        default: break
        }
    }

    func handleProjectionCommand(_ command: ProjectionCommand) {
        pendingProjectionCommand = command
        runPendingProjectionCommand()
    }

    private func runPendingProjectionCommand() {
        guard isViewLoaded, view.window != nil,
              view.window?.windowScene?.activationState == .foregroundActive,
              let command = pendingProjectionCommand else { return }
        pendingProjectionCommand = nil
        switch command {
        case .start:
            guard !running, !waitingForNetwork else { return }
            if presentedViewController != nil { dismiss(animated: false) }
            modeControl.selectedSegmentIndex = 1
            modeChanged()
            toggleReceiver()
            if !running, !waitingForNetwork { endProjectionActivity() }
        case .stop:
            pendingRestartReason = nil
            stop()
        }
    }

    // MARK: - 实时活动

    private func updateProjectionActivity(_ phase: String, force: Bool = false) {
        projectionPhase = phase
        refreshProjectionActivity(force: force)
    }

    private func refreshProjectionActivity(force: Bool = false) {
        guard UserDefaults.standard.object(forKey: projectionActivityEnabledKey) as? Bool ?? projectionActivityDefaultEnabled else { return }
        #if os(iOS) && !targetEnvironment(macCatalyst)
        guard #available(iOS 16.2, *) else { return }
        let showsBattery = projectsBatteryToActivity && antBMS.isReadingEnabled
        guard let phase = projectionPhase ?? (showsBattery ? "battery" : nil),
              let newPhase = ProjectionActivity.Phase(rawValue: phase) else {
            if projectionLastPhase != nil { endProjectionActivity(clearPhase: false) }
            return
        }
        if let previous = projectionLastPhase, (previous == "battery") != (phase == "battery") {
            endProjectionActivity(clearPhase: false)
        }
        let selected = projectionBatteryFields.filter { UserDefaults.standard.bool(forKey: "projectionActivityBMS." + $0.rawValue) }
        let fields = selected.isEmpty ? [ANTBMSCardConfiguration.Field.charge] : selected
        let battery = fields.compactMap { field -> String? in
            guard showsBattery, let reading = latestProjectionReading,
                  reading.available.contains(field.rawValue) else { return nil }
            return field.text(reading)
        }
        let now = Date()
        if !force, projectionLastPhase == phase, !battery.isEmpty, let last = projectionLastBatteryAt,
           now.timeIntervalSince(last) < 5 {
            if projectionBatteryWork == nil {
                let work = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.projectionBatteryWork = nil
                    self.refreshProjectionActivity()
                }
                projectionBatteryWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 5 - now.timeIntervalSince(last), execute: work)
            }
            return
        }
        if !force, projectionLastPhase == phase, battery.isEmpty, projectionLastBattery.isEmpty,
           projectionLastShowsBattery == showsBattery { return }
        projectionBatteryWork?.cancel()
        projectionBatteryWork = nil
        projectionLastBattery = battery
        projectionLastShowsBattery = showsBattery
        projectionLastBatteryAt = battery.isEmpty ? nil : now
        let state = ProjectionActivity.ContentState(phase: newPhase, battery: battery, showsBattery: showsBattery)
        let content = ActivityContent(state: state, staleDate: battery.isEmpty ? nil : now.addingTimeInterval(15))
        if let activity = projectionActivity as? Activity<ProjectionActivity> {
            projectionLastPhase = phase
            projectionActivityTask?.cancel()
            projectionActivityTask = Task {
                guard !Task.isCancelled else { return }
                await activity.update(content)
            }
        } else if UIApplication.shared.applicationState == .active, ActivityAuthorizationInfo().areActivitiesEnabled {
            let attributes = ProjectionActivity(output: headUnitOutput.selectedTitle, startedAt: .now)
            do {
                projectionActivity = try Activity.request(attributes: attributes, content: content)
                projectionLastPhase = phase
            } catch {
                log("CarWithin Live Activity: " + error.localizedDescription)
                projectionLastPhase = phase
            }
        }
        #endif
    }

    private func endProjectionActivity(clearPhase: Bool = true) {
        if clearPhase { projectionPhase = nil }
        #if os(iOS) && !targetEnvironment(macCatalyst)
        projectionLastPhase = nil
        projectionLastBattery = []
        projectionLastShowsBattery = false
        projectionLastBatteryAt = nil
        projectionBatteryWork?.cancel()
        projectionBatteryWork = nil
        projectionActivityTask?.cancel()
        projectionActivityTask = nil
        if #available(iOS 16.2, *), let activity = projectionActivity as? Activity<ProjectionActivity> {
            projectionActivity = nil
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
        #endif
        if clearPhase { refreshProjectionActivity() }
    }

    // MARK: - 生命周期

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !running { modeChanged() }
        runPendingProjectionCommand()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            self?.checkForUpdates(manual: false)
        }
        #if DEBUG
        if !launchedTransportTest, ProcessInfo.processInfo.arguments.contains("--test-same-device-transport") {
            launchedTransportTest = true
            revealSettings()
            testSameDeviceTransport()
        } else if !launchedTransportTest, ProcessInfo.processInfo.arguments.contains("--test-local-transport") {
            launchedTransportTest = true
            modeControl.selectedSegmentIndex = 1; modeChanged(); toggleReceiver()
        } else if !launchedTransportTest, let index = ProcessInfo.processInfo.arguments.firstIndex(of: "--open-settings") {
            launchedTransportTest = true
            revealSettings()
            let arguments = ProcessInfo.processInfo.arguments
            let pages: [String: () -> UIViewController] = [
                "display": displayPage, "screens": screensPage, "wifi": wifiPage, "presets": presetsPage,
                "vehicle": vehiclePage, "sound": soundPage, "output": headUnitPage,
                "web": headUnitPage, "log": logPage, "debug": debugModePage, "lab": diagnosticsPage, "about": aboutPage,
                "usage": usagePage, "updates": aboutPage, "https": httpsSettingsPage,
                "thanks": { ContributionsViewController() }, "support": { DeveloperSupportViewController(openAlipayOnEntry: false) },
                "support-auto": { DeveloperSupportViewController() },
                "support-info": { SupportInformationViewController() }]
            if arguments.indices.contains(index + 1), let make = pages[arguments[index + 1]] {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                    self?.settingsNavigation?.pushViewController(make(), animated: false)
                    if arguments[index + 1] == "updates" { self?.checkForUpdates() }
                }
            } else if arguments.indices.contains(index + 1), arguments[index + 1] == "history" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                    self?.showVersionHistory()
                }
            }
        }
        #endif
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "CarWithin"
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = .systemGroupedBackground
        navigationItem.rightBarButtonItem = UIBarButtonItem(image: UIImage(systemName: "gearshape.fill"), style: .plain, target: self, action: #selector(toggleSettings))
        navigationItem.rightBarButtonItem?.accessibilityLabel = CWL("设置")
        locationManager.delegate = self
        heading.font = .systemFont(ofSize: 32, weight: .bold)
        heading.numberOfLines = 0

        explanation.font = .preferredFont(forTextStyle: .body); explanation.textColor = .secondaryLabel; explanation.numberOfLines = 0
        [heading, explanation, statusLabel, connectionHelp, networkSummary].forEach { $0.adjustsFontForContentSizeCategory = true; $0.lineBreakMode = .byWordWrapping }
        statusLabel.font = .preferredFont(forTextStyle: .headline); statusLabel.numberOfLines = 0
        statusLabel.textColor = .systemBlue
        let savedName = UserDefaults.standard.string(forKey: "receiverName")
        let legacyDefaults: Set<String> = ["TDS Car Kit", "CarPlays"]
        nameField.text = savedName.map { legacyDefaults.contains($0) ? "CarWithin" : $0 } ?? "CarWithin"
        ipField.text = ReceiverConfiguration.localIPv4Addresses().first
        let selectedPreset = WiFiPresetStore.selected()
        ssidField.text = selectedPreset?.ssid ?? UserDefaults.standard.string(forKey: "wifiSSID")
        ssidField.addTarget(self, action: #selector(networkNameChanged), for: .editingChanged)
        ssidField.addTarget(self, action: #selector(loadWiFiPassword), for: .editingDidEnd)
        UserDefaults.standard.removeObject(forKey: "hotspotModeEnabled")
        channelField.text = String(Int(selectedPreset?.channel ?? UInt8(UserDefaults.standard.object(forKey: "wifiChannel") as? Int ?? 36)))
        openNetworkSwitch.isOn = selectedPreset?.isOpen ?? false
        channelField.keyboardType = .numberPad
        channelField.placeholder = CWL("默认 36，一般无需修改")
        bluetoothSetupSwitch.addTarget(self, action: #selector(modeChanged), for: .valueChanged)
        modeControl.selectedSegmentIndex = UIDevice.current.userInterfaceIdiom == .phone ? 1 : 0
        modeControl.isHidden = UIDevice.current.userInterfaceIdiom == .phone
        modeControl.setEnabled(UIDevice.current.userInterfaceIdiom == .phone, forSegmentAt: 1)
        modeControl.setEnabled(UIDevice.current.userInterfaceIdiom == .phone, forSegmentAt: 2)
        modeControl.addTarget(self, action: #selector(modeChanged), for: .valueChanged)
        connectionHelp.font = .preferredFont(forTextStyle: .body)
        connectionHelp.textColor = .secondaryLabel; connectionHelp.numberOfLines = 0
        receiverPicker.configuration = .bordered(); receiverPicker.showsMenuAsPrimaryAction = true
        let heroIcon = UIImageView(image: UIImage(systemName: "car.side.fill"))
        heroIcon.tintColor = .systemBlue
        heroIcon.contentMode = .scaleAspectFit
        heroIcon.widthAnchor.constraint(equalToConstant: 48).isActive = true
        heroIcon.heightAnchor.constraint(equalToConstant: 48).isActive = true
        let titleStack = UIStackView(arrangedSubviews: [heroIcon, heading])
        titleStack.axis = .horizontal; titleStack.alignment = .center; titleStack.spacing = 14
        let statusIcon = UIImageView(image: UIImage(systemName: "circle.fill"))
        statusIcon.tintColor = .systemBlue
        statusIcon.contentMode = .scaleAspectFit
        statusIcon.widthAnchor.constraint(equalToConstant: 9).isActive = true
        statusIcon.heightAnchor.constraint(equalToConstant: 9).isActive = true
        let statusRow = UIStackView(arrangedSubviews: [statusIcon, statusLabel])
        statusRow.axis = .horizontal; statusRow.alignment = .center; statusRow.spacing = 8
        statusRow.isLayoutMarginsRelativeArrangement = true
        statusRow.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12)
        statusRow.backgroundColor = UIColor.systemBlue.withAlphaComponent(0.1)
        statusRow.layer.cornerRadius = 12; statusRow.layer.cornerCurve = .continuous
        startupHint.font = .preferredFont(forTextStyle: .footnote)
        startupHint.textColor = .secondaryLabel
        startupHint.numberOfLines = 0
        startupHint.adjustsFontForContentSizeCategory = true
        startupHint.isHidden = true
        let heroStack = UIStackView(arrangedSubviews: [titleStack, explanation, statusRow, startupHint, connectionHelp, receiverPicker, networkSummary])
        heroStack.axis = .vertical; heroStack.spacing = 14
        heroStack.isLayoutMarginsRelativeArrangement = true
        heroStack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 22, leading: 20, bottom: 22, trailing: 20)
        heroStack.backgroundColor = .secondarySystemGroupedBackground
        heroStack.layer.cornerRadius = 24; heroStack.layer.cornerCurve = .continuous
        let stack = UIStackView(arrangedSubviews: [heroStack])
        configureSettingsControls()
        if #available(iOS 17.0, *) {
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _: UITraitCollection) in self.applyAppearance() }
        }
        applyAppearance()
        refreshVideoOutputSummary()

        startButton.configuration = .filled(); startButton.setTitle(CWL("启动本机 CarPlay"), for: .normal)
        startButton.addTarget(self, action: #selector(toggleReceiver), for: .touchUpInside)
        startButton.configuration?.cornerStyle = .large
        startButton.configuration?.image = UIImage(systemName: "play.fill")
        startButton.configuration?.imagePadding = 8
        startButton.configuration?.contentInsets = NSDirectionalEdgeInsets(top: 18, leading: 24, bottom: 18, trailing: 24)
        heroStack.addArrangedSubview(startButton)

        // 浏览器连接卡
        let browserIcon = UIImageView(image: UIImage(systemName: "globe"))
        browserIcon.tintColor = .systemGreen; browserIcon.contentMode = .scaleAspectFit
        browserIcon.widthAnchor.constraint(equalToConstant: 22).isActive = true
        let browserTitle = UILabel(); browserTitle.text = CWL("局域网浏览器访问")
        browserTitle.font = .preferredFont(forTextStyle: .headline); browserTitle.adjustsFontForContentSizeCategory = true
        let browserHeader = UIStackView(arrangedSubviews: [browserIcon, browserTitle])
        browserHeader.spacing = 8; browserHeader.alignment = .center
        browserURLLabel.font = .monospacedSystemFont(ofSize: 15, weight: .semibold)
        browserURLLabel.adjustsFontSizeToFitWidth = true; browserURLLabel.minimumScaleFactor = 0.65
        browserURLLabel.textColor = .label
        browserViewersLabel.font = .preferredFont(forTextStyle: .footnote); browserViewersLabel.textColor = .secondaryLabel
        browserViewersLabel.numberOfLines = 0
        browserCopyButton.configuration = .tinted()
        browserCopyButton.configuration?.image = UIImage(systemName: "doc.on.doc")
        browserCopyButton.configuration?.imagePadding = 6
        browserCopyButton.setTitle(CWL("复制"), for: .normal)
        browserCopyButton.addTarget(self, action: #selector(copyVideoURL), for: .touchUpInside)
        browserCopyButton.setContentHuggingPriority(.required, for: .horizontal)
        browserCopyButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        let urlRow = UIStackView(arrangedSubviews: [browserURLLabel, browserCopyButton])
        urlRow.spacing = 10; urlRow.alignment = .center
        secureBrowserURLLabel.font = browserURLLabel.font
        secureBrowserURLLabel.adjustsFontSizeToFitWidth = true; secureBrowserURLLabel.minimumScaleFactor = 0.65
        secureBrowserCopyButton.configuration = .tinted()
        secureBrowserCopyButton.configuration?.image = UIImage(systemName: "doc.on.doc")
        secureBrowserCopyButton.configuration?.imagePadding = 6
        secureBrowserCopyButton.setTitle(CWL("复制"), for: .normal)
        secureBrowserCopyButton.addTarget(self, action: #selector(copySecureVideoURL), for: .touchUpInside)
        secureBrowserCopyButton.setContentHuggingPriority(.required, for: .horizontal)
        secureBrowserCopyButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        secureBrowserRow.addArrangedSubview(secureBrowserURLLabel)
        secureBrowserRow.addArrangedSubview(secureBrowserCopyButton)
        secureBrowserRow.spacing = 10; secureBrowserRow.alignment = .center
        var disclosure = UIButton.Configuration.plain()
        disclosure.title = CWL("HTTPS（低延迟）")
        disclosure.imagePlacement = .trailing
        disclosure.imagePadding = 6
        disclosure.contentInsets = .zero
        secureBrowserDisclosure.configuration = disclosure
        secureBrowserDisclosure.contentHorizontalAlignment = .leading
        secureBrowserDisclosure.addTarget(self, action: #selector(toggleHTTPSAddress), for: .touchUpInside)
        func caption(_ text: String) -> UILabel {
            let label = UILabel(); label.text = text
            label.font = .preferredFont(forTextStyle: .caption1); label.textColor = .secondaryLabel
            return label
        }
        browserCard.addArrangedSubview(browserHeader)
        browserCard.addArrangedSubview(caption(CWL("兼容模式（HTTP）")))
        browserCard.addArrangedSubview(urlRow)
        browserCard.addArrangedSubview(secureBrowserDisclosure)
        browserCard.addArrangedSubview(secureBrowserRow)
        browserCard.addArrangedSubview(browserViewersLabel)
        configureOutputCard(browserCard)
        stack.addArrangedSubview(browserCard)

        // 九号 5 寸连接卡
        ninebotCardInstructions = configureConnectionCard(ninebotCard, title: CWL("九号 5 寸仪表连接"), symbol: "scooter", color: .systemBlue,
            instructions: ninebotInstructions, status: ninebotCardStatus)
        ninebotVehicleStatus.font = .preferredFont(forTextStyle: .footnote)
        ninebotVehicleStatus.adjustsFontForContentSizeCategory = true
        ninebotVehicleStatus.textColor = .secondaryLabel
        ninebotVehicleStatus.numberOfLines = 0
        ninebotCard.addArrangedSubview(ninebotVehicleStatus)
        let ninebotSettings = UIButton(type: .system)
        ninebotSettings.configuration = .tinted()
        ninebotSettings.configuration?.title = CWL("连接设置")
        ninebotSettings.addAction(UIAction { [weak self] _ in self?.revealSettings(output: true) }, for: .touchUpInside)
        ninebotCard.addArrangedSubview(ninebotSettings)
        ninebotVehicleButton.configuration = .tinted()
        ninebotVehicleButton.configuration?.title = CWL("车辆配对")
        ninebotVehicleButton.addAction(UIAction { [weak self] _ in self?.revealSettings(vehicle: true) }, for: .touchUpInside)
        ninebotCard.addArrangedSubview(ninebotVehicleButton)
        ninebotQuickRePairButton.configuration = .tinted()
        ninebotQuickRePairButton.configuration?.title = CWL("一键重新配对（按 P 键）")
        ninebotQuickRePairButton.addAction(UIAction { [weak self] _ in
            guard let self, self.supportsNinebotVehicle, !self.running, !self.waitingForNetwork,
                  let connection = self.ninebotVehicle else { return }
            if connection.isPairing { connection.cancelPairing() }
            else { connection.rePairSelectedVehicle() }
        }, for: .touchUpInside)
        ninebotCard.addArrangedSubview(ninebotQuickRePairButton)
        ninebotVehicleButton.isHidden = true
        ninebotQuickRePairButton.isHidden = true
        ninebotVehicleStatus.isHidden = true
        stack.addArrangedSubview(ninebotCard)

        inlineVideoContainer.isHidden = true
        inlineVideoContainer.clipsToBounds = true
        inlineVideoContainer.layer.cornerRadius = 20
        inlineVideoContainer.layer.cornerCurve = .continuous
        videoSurface.translatesAutoresizingMaskIntoConstraints = false
        restoreInlineVideoSurface()
        videoHeight = inlineVideoContainer.heightAnchor.constraint(equalTo: inlineVideoContainer.widthAnchor,
                                                                    multiplier: displayAspectHeight)
        videoHeight.priority = .defaultLow
        videoHeight.isActive = true
        stack.addArrangedSubview(inlineVideoContainer)
        videoActions.addArrangedSubview(fullscreenButton)
        videoActions.addArrangedSubview(pictureInPictureButton)
        videoActions.axis = .horizontal; videoActions.distribution = .fillEqually; videoActions.spacing = 10
        fullscreenButton.configuration = .borderedProminent()
        fullscreenButton.setTitle(CWL("全屏显示"), for: .normal)
        fullscreenButton.setImage(UIImage(systemName: "arrow.up.left.and.arrow.down.right"), for: .normal)
        fullscreenButton.addTarget(self, action: #selector(showFullscreen), for: .touchUpInside)
        pictureInPictureButton.configuration = .bordered()
        pictureInPictureButton.setTitle(CWL("画中画"), for: .normal)
        pictureInPictureButton.setImage(UIImage(systemName: "pip.enter"), for: .normal)
        pictureInPictureButton.addTarget(self, action: #selector(startPictureInPicture), for: .touchUpInside)
        videoActions.isHidden = true
        fullscreenButton.isHidden = false; pictureInPictureButton.isHidden = false
        videoActions.tag = 8801
        stack.addArrangedSubview(videoActions)
        Self.barControls.forEach { controlBar.addArrangedSubview(makeControlButton($0)) }
        controlBar.axis = .horizontal; controlBar.distribution = .fillEqually; controlBar.spacing = 8
        controlBar.isHidden = true
        stack.addArrangedSubview(controlBar)
        logView.isEditable = false; logView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        logView.backgroundColor = .secondarySystemBackground; logView.layer.cornerRadius = 12
        logView.heightAnchor.constraint(equalToConstant: 220).isActive = true
        stack.axis = .vertical; stack.spacing = 16; stack.translatesAutoresizingMaskIntoConstraints = false
        let scroll = UIScrollView(); scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.keyboardDismissMode = .interactive
        scroll.panGestureRecognizer.require(toFail: videoSurface.touchOwnershipGestureRecognizer)
        view.addSubview(scroll); scroll.addSubview(stack)
        let preferredWidth = stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -48)
        preferredWidth.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor), scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 24),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            stack.centerXAnchor.constraint(equalTo: scroll.frameLayoutGuide.centerXAnchor),
            preferredWidth, stack.widthAnchor.constraint(lessThanOrEqualTo: scroll.frameLayoutGuide.widthAnchor, constant: -48),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 720)
        ])
        receiver.onLog = { [weak self] in self?.log($0) }; bluetooth.onLog = { [weak self] in self?.log($0) }
        receiver.onControlVerified = { [weak self] in self?.sameDevice.didVerifyControl() }
        receiver.onFirstBrowserVideo = { [weak self] in
            guard let self, self.running, self.outputMode == .browser, self.browserBackgroundRecovery != .ready else { return }
            self.browserBackgroundRecovery = .ready
            self.log(CWL("浏览器回连后已恢复 CarPlay 视频源"))
        }
        receiver.onFirstInstrumentVideo = { [weak self] in
            guard let self, self.running, self.instrumentSourceRecovery else { return }
            self.instrumentSourceRecovery = nil
            self.instrumentRecoveryDeferred = false
            self.log(CWL("九号回连后已恢复 CarPlay 视频源"))
        }
        receiver.onStaleInstrumentSource = { [weak self] _ in
            guard let self, self.running, self.outputMode.ninebotMode != nil else { return }
            let reason = CWL("九号仪表已回连，正在恢复 CarPlay 视频源")
            if UIApplication.shared.applicationState == .active || self.keepAlive.isRunning {
                self.instrumentSourceRecovery = true
                self.restartCarPlay(reason: reason, preservingBackgroundAudio: self.keepAlive.isRunning, recoveringInstrument: true)
            } else {
                self.requestRestart(reason: reason)
            }
        }
        receiver.onVideo = { [weak self] data, codec in
            guard let self, self.running else { return }
            // 后台无画中画时不做本地解码；浏览器输出在此之前已单独供帧。
            if (UIApplication.shared.applicationState == .background && !self.pictureInPicture.canKeepSessionInBackground) {
                self.skippedLocalVideo = true; return
            }
            do {
                try self.videoSurface.enqueue(accessUnit: data, codec: codec)
                if !self.displayedVideo {
                    self.inlineVideoContainer.isHidden = false
                    self.displayedVideo = true; self.statusLabel.text = CWL("正在显示 CarPlay")
                    self.clearStartupHint()
                    self.networkStartupTask?.cancel()
                    self.networkStartupTask = nil
                    self.videoActions.isHidden = false; self.controlBar.isHidden = false
                    self.log(CWL("视频已送入本机显示层"))
                    if UIDevice.current.userInterfaceIdiom == .pad { self.showFullscreen() }
                    self.updatePictureInPicturePolicy()
                }
                self.pictureInPicture.sourceMayBeReady()
            } catch {
                self.statusLabel.text = CWL("视频显示异常")
                self.log(CWL("视频显示失败：{1}", [String(describing: error.localizedDescription)]))
            }
        }
        antBMS.liveActivityRows = { [weak self] in self?.projectionActivitySettingsRow() ?? [] }
        antBMS.onLiveReading = { [weak self] reading in
            guard let self else { return }
            self.latestProjectionReading = reading
            self.refreshProjectionActivity()
        }
        antBMS.onLog = { [weak self] in self?.log($0) }
        antBMS.onImage = { [weak self] image, configuration in
            self?.receiver.setBMSOverlay(image, configuration: configuration)
        }
        antBMS.attach(to: videoSurface)
        videoSurface.onLog = { [weak self] in self?.log($0) }
        videoSurface.onKeyframeNeeded = { [weak self] reason in
            guard let self else { return }
            guard UIApplication.shared.applicationState != .background || self.pictureInPicture.canKeepSessionInBackground else { return }
            self.receiver.requestKeyFrame(reason: reason)
        }
        videoSurface.onTouches = { [weak self] points in
            self?.receiver.touches(source: "local", points)
        }
        receiver.onNinebotState = { [weak self] message in
            guard let self, self.running, self.outputMode.ninebotMode != nil else { return }
            self.updateNinebotStatus(message)
        }
        receiver.onBrowserDisplay = { [weak self] display, viewerID in self?.browserReportedDisplay(display, viewerID: viewerID) }
        receiver.onStaleBrowserSource = { [weak self] in
            guard let self, self.running, self.outputMode == .browser else { return }
            let reason = CWL("浏览器已重连，CarPlay 视频源停止更新")
            if UIApplication.shared.applicationState == .background,
               self.keepAlive.isRunning, self.browserAddress != nil, self.browserBackgroundRecovery == .ready {
                self.browserBackgroundRecovery = .awaitingVideo
                self.restartCarPlay(reason: reason, preservingBackgroundAudio: true)
            } else {
                self.requestRestart(reason: reason)
            }
        }
        receiver.onBrowserStruggling = { [weak self] peer, reason in self?.browserStruggling(peer: peer, reason: reason) }
        receiver.onCarUIRequested = { [weak self] in
            guard let self else { return }
            self.log(CWL("在 CarPlay 中点按了 CarWithin 车辆按钮"))
            self.hideFullscreen(); self.revealSettings()
        }
        receiver.onVideoOutputState = { [weak self] message in
            self?.portStatus.text = message
            self?.browserViewersLabel.text = message
        }
        pictureInPicture.onLog = { [weak self] in self?.log($0) }
        pictureInPicture.onFailure = { [weak self] in
            guard let self, self.running else { return }
            if UIApplication.shared.applicationState == .background {
                if !self.keepAlive.isRunning { self.stop() }
            } else {
                self.statusLabel.text = CWL("画中画未开启，可点「画中画」重试")
            }
        }
        pictureInPicture.onStopped = { [weak self] in
            guard let self, self.running else { return }
            if UIApplication.shared.applicationState == .background {
                if !self.keepAlive.isRunning { self.stop() }
            } else {
                self.resumeLocalVideo()
            }
        }
        keepAlive.onLog = { [weak self] in self?.log($0) }
        pictureInPicture.onRestore = { [weak self] in self?.hideFullscreen() }
        receiver.onFailure = { [weak self] in self?.stop() }
        bluetooth.onFailure = { [weak self] message in
            self?.stop()
            self?.statusLabel.text = message
        }
        bluetooth.onAdvertising = { [weak self] in
            guard let self, self.running else { return }
            self.statusLabel.text = CWL("蓝牙广播已开启，正在等待 iPhone")
        }
        controlBrowser.onLog = { [weak self] in self?.log($0) }
        receiverBrowser.onLog = { [weak self] in self?.log($0) }
        receiverBrowser.onTargets = { [weak self] targets in
            guard let self, !self.running, self.modeControl.selectedSegmentIndex == 2 else { return }
            if let selected = self.remoteTarget, !targets.contains(selected) { self.remoteTarget = nil }
            self.receiverPicker.isEnabled = !targets.isEmpty
            self.receiverPicker.setTitle(self.remoteTarget.map { "\($0.name) · \($0.address)" }
                ?? (targets.isEmpty ? CWL("正在搜索 iPad 接收端…") : CWL("选择 iPad 接收端")), for: .normal)
            self.receiverPicker.menu = UIMenu(children: targets.map { target in
                UIAction(title: target.name, subtitle: "\(target.address):\(target.port)") { [weak self] _ in
                    self?.remoteTarget = target
                    self?.receiverPicker.setTitle("\(target.name) · \(target.address)", for: .normal)
                }
            })
        }
        sameDevice.onStage = { [weak self] message in
            guard let self, self.running, !self.displayedVideo else { return }
            self.statusLabel.text = self.modeControl.selectedSegmentIndex == 2
                ? CWL("正在连接 iPad…") : CWL("正在连接 CarPlay…")
            if self.modeControl.selectedSegmentIndex != 2 { self.scheduleStartupHint() }
        }
        sameDevice.onLog = { [weak self] in self?.log($0) }
        sameDevice.onFinished = { [weak self] message in
            self?.stop()
            self?.statusLabel.text = message
        }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--reset-car-screens") {
            CarScreenStore.screens().forEach { CarScreenStore.remove($0.key) }
            refreshScreenMenu()
        }
        #endif
        wifiPathMonitor.pathUpdateHandler = { [weak self] _ in
            DispatchQueue.main.async { self?.refreshNetworkAddresses() }
        }
        wifiPathMonitor.start(queue: DispatchQueue(label: "CarWithin.wifiPath"))
        loadIdentity()
        loadWiFiPassword()
        modeChanged()
        #if targetEnvironment(macCatalyst)
        log(CWL("正在 Mac Catalyst 上运行原生 UIKit 接收端"))
        #elseif targetEnvironment(simulator)
        log(CWL("模拟器无法验证蓝牙和 CoreAccessories 真机能力"))
        #else
        log(CWL("正在 iPhone/iPad 真机上运行"))
        #endif
        NotificationCenter.default.addObserver(self, selector: #selector(willResignActive), name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(becameActive), name: UIApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(foregrounded), name: UIApplication.willEnterForegroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(backgrounded), name: UIApplication.didEnterBackgroundNotification, object: nil)
        updateTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            self?.checkForUpdates(manual: false)
        }
    }

    deinit {
        wifiPathMonitor.cancel()
        networkStartupTask?.cancel()
    }

    // MARK: - Wi-Fi 预设

    private func refreshWiFiPresetMenu() { reloadVisibleSettings() }
    private func applyWiFiPreset(_ preset: WiFiPreset) {
        WiFiPresetStore.select(preset.ssid)
        ssidField.text = preset.ssid
        channelField.text = String(preset.channel)
        openNetworkSwitch.isOn = preset.isOpen
        passwordField.text = ""
        passwordLoadedForSSID = nil
        loadWiFiPassword()
        refreshWiFiPresetMenu(); refreshNetworkSummary()
    }
    private func saveCurrentWiFiPreset() -> Bool {
        let ssid = ssidField.text ?? ""
        let channelText = channelField.text ?? ""
        let channel = channelText.isEmpty ? UInt8(36) : UInt8(channelText)
        guard !ssid.isEmpty, ssid.utf8.count <= 32, let channel, (1...196).contains(channel) else {
            passwordStatus.text = CWL("请输入有效的 Wi-Fi 名称和 1–196 的兼容信道。"); return false
        }
        let password = openNetworkSwitch.isOn ? "" : (passwordField.text ?? "")
        guard openNetworkSwitch.isOn || (8...63).contains(password.utf8.count) else {
            passwordStatus.text = CWL("Wi-Fi 密码需要 8–63 字节。"); return false
        }
        do {
            try WiFiCredentials.save(password, for: ssid)
            WiFiPresetStore.upsert(ssid: ssid, channel: channel, isOpen: openNetworkSwitch.isOn)
            passwordStatus.text = WiFiCredentials.isTemporary(for: ssid)
                ? WiFiCredentials.temporaryNotice : CWL("已保存 Wi-Fi 预设“{1}”", [String(describing: ssid)])
            refreshWiFiPresetMenu()
            return true
        } catch { passwordStatus.text = CWL("保存 Wi-Fi 预设失败：{1}", [String(describing: error.localizedDescription)]); return false }
    }

    // MARK: - 显示

    @objc private func displaySettingChanged() {
        guard !running else { return }
        saveDisplaySettings()
        updateVideoAspect()
        reloadVisibleSettings()
    }
    private func saveDisplaySettings() {
        let defaults = UserDefaults.standard
        defaults.set(resolutionControl.selectedSegmentIndex, forKey: "displayResolutionIndex")
        defaults.set(aspectRatioControl.selectedTitle, forKey: "displayAspectRatio")
        defaults.set([0, 30, 60][max(0, frameRateControl.selectedSegmentIndex)], forKey: "displayMaxFPS")
        defaults.set(["auto", "h264", "h265"][max(0, codecControl.selectedSegmentIndex)], forKey: "videoCodec")
        defaults.set(sizeModeControl.selectedSegmentIndex, forKey: "displaySizeMode")
        defaults.set(ReceiverConfiguration.iconSizes[max(0, iconSizeControl.selectedSegmentIndex)].widthMM, forKey: "widthPhysicalMM")
        defaults.set(selectedPerformance.rawValue, forKey: "browserPerformance")
        defaults.set(autoRestartSwitch.isOn, forKey: "autoRestart")
        defaults.set(showTouchesSwitch.isOn, forKey: "showTouches")
        defaults.set(carButtonSwitch.isOn, forKey: "carButton")
    }
    private var selectedPerformance: BrowserPerformance { BrowserPerformance.allCases[max(0, performanceControl.selectedSegmentIndex)] }
    private var followsCarScreen: Bool { sizeModeControl.selectedSegmentIndex == 0 }
    private var targetScreen: CarScreen? { outputMode == .browser ? reportedScreen ?? CarScreenStore.preferred() : nil }

    struct DisplayPlan: Equatable {
        let width: Int, height: Int, fps: Int, codec: VideoCodec, iconWidthMM: Int
    }

    private func planDisplay(for screen: CarScreen?) -> DisplayPlan {
        if let mode = outputMode.ninebotMode {
            let icon = ReceiverConfiguration.iconSizes[max(0, iconSizeControl.selectedSegmentIndex)].widthMM
            // CarPlay 至少声明 30 FPS；仪表侧输出由 NinebotOutput 独立限制。
            switch mode {
            case .fiveInch:
                return DisplayPlan(width: NinebotOutput.width, height: NinebotOutput.height, fps: 30,
                                   codec: .h264, iconWidthMM: icon)
            }
        }
        let cap = selectedResolution()
        let portrait = UIDevice.current.userInterfaceIdiom == .pad && orientationControl.selectedSegmentIndex == 1
        var width = portrait ? cap.height : cap.width, height = portrait ? cap.width : cap.height
        var capArea = cap.width * cap.height
        if lightLevel >= 2 { capArea = min(capArea, 1280 * 720) }
        if followsCarScreen, let screen {
            width = screen.width; height = screen.height
        }
        var scale = min(1, (Double(capArea) / Double(width * height)).squareRoot(), 3840 / Double(max(width, height)))
        width = max(320, Int(Double(width) * scale) / 2 * 2); height = max(320, Int(Double(height) * scale) / 2 * 2)
        if !followsCarScreen, let ratio = selectedAspectRatio {
            (width, height) = ReceiverConfiguration.fixedDisplaySize(area: capArea, ratio: ratio,
                maxWidth: 3840, maxHeight: 3840)
        }
        var fps: Int
        switch frameRateControl.selectedSegmentIndex {
        case 1: fps = 30
        case 2: fps = 60
        default: fps = screen.map { (1..<45).contains($0.refreshHz) ? 30 : 60 } ?? 60
        }
        if lightLevel >= 1 { fps = min(fps, 30) }
        var codec: VideoCodec
        switch codecControl.selectedSegmentIndex {
        case 1: codec = .h264
        case 2: codec = .h265
        default: codec = screen?.supportsH265 == true ? .h265 : .h264
        }
        let defaultIconWidth = ReceiverConfiguration.iconSizes[max(0, iconSizeControl.selectedSegmentIndex)].widthMM
        let iconWidth = followsCarScreen ? screen?.iconWidthMM ?? defaultIconWidth : defaultIconWidth
        return DisplayPlan(width: width, height: height, fps: fps, codec: codec, iconWidthMM: iconWidth)
    }
    private func refreshScreenMenu() { reloadVisibleSettings() }
    private var selectedAspectRatio: ReceiverConfiguration.AspectRatio? {
        ReceiverConfiguration.aspectRatios.first { $0.title == aspectRatioControl.selectedTitle }
    }
    private func selectedResolution() -> (width: Int, height: Int) {
        let options = ReceiverConfiguration.resolutions
        let index = resolutionControl.selectedSegmentIndex
        let option = options.indices.contains(index) ? options[index] : options[ReceiverConfiguration.defaultResolutionIndex]
        return (option.width, option.height)
    }
    private func reloadVisibleSettings() {
        (settingsNavigation?.topViewController as? SettingsPageController)?.reload()
    }
    private var displayAspectHeight: CGFloat {
        let plan = planDisplay(for: targetScreen)
        return CGFloat(plan.height) / CGFloat(plan.width)
    }
    private func updateVideoAspect() {
        antBMS.recordingVehicleName = headUnitOutput.selectedTitle
        antBMS.aspectRatio = 848 / 480
        guard videoHeight != nil else { return }
        let plan = running ? (liveDisplay ?? planDisplay(for: targetScreen)) : planDisplay(for: targetScreen)
        let width = plan.width, height = plan.height
        videoHeight.isActive = false
        videoHeight = inlineVideoContainer.heightAnchor.constraint(equalTo: inlineVideoContainer.widthAnchor,
                                                           multiplier: CGFloat(height) / CGFloat(width))
        videoHeight.priority = .defaultLow
        videoHeight.isActive = true
    }
    @objc private func keepAliveChanged() {
        UserDefaults.standard.set(keepAliveSwitch.isOn, forKey: "backgroundKeepAlive")
        if !keepAliveSwitch.isOn { keepAlive.stop() }
        else if running, UIApplication.shared.applicationState == .active { keepAlive.start() }
    }
    @objc private func appearanceChanged() {
        UserDefaults.standard.set(appearanceControl.selectedSegmentIndex, forKey: "carPlayAppearance")
        applyAppearance()
    }
    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if #unavailable(iOS 17.0) { applyAppearance() }
    }
    private func applyAppearance() {
        guard UIApplication.shared.applicationState != .background else { return }
        let choice = ReceiverConfiguration.Appearance(rawValue: appearanceControl.selectedSegmentIndex) ?? .system
        let night: Bool
        switch choice {
        case .system: night = traitCollection.userInterfaceStyle == .dark
        case .light: night = false
        case .dark: night = true
        }
        receiver.setNightMode(night)
    }
    private func makeControlButton(_ control: CarPlayControl) -> UIButton {
        var configuration = UIButton.Configuration.tinted()
        configuration.image = UIImage(systemName: control.symbol)
        configuration.cornerStyle = .capsule
        configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .body)
        let button = UIButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            self?.receiver.press(control)
        })
        button.accessibilityLabel = control.title
        button.showsLargeContentViewer = true; button.largeContentTitle = control.title
        return button
    }
    private static let barControls: [CarPlayControl] = [.home, .back, .siri, .previous, .playPause, .next, .hookSwitch]

    // MARK: - 浏览器地址与输出卡

    @objc private func videoOutputSettingChanged() {
        guard !running else { return }
        refreshVideoOutputSummary()
        (settingsNavigation?.topViewController as? SettingsPageController)?.refreshDetails()
    }
    @objc private func saveBrowserPorts() {
        guard !running else { return }
        guard browserPortError == nil, let browserPort else { return }
        let defaults = UserDefaults.standard
        defaults.set(Int(browserPort), forKey: "videoOutputPort")
        if secureVideoOutputPortField.text?.isEmpty == false, let secureBrowserPort {
            defaults.set(Int(secureBrowserPort), forKey: "secureVideoOutputPort")
        } else {
            defaults.removeObject(forKey: "secureVideoOutputPort")
        }
    }
    @objc private func videoOutputToggled() {
        guard !running else { return }
        UserDefaults.standard.set(videoOutputSwitch.isOn, forKey: "videoOutputEnabled")
        refreshNetworkSummary()
        refreshVideoOutputSummary()
        reloadVisibleSettings()
    }
    private var browserAddress: String? {
        return ReceiverConfiguration.wifiIPv4Address()
            ?? (UIDevice.current.userInterfaceIdiom == .phone ? nil : ReceiverConfiguration.localIPv4Addresses().first)
    }
    private func portNumber(_ text: String?) -> UInt16? {
        guard let text, let port = UInt16(text), port > 0 else { return nil }
        return port
    }
    private var browserPort: UInt16? { portNumber(videoOutputPortField.text) }
    private var defaultSecurePort: UInt16 {
        guard let browserPort, browserPort < UInt16.max else { return 9889 }
        return browserPort + 1
    }
    private var secureBrowserPort: UInt16? {
        if secureVideoOutputPortField.text?.isEmpty != false { return defaultSecurePort }
        return portNumber(secureVideoOutputPortField.text)
    }
    private var browserPortError: String? {
        guard let browserPort else { return CWL("HTTP 端口请输入 1–65535。") }
        guard let secureBrowserPort else { return CWL("HTTPS 端口请输入 1–65535，或留空使用默认值。") }
        guard browserPort != secureBrowserPort else { return CWL("HTTP 和 HTTPS 端口不能相同。") }
        return nil
    }
    private var browserURL: String? {
        guard let address = browserAddress, let browserPort else { return nil }
        return "http://\(address):\(browserPort)"
    }
    private var localBrowserURL: URL? {
        browserPort.flatMap { URL(string: "http://127.0.0.1:\($0)/") }
    }
    private var secureBrowserURL: String? {
        guard let address = browserAddress, let port = secureBrowserPort, port != browserPort else { return nil }
        guard let host = HTTPSConfiguration.host(address: address) else { return nil }
        return "https://\(host):\(port)"
    }
    private func configureOutputCard(_ card: UIStackView) {
        card.axis = .vertical
        card.spacing = 10
        card.isLayoutMarginsRelativeArrangement = true
        card.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 16, leading: 18, bottom: 16, trailing: 18)
        card.backgroundColor = .secondarySystemGroupedBackground
        card.layer.cornerRadius = 20
        card.layer.cornerCurve = .continuous
    }
    @discardableResult
    private func configureConnectionCard(_ card: UIStackView, title: String, symbol: String, color: UIColor,
                                         instructions: String, status: UILabel) -> UILabel {
        configureOutputCard(card)
        let icon = UIImageView(image: UIImage(systemName: symbol))
        icon.tintColor = color
        icon.contentMode = .scaleAspectFit
        icon.widthAnchor.constraint(equalToConstant: 22).isActive = true
        let titleLabel = UILabel()
        titleLabel.text = title
        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.adjustsFontForContentSizeCategory = true
        let header = UIStackView(arrangedSubviews: [icon, titleLabel])
        header.spacing = 8; header.alignment = .center
        let help = UILabel()
        help.text = instructions
        help.font = .preferredFont(forTextStyle: .subheadline)
        status.font = .preferredFont(forTextStyle: .footnote)
        status.textColor = .secondaryLabel
        for label in [help, status] {
            label.numberOfLines = 0
            label.adjustsFontForContentSizeCategory = true
        }
        card.addArrangedSubview(header)
        card.addArrangedSubview(help)
        card.addArrangedSubview(status)
        return help
    }
    private func refreshBrowserAddressLabels() {
        let unavailable = CWL("未连接 Wi-Fi")
        browserURLLabel.text = browserURL ?? (browserPort == nil ? CWL("HTTP 端口无效") : unavailable)
        browserCopyButton.isEnabled = browserURL != nil
        secureBrowserURLLabel.text = secureBrowserURL ?? (browserPortError == nil ? unavailable : CWL("请检查 HTTPS 端口"))
        secureBrowserCopyButton.isEnabled = secureBrowserURL != nil
    }
    private func refreshVideoOutputSummary() {
        videoOutputSwitch.isEnabled = !running && outputMode == .browser
        videoOutputPortField.isEnabled = !running && outputMode == .browser && videoOutputSwitch.isOn
        secureVideoOutputPortField.isEnabled = videoOutputPortField.isEnabled
        secureVideoOutputPortField.placeholder = String(defaultSecurePort)
        portStatus.text = browserPortError ?? (running ? CWL("停止 CarPlay 后可修改端口。") : CWL("启动 CarPlay 后即可打开上方地址。"))
        let showsLocalOutput = modeControl.selectedSegmentIndex != 2
        ninebotCard.isHidden = !showsLocalOutput || outputMode.ninebotMode == nil
        refreshNinebotVehicleAutoWake()
        if !running { updateNinebotStatus(CWL("等待启动 CarPlay · 仪表 IP：\(ninebotAddressField.text ?? "192.168.1.1")")) }
        browserCard.isHidden = outputMode != .browser || !videoOutputSwitch.isOn
        guard outputMode == .browser, videoOutputSwitch.isOn else { return }
        refreshBrowserAddressLabels()
        secureBrowserDisclosure.configuration?.image = UIImage(systemName: httpsExpanded ? "chevron.up" : "chevron.down")
        secureBrowserDisclosure.accessibilityValue = httpsExpanded ? CWL("已展开") : CWL("已折叠")
        secureBrowserRow.isHidden = !httpsExpanded
        if !running {
            browserViewersLabel.text = CWL("启动后最多 {1} 台同时观看。", [String(describing: VideoOutputServer.maximumViewers)])
        }
    }
    @objc private func toggleHTTPSAddress() {
        UserDefaults.standard.set(!httpsExpanded, forKey: httpsExpandedKey)
        refreshVideoOutputSummary()
    }
    @objc private func copyVideoURL() { copy(browserURL, button: browserCopyButton) }
    @objc private func copySecureVideoURL() { copy(secureBrowserURL, button: secureBrowserCopyButton) }
    private func copy(_ url: String?, button: UIButton) {
        guard let url else { return }
        UIPasteboard.general.string = url
        button.setTitle(CWL("已复制"), for: .normal)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { button.setTitle(CWL("复制"), for: .normal) }
    }
    @objc private func startPictureInPicture() {
        if !pictureInPicture.start() { statusLabel.text = CWL("暂时无法开启画中画") }
    }

    // MARK: - 配置输出

    private var outputMode: HeadUnitOutput {
        let index = headUnitOutput.selectedSegmentIndex
        return HeadUnitOutput.menuOrder.indices.contains(index) ? HeadUnitOutput.menuOrder[index] : .browser
    }

    private func configureDisplay(_ config: inout ReceiverConfiguration) {
        let screen = targetScreen
        let plan = planDisplay(for: screen)
        config.rightHandDrive = driveControl.selectedSegmentIndex == 1
        config.width = plan.width; config.height = plan.height
        config.maxFPS = plan.fps; config.videoCodec = plan.codec
        config.widthPhysicalMM = plan.iconWidthMM
        config.viewArea = DisplayViewArea.load(output: outputMode.rawValue)
        config.browserPerformance = selectedPerformance
        config.showTouches = showTouchesSwitch.isOn
        if carButtonSwitch.isOn {
            config.oemIconPNG = customVehicleIcon ?? Self.carButtonIcon
            config.oemIconLabel = String((nameField.text ?? "").prefix(12)).isEmpty ? "CarWithin" : String((nameField.text ?? "").prefix(12))
        }
        let source = outputMode != .browser ? headUnitOutput.selectedTitle
            : followsCarScreen ? (screen.map { CWL("车机屏幕 {1}", [String(describing: $0.title)]) } ?? CWL("尚无车机屏幕，用固定分辨率")) : CWL("固定尺寸")
        log(CWL("画面计划：{1}×{2} @ {3} FPS {4}（{5}）", [String(describing: plan.width), String(describing: plan.height), String(describing: plan.fps), String(describing: plan.codec.displayName), String(describing: source)]))
        config.browserAudio = soundOutput == .browser && config.videoOutputPort != nil && outputMode == .browser
        if let mode = outputMode.ninebotMode {
            config.ninebotAddress = (ninebotAddressField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            config.ninebotMode = mode
        }
    }

    // MARK: - 全屏与画中画

    @objc private func driveChanged() {
        UserDefaults.standard.set(driveControl.selectedSegmentIndex == 1, forKey: "rightHandDrive")
    }
    @objc private func orientationChanged() {
        guard !running else { return }
        UserDefaults.standard.set(orientationControl.selectedSegmentIndex == 1, forKey: "portraitDisplay")
        updateVideoAspect()
        reloadVisibleSettings()
    }
    @objc private func showFullscreen() {
        guard displayedVideo, fullscreenContainer == nil else { return }
        let container = UIView()
        container.backgroundColor = .black
        container.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(container)
        NSLayoutConstraint.activate([
            container.topAnchor.constraint(equalTo: view.topAnchor),
            container.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            container.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        fullscreenContainer = container
        videoSurface.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(videoSurface)
        NSLayoutConstraint.activate([
            videoSurface.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            videoSurface.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            videoSurface.topAnchor.constraint(equalTo: container.topAnchor),
            videoSurface.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
        let exit = UIButton(type: .system)
        exit.configuration = .borderedProminent()
        exit.setTitle("✕", for: .normal)
        exit.addTarget(self, action: #selector(hideFullscreen), for: .touchUpInside)
        exit.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(exit)
        NSLayoutConstraint.activate([
            exit.topAnchor.constraint(equalTo: container.safeAreaLayoutGuide.topAnchor, constant: 16),
            exit.trailingAnchor.constraint(equalTo: container.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            exit.widthAnchor.constraint(equalToConstant: 44),
            exit.heightAnchor.constraint(equalToConstant: 44)
        ])
        fullscreenExitButton = exit
        setNeedsStatusBarAppearanceUpdate()
        setNeedsUpdateOfHomeIndicatorAutoHidden()
    }
    @objc private func hideFullscreen() {
        guard let container = fullscreenContainer else { return }
        restoreInlineVideoSurface()
        container.removeFromSuperview()
        fullscreenContainer = nil
        fullscreenExitButton = nil
        setNeedsStatusBarAppearanceUpdate()
        setNeedsUpdateOfHomeIndicatorAutoHidden()
    }
    private func restoreInlineVideoSurface() {
        videoSurface.removeFromSuperview()
        inlineVideoContainer.addSubview(videoSurface)
        NSLayoutConstraint.activate([
            videoSurface.leadingAnchor.constraint(equalTo: inlineVideoContainer.leadingAnchor),
            videoSurface.trailingAnchor.constraint(equalTo: inlineVideoContainer.trailingAnchor),
            videoSurface.topAnchor.constraint(equalTo: inlineVideoContainer.topAnchor),
            videoSurface.bottomAnchor.constraint(equalTo: inlineVideoContainer.bottomAnchor)
        ])
    }
    @objc private func networkNameChanged() { passwordLoadedForSSID = nil; loadWiFiPassword(); refreshNetworkSummary() }
    @objc private func loadWiFiPassword() {
        let ssid = ssidField.text ?? ""
        guard !ssid.isEmpty else { passwordField.text = ""; passwordLoadedForSSID = nil; return }
        guard passwordLoadedForSSID != ssid else { return }
        passwordField.text = (try? WiFiCredentials.password(for: ssid)) ?? ""
        passwordLoadedForSSID = ssid
    }
    private func refreshNetworkSummary() {
        let name = ssidField.text ?? ""
        let wiFi = ReceiverConfiguration.wifiIPv4Address() ?? CWL("未连接")
        var parts = [CWL("Wi-Fi：{1}", [name.isEmpty ? CWL("未设置") : name]), CWL("本机：{1}", [wiFi])]
        if outputMode == .browser, videoOutputSwitch.isOn { parts.append(CWL("接收页：{1}", [browserURL ?? CWL("不可用")])) }
        networkSummary.text = parts.joined(separator: "\n")
        networkSummary.font = .preferredFont(forTextStyle: .footnote)
        networkSummary.textColor = .secondaryLabel
        networkSummary.numberOfLines = 0
    }
    @objc private func detectNetwork() { refreshCurrentNetwork(requestPermission: true) }
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        refreshCurrentNetwork(requestPermission: false)
    }
    private func refreshCurrentNetwork(requestPermission: Bool) {
        if requestPermission, awaitingNetworkPermission { return }
        ssidField.text = ReceiverConfiguration.wifiIPv4Address() == nil ? ssidField.text : ssidField.text
        if requestPermission, #available(iOS 14.0, *),
           locationManager.authorizationStatus == .notDetermined {
            awaitingNetworkPermission = true
            locationManager.requestWhenInUseAuthorization()
            return
        }
        awaitingNetworkPermission = false
        refreshNetworkAddresses()
        refreshNetworkSummary()
    }
    @objc private func forgetWiFiPassword() {
        let ssid = ssidField.text ?? ""
        guard !ssid.isEmpty else { return }
        try? WiFiCredentials.remove(for: ssid)
        WiFiPresetStore.remove(ssid)
        passwordField.text = ""
        passwordLoadedForSSID = nil
        if let next = WiFiPresetStore.selected() { applyWiFiPreset(next) }
        refreshNetworkSummary()
    }
    private func saveSettings(_ config: ReceiverConfiguration) -> Bool {
        let defaults = UserDefaults.standard
        defaults.set(config.name, forKey: "receiverName")
        defaults.set(config.ssid, forKey: "wifiSSID")
        defaults.set(Int(config.wifiChannel), forKey: "wifiChannel")
        defaults.set(config.audioEnabled, forKey: "audioEnabled")
        UserDefaults.standard.set(outputMode.rawValue, forKey: "headUnitOutputV2")
        defaults.set(ninebotAddressField.text ?? "", forKey: "ninebotAddress")
        return true
    }
    @objc private func testSameDeviceTransport() {
        guard !running, let identity else { return }
        var config = ReceiverConfiguration(name: nameField.text ?? "CarWithin", address: ipField.text ?? "",
            ssid: ssidField.text ?? "", password: passwordField.text ?? "", deviceID: ReceiverConfiguration.persistentDeviceID())
        sameDevice.start(configuration: config, identity: identity, expectsLocalControl: true)
    }
    private func loadIdentity() {
        let importing = ProcessInfo.processInfo.arguments.contains("--import-mfi-identity")
        do {
            if importing {
                identity = try AccessoryIdentityStore.importFromDocuments()
                log(CWL("MFi 身份验证通过并已保存到本机 Keychain"))
            } else if let keychainIdentity = try? AccessoryIdentityStore.load() {
                identity = keychainIdentity
                log(CWL("已从 Keychain 载入 MFi 身份，ECDSA 自检通过"))
            } else {
                identity = try AccessoryIdentityStore.loadFromBundle()
                log(CWL("已从内置资源载入 MFi 身份，ECDSA 自检通过"))
            }
        } catch {
            identity = nil
            log(CWL("请通过 Documents/IdentityImport 导入 certificate.p7b、leaf.cer 和 private.x963。错误：{1}", [String(describing: error.localizedDescription)]))
        }
    }
    @objc private func audioSettingChanged() {
        UserDefaults.standard.set(selectedSoundOutput.rawValue, forKey: "soundOutput")
        reloadVisibleSettings()
    }
    @objc private func receiverNameChanged() { refreshNetworkSummary() }

    // MARK: - 九号蓝牙车辆

    private func refreshNinebotVehicleAutoWake() {
        ninebotVehicleAutoWakeSwitch.isOn = UserDefaults.standard.object(forKey: ninebotVehicleAutoWakeKey) as? Bool ?? true
        ninebotVehicleButton.configuration?.subtitle = ninebotVehicle?.garage.selected?.name
        ninebotVehicleButton.isHidden = !supportsNinebotVehicle
        ninebotCardInstructions?.text = supportsNinebotVehicle ? Self.ninebotVehicleInstructions : ninebotInstructions
        if supportsNinebotVehicle {
            if ninebotVehicle == nil { setUpNinebotVehicle() }
            ninebotVehicleStatus.isHidden = ninebotVehicle?.garage.selected == nil && ninebotVehicle?.isPairing != true
        } else {
            ninebotVehicleStatus.isHidden = true
            stopVehicleProjection()
            if ninebotVehicle?.isPairing == true { ninebotVehicle?.cancelPairing() }
            ninebotVehicleObservation = nil
            ninebotVehicle = nil
        }
        refreshNinebotQuickRePairButton()
    }
    private func setUpNinebotVehicle() {
        let ninebotVehicle = NinebotVehicleConnection(profileSuffix: "five")
        self.ninebotVehicle = ninebotVehicle
        ninebotVehicle.onLog = { [weak self] in self?.log($0) }
        ninebotVehicle.onNavigationConfirmed = { [weak self, weak ninebotVehicle] in
            guard let self, let ninebotVehicle, self.ninebotVehicle === ninebotVehicle,
                  self.running, self.retriesNinebotNavigation else { return }
            self.receiver.ninebotNavigationConfirmed()
        }
        ninebotVehicleObservation = ninebotVehicle.$status
            .combineLatest(ninebotVehicle.$garage, ninebotVehicle.$phase, ninebotVehicle.$readyForButtonPress)
            .sink { [weak self] status, garage, _, readyForButton in
                guard let self else { return }
                self.ninebotVehicleButton.configuration?.subtitle = garage.selected?.name
                self.ninebotVehicleStatus.isHidden = garage.selected == nil && self.ninebotVehicle?.isPairing != true
                self.ninebotVehicleStatus.text = status
                self.ninebotVehicleStatus.textColor = readyForButton ? .systemGreen : .secondaryLabel
                self.ninebotVehicleStatus.font = readyForButton
                    ? .preferredFont(forTextStyle: .headline)
                    : .preferredFont(forTextStyle: .footnote)
                self.refreshNinebotQuickRePairButton()
            }
    }
    @objc private func ninebotVehicleAutoWakeChanged() {
        UserDefaults.standard.set(ninebotVehicleAutoWakeSwitch.isOn, forKey: ninebotVehicleAutoWakeKey)
        refreshNinebotVehicleAutoWake()
        reloadVisibleSettings()
    }
    @discardableResult
    private func beginVehicleProjection() -> Bool {
        guard supportsNinebotVehicle, let ninebotVehicle, ninebotVehicle.garage.selected != nil else { return false }
        if !requestedVehicleProjection {
            requestedVehicleProjection = true
            ninebotVehicle.startProjection()
        }
        return true
    }
    private func stopVehicleProjection() {
        guard requestedVehicleProjection else { return }
        requestedVehicleProjection = false
        ninebotVehicle?.stopProjection()
    }

    private func refreshNetworkAddresses() {
        if ipField.text?.isEmpty != false { ipField.text = ReceiverConfiguration.localIPv4Addresses().first }
        refreshNetworkSummary()
    }
    private func waitForLocalNetwork(waitingForVehicle: Bool) {
        guard !waitingForNetwork else { return }
        waitingForNetwork = true
        statusLabel.text = CWL("等待连接 Wi-Fi…")
        networkRestartCount = 0
        wifiPathMonitor.cancel()
        let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.waitingForNetwork else { return }
                self.waitingForNetwork = false
                monitor.cancel()
                self.wifiPathMonitor.start(queue: DispatchQueue(label: "CarWithin.wifiPath"))
                self.restartCarPlay(reason: CWL("Wi-Fi 已连接"))
            }
        }
        monitor.start(queue: DispatchQueue(label: "CarWithin.waitForWiFi"))
    }
    private func watchStartupAddress(_ initialAddress: String) {
        // 本机 IP 变化时重启，保证仪表能回连到正确地址。
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, self.running, self.localStartupID != nil else { return }
            let current = ReceiverConfiguration.wifiIPv4Address()
            if current != initialAddress, let current {
                self.restartCarPlay(reason: CWL("本机 Wi-Fi 地址已变化"))
            } else {
                self.watchStartupAddress(initialAddress)
            }
        }
    }

    private func stop(keepVehicleNavigation: Bool = false, preservingBackgroundAudio: Bool = false,
                      allowInstrumentAutoRestart: Bool = false) {
        if !keepVehicleNavigation { stopVehicleProjection() }
        running = false
        localStartupID = nil
        receiver.stop()
        sameDevice.stop()
        bluetooth.stop()
        controlBrowser.stop()
        receiverBrowser.stop()
        keepAlive.stop()
        pictureInPicture.stop()
        videoSurface.reset()
        antBMS.setReceiving(false)
        UIApplication.shared.isIdleTimerDisabled = false
        startButton.setTitle(CWL("启动本机 CarPlay"), for: .normal)
        startButton.configuration?.image = UIImage(systemName: "play.fill")
        modeControl.isEnabled = true
        setEditing(false)
        displayedVideo = false
        inlineVideoContainer.isHidden = true
        videoActions.isHidden = true
        controlBar.isHidden = true
        endProjectionActivity()
        statusLabel.text = CWL("CarPlay 已停止")
        refreshVideoOutputSummary()
        if allowInstrumentAutoRestart { pendingRestartReason = CWL("仪表连接中断，正在自动恢复") }
    }

    private func clearStartupHint() {
        startupHintTask?.cancel(); startupHintTask = nil
        startupHint.isHidden = true
    }
    private func scheduleStartupHint() {
        let generation = UUID(); startupHintGeneration = generation
        startupHintTask?.cancel()
        startupHint.text = CWL("首次连接可能需要几秒…")
        startupHint.isHidden = false
        startupHintTask = DispatchWorkItem { [weak self] in
            guard let self, self.startupHintGeneration == generation else { return }
            self.startupHint.isHidden = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: startupHintTask!)
    }

    @objc private func modeChanged() {
        guard !running else { return }
        controlBar.isHidden = true
        displayedVideo = false
        inlineVideoContainer.isHidden = true
        receiverPicker.isHidden = modeControl.selectedSegmentIndex != 2
        networkSummary.isHidden = false
        bluetoothSetupSwitch.isHidden = modeControl.selectedSegmentIndex != 0
        receiverBrowser.stop()
        if modeControl.selectedSegmentIndex == 2 { receiverBrowser.start() }
        statusLabel.text = modeControl.selectedSegmentIndex == 1
            ? CWL("点按「启动本机 CarPlay」开始") : CWL("等待连接…")
        refreshVideoOutputSummary()
        refreshNetworkSummary()
        reloadVisibleSettings()
    }
    private func setEditing(_ value: Bool) {
        // 保留入口以兼容调用点；本精简版不启用编辑态。
    }
    @objc private func willResignActive() {
        guard running else { return }
        updatePictureInPicturePolicy()
    }
    @objc private func becameActive() {
        guard running else { return }
        if pictureInPicture.isActive { pictureInPicture.stop() }
        refreshProjectionActivity(force: true)
    }
    @objc private func pictureInPictureTimingChanged() {
        UserDefaults.standard.set(pictureInPictureTiming.selectedSegmentIndex, forKey: "pictureInPictureTiming")
        didRequestImmediatePiP = false
        updatePictureInPicturePolicy()
    }
    private func updatePictureInPicturePolicy() {
        guard pictureInPictureTiming.selectedSegmentIndex == 2, running, displayedVideo,
              UIApplication.shared.applicationState == .active, !didRequestImmediatePiP else { return }
        didRequestImmediatePiP = true
        if !pictureInPicture.start() { statusLabel.text = CWL("暂时无法开启画中画") }
    }
    private func browserReportedDisplay(_ display: BrowserDisplay?, viewerID: UUID?) {
        guard outputMode == .browser else { return }
        if let display {
            reportedScreen = CarScreenStore.record(display)
        }
        if viewerID != nil { primaryViewer = viewerID }
    }
    private func scheduleScreenAdaptation() {
        screenAdaptation?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.adaptToPrimaryScreen() }
        screenAdaptation = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }
    private func adaptToPrimaryScreen() {
        guard outputMode == .browser, followsCarScreen, !running else { return }
        updateVideoAspect()
        reloadVisibleSettings()
    }
    private func browserStruggling(peer: String, reason: String) {
        guard running, outputMode == .browser else { return }
        log(CWL("浏览器 {1} 卡顿：{2}", [peer, reason]))
    }
    private func requestRestart(reason: String) {
        guard running else { return }
        restartCarPlay(reason: reason)
    }
    private func restartCarPlay(reason: String, forPerformance: Bool = false, preservingBackgroundAudio: Bool = false,
                                recoveringInstrument: Bool = false) {
        guard running else { return }
        log(CWL("正在重启 CarPlay：{1}", [reason]))
        autoRestarts += 1
        if forPerformance { lightLevel += 1 }
        let keepVehicle = recoveringInstrument
        stop(keepVehicleNavigation: keepVehicle, preservingBackgroundAudio: preservingBackgroundAudio)
        restartingAutomatically = true
        pendingRestartReason = reason
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self else { return }
            self.modeChanged()
            self.toggleReceiver()
        }
    }
    private func resumeLocalVideo() {
        videoSurface.resumeAfterBackground(skippedFrames: skippedLocalVideo)
        skippedLocalVideo = false
    }
    @objc private func foregrounded() {
        guard running else { return }
        resumeLocalVideo()
        updateProjectionActivity(projectionPhase ?? "video", force: true)
    }
    @objc private func backgrounded() {
        guard running else { return }
        updatePictureInPicturePolicy()
    }
    private var hasInstrument: Bool { outputMode.ninebotMode != nil }

    private func log(_ message: String) {
        log(message, completion: nil)
    }
    private func log(_ message: String, completion: (() -> Void)?) {
        let timestamp = logClock.string(from: Date())
        lines.append("\(timestamp)  \(message)"); if lines.count > 200 { lines.removeFirst(lines.count - 200) }
        if logView.window != nil {
            logView.text = lines.joined(separator: "\n")
            if !logView.text.isEmpty { logView.scrollRangeToVisible(NSRange(location: logView.text.utf16.count - 1, length: 1)) }
        }
        LocalDiagnosticLog.append("\(timestamp)  \(message)", completion: completion)
        NSLog("[CarWithin] %@", message)
    }

    // MARK: - 启动 / 停止

    @objc private func toggleReceiver() {
        if running || waitingForNetwork { stop(); return }
        let startupAt = ProcessInfo.processInfo.systemUptime
        if modeControl.selectedSegmentIndex == 1 { log("本机 CarPlay 启动计时：开始") }
        if !restartingAutomatically { networkRestartCount = 0 }
        clearStartupHint()
        updateCheckTask?.cancel()
        view.endEditing(true)
        refreshNetworkAddresses()
        let channel = UInt8(channelField.text ?? "") ?? 36
        guard (1...196).contains(channel) else {
            revealSettings(); statusLabel.text = CWL("兼容信道请输入 1–196，或留空使用默认值 36。"); return
        }
        let outputPort: UInt16?
        let httpsPort: UInt16?
        if outputMode == .browser && videoOutputSwitch.isOn {
            if let error = browserPortError {
                statusLabel.text = error
                revealSettings(output: true)
                return
            }
            outputPort = browserPort
            httpsPort = secureBrowserPort
        } else {
            outputPort = nil
            httpsPort = nil
        }
        let requiresWiFiCredentials = modeControl.selectedSegmentIndex != 0 || bluetoothSetupSwitch.isOn
        guard !requiresWiFiCredentials || openNetworkSwitch.isOn || !(passwordField.text ?? "").isEmpty else {
            stopVehicleProjection()
            statusLabel.text = CWL("请输入 Wi-Fi 密码；开放网络请选择“无密码”。")
            revealSettings(wifi: true); return
        }
        let password = !requiresWiFiCredentials || openNetworkSwitch.isOn ? "" : (passwordField.text ?? "")
        if modeControl.selectedSegmentIndex == 2 {
            guard let identity, let target = remoteTarget else {
                statusLabel.text = CWL("请先选择 iPad 接收端，并确保两台设备位于同一 Wi-Fi。"); return
            }
            let config = ReceiverConfiguration(name: target.name, address: target.address,
                ssid: ssidField.text ?? "", password: password, port: target.port,
                wifiChannel: channel, audioEnabled: false, videoOutputPort: nil, deviceID: target.deviceID)
            do { try config.validate(requiresLocalAddress: false) } catch {
                revealSettings(); statusLabel.text = error.localizedDescription; return
            }
            guard saveSettings(config) else { return }
            if keepAliveSwitch.isOn { keepAlive.start() }
            view.endEditing(true); running = true; modeControl.isEnabled = false; setEditing(false)
            antBMS.recordingVehicleName = headUnitOutput.selectedTitle
            antBMS.setReceiving(true)
            receiverPicker.isEnabled = false; receiverBrowser.stop()
            UIApplication.shared.isIdleTimerDisabled = true
            startButton.setTitle(CWL("停止 iPad 连接"), for: .normal)
            log(CWL("正在请求把本机 CarPlay 投送到 {1}（{2}:{3}）", [String(describing: target.name), String(describing: target.address), String(describing: target.port)]))
            sameDevice.start(configuration: config, identity: identity, expectsLocalControl: false)
            return
        }
        if modeControl.selectedSegmentIndex == 1 {
            guard let identity else { return }
            guard let address = ReceiverConfiguration.wifiIPv4Address() else {
                let waitingForVehicle = beginVehicleProjection()
                waitForLocalNetwork(waitingForVehicle: waitingForVehicle)
                return
            }
            var config = ReceiverConfiguration(name: nameField.text ?? "CarWithin", address: address,
                ssid: ssidField.text ?? "", password: password, wifiChannel: channel, audioEnabled: soundOutput != .phone || hasInstrument,
                videoOutputPort: outputPort, secureVideoOutputPort: httpsPort,
                deviceID: ReceiverConfiguration.persistentDeviceID())
            if !restartingAutomatically {
                autoRestarts = 0; lightLevel = 0; reportedScreen = nil; primaryViewer = nil
                browserBackgroundRecovery = .ready
                instrumentSourceRecovery = false
                instrumentRecoveryDeferred = false
            }
            configureDisplay(&config)
            do { try config.validate(requiresWiFiCredentials: requiresWiFiCredentials) } catch {
                stopVehicleProjection()
                log(CWL("无法启动本机 CarPlay：{1}", [String(describing: error.localizedDescription)]))
                revealSettings(); statusLabel.text = error.localizedDescription; return
            }
            liveDisplay = DisplayPlan(width: config.width, height: config.height, fps: config.maxFPS,
                                      codec: config.videoCodec, iconWidthMM: config.widthPhysicalMM)
            updateVideoAspect()
            guard saveSettings(config) else { stopVehicleProjection(); return }
            sessionHasVehicleButton = CarPlayInfo.vehicleButtonSize(in: config) != nil
            if keepAliveSwitch.isOn { keepAlive.start() }
            view.endEditing(true)
            running = true; modeControl.isEnabled = false; setEditing(false)
            antBMS.recordingVehicleName = headUnitOutput.selectedTitle
            antBMS.setReceiving(true)
            startButton.setTitle(CWL("停止 CarPlay"), for: .normal)
            startButton.configuration?.image = UIImage(systemName: "stop.fill")
            statusLabel.text = CWL("正在启动本机 CarPlay…")
            updateProjectionActivity(restartingAutomatically ? "reconnecting" : "connecting")
            UIApplication.shared.isIdleTimerDisabled = true
            let startupID = UUID()
            localStartupID = startupID
            receiver.onProjectionVideoReady = { [weak self] in
                guard let self, self.running, self.localStartupID == startupID else { return }
                let elapsed = Int((ProcessInfo.processInfo.systemUptime - startupAt) * 1000)
                self.log("本机 CarPlay 启动计时：收到首个视频关键帧，累计 \(elapsed) ms")
                self.sameDevice.didReceiveVideo()
                self.updateProjectionActivity("video")
            }
            receiver.onListening = { [weak self] port in
                guard let self, self.running, self.localStartupID == startupID else { return }
                let elapsed = Int((ProcessInfo.processInfo.systemUptime - startupAt) * 1000)
                self.log("本机 CarPlay 启动计时：控制监听就绪，累计 \(elapsed) ms")
                var live = config; live.port = port
                self.controlBrowser.start()
                self.sameDevice.start(configuration: live, identity: identity)
            }
            let requestNinebotNavigation: (() -> Void)? = retriesNinebotNavigation && ninebotVehicle?.garage.selected != nil
                ? { [weak self] in
                    guard let self, self.running, self.localStartupID == startupID,
                          self.retriesNinebotNavigation else { return }
                    self.ninebotVehicle?.retryNavigationForWiFiRecovery()
                } : nil
            receiver.start(configuration: config, identity: identity, preferredViewer: primaryViewer,
                           requestNinebotNavigation: requestNinebotNavigation)
            beginVehicleProjection()
            watchStartupAddress(address)
            return
        }
        guard let identity else { return }
        let addresses = ReceiverConfiguration.localIPv4Addresses()
        if !addresses.contains(ipField.text ?? "") { ipField.text = browserAddress ?? addresses.first }
        var config = ReceiverConfiguration(name: nameField.text ?? "CarWithin", address: ipField.text ?? "",
            ssid: ssidField.text ?? "", password: password, wifiChannel: channel, audioEnabled: soundOutput != .phone || hasInstrument,
            videoOutputPort: outputPort, secureVideoOutputPort: httpsPort,
            deviceID: ReceiverConfiguration.persistentDeviceID())
        configureDisplay(&config)
        do { try config.validate(requiresWiFiCredentials: requiresWiFiCredentials) } catch {
            statusLabel.text = error.localizedDescription
            log(CWL("无法启动：{1}", [String(describing: error.localizedDescription)]))
            revealSettings(wifi: config.ssid.isEmpty)
            return
        }
        guard saveSettings(config) else { return }
        sessionHasVehicleButton = CarPlayInfo.vehicleButtonSize(in: config) != nil
        if keepAliveSwitch.isOn { keepAlive.start() }
        view.endEditing(true)
        running = true; modeControl.isEnabled = false; setEditing(false)
        antBMS.recordingVehicleName = headUnitOutput.selectedTitle
        antBMS.setReceiving(true)
        startButton.setTitle(CWL("停止接收"), for: .normal)
        startButton.configuration?.image = UIImage(systemName: "stop.fill")
        UIApplication.shared.isIdleTimerDisabled = true; statusLabel.text = CWL("正在启动接收服务…")
        receiver.onListening = { [weak self] port in
            guard let self, self.running else { return }
            var live = config; live.port = port
            self.statusLabel.text = CWL("正在等待 iPhone 连接")
            if self.bluetoothSetupSwitch.isOn { self.bluetooth.start(configuration: live) }
        }
        receiver.start(configuration: config, identity: identity)
    }

    private var instrumentSourceRecovery = false
    private var instrumentRecoveryDeferred = false

    // MARK: - 设置面板

    private func onOff(_ toggle: UISwitch) -> () -> String? { { toggle.isOn ? CWL("开") : CWL("关") } }
    private func page(_ title: String, _ build: @escaping () -> [SettingsSection]) -> SettingsPageController {
        SettingsPageController(title: title, build: build)
    }
    private func ninebotVehiclePage() -> UIViewController {
        guard let ninebotVehicle else { return headUnitPage() }
        let controller = UIHostingController(rootView: NinebotVehiclePairingView(
            connection: ninebotVehicle, locked: running || waitingForNetwork
        ))
        controller.title = CWL("车辆配对")
        controller.navigationItem.largeTitleDisplayMode = .never
        return controller
    }
    private func ninebotVehicleLogPage() -> UIViewController {
        guard let ninebotVehicle else { return logPage() }
        let controller = UIHostingController(rootView: NinebotVehicleDiagnosticsLogView(
            connection: ninebotVehicle
        ))
        controller.title = CWL("九号蓝牙日志")
        controller.navigationItem.largeTitleDisplayMode = .never
        return controller
    }
    private func alert(_ title: String, _ message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: CWL("好"), style: .default))
        (settingsNavigation ?? self).present(alert, animated: true)
    }

    fileprivate func rootSettingsPage() -> SettingsPageController {
        page(CWL("设置")) { [unowned self] in
            var connection: [SettingsRow] = [
                .page(CWL("使用说明"), icon: ("book.fill", .systemOrange)) { [unowned self] in self.usagePage() }
            ]
            if modeControl.selectedSegmentIndex != 0 || bluetoothSetupSwitch.isOn {
                connection.append(.page(CWL("Wi-Fi 与网络"), icon: ("wifi", .systemBlue), detail: { [unowned self] in
                    self.running || self.waitingForNetwork ? nil : CWL("添加")
                }) { [unowned self] in self.wifiForm(adding: true) })
            }
            connection.append(.page(CWL("Wi-Fi 预设"), icon: ("list.bullet", .systemBlue), detail: { WiFiPresetStore.selected()?.ssid ?? CWL("未选择") }) { [unowned self] in self.presetsPage() })
            connection.append(.control(CWL("当前输出"), icon: ("point.3.connected.trianglepath.dotted", .systemIndigo), headUnitOutput))
            if supportsNinebotVehicle {
                connection.append(.page(CWL("车辆配对"), icon: ("scooter", .systemBlue), detail: { [unowned self] in
                    self.ninebotVehicle?.garage.selected?.name ?? CWL("未选车辆")
                }) { [unowned self] in self.ninebotVehiclePage() })
            }
            connection.append(.page(CWL("输出设置"), icon: ("slider.horizontal.3", .systemGray)) { [unowned self] in self.headUnitPage() })
            if outputMode == .browser {
                connection.append(.page(CWL("HTTPS 设置"), icon: ("lock.shield", .systemBlue)) { [unowned self] in self.httpsSettingsPage() })
            }
            return [
                SettingsSection(CWL("连接与输出"), connection),
                SettingsSection("CarPlay", [
                    .page(CWL("画面"), icon: ("rectangle.on.rectangle", .systemGreen), detail: { [unowned self] in
                        if self.outputMode.ninebotMode != nil { return CWL("848×480 · H.264 · 30 FPS") }
                        return self.followsCarScreen ? CWL("跟随车机") : self.resolutionControl.selectedTitle.components(separatedBy: "（").first
                    }) { [unowned self] in self.displayPage() },
                    .control(CWL("CarPlay 外观"), icon: ("circle.lefthalf.filled", .systemBlue), appearanceControl),
                    .page(CWL("声音"), icon: ("speaker.wave.2.fill", .systemOrange), detail: { [unowned self] in
                        self.soundOutput.title
                    }) { [unowned self] in self.soundPage() },
                    .control(CWL("驾驶位"), icon: ("steeringwheel", .systemTeal), driveControl),
                    .page(CWL("车辆名称与按钮"), icon: ("car.fill", .systemTeal)) { [unowned self] in self.vehiclePage() }
                ]),
                SettingsSection("电池", [
                    .page("电池与 BMS", icon: ("battery.100", .systemGreen)) { [unowned self] in self.antBMS.settingsPage() }
                ]),
                SettingsSection(CWL("后台与画中画"), footer: CWL("锁屏前，请在 iPhone「设置 › 通用 › CarPlay › CarWithin」中打开「锁定时允许 CarPlay」。后台运行会增加耗电。"), [
                    .control(CWL("锁屏与后台继续运行"), icon: ("lock.fill", .systemPurple), keepAliveSwitch),
                    .control(CWL("画中画开启时机"), icon: ("pip.fill", .systemIndigo), pictureInPictureTiming)
                ]),
                SettingsSection(CWL("支持"), [
                    .externalLink(CWL("关注作者"), icon: ("heart.fill", .systemRed), detail: CWL("抖音")) {
                        UIApplication.shared.open(Self.authorURL)
                    },
                    .page(CWL("请我喝杯咖啡"), icon: ("cup.and.saucer.fill", .systemOrange)) {
                        DeveloperSupportViewController()
                    },
                    .page(CWL("诊断与实验"), icon: ("stethoscope", .systemTeal), detail: {
                        LocalDiagnosticLog.isDebugModeEnabled ? CWL("调试模式已开启") : nil
                    }) { [unowned self] in self.diagnosticsPage() },
                    .page(CWL("关于"), icon: ("info.circle.fill", .systemGray)) { [unowned self] in self.aboutPage() }
                ])
            ]
        }
    }

    fileprivate func displayPage() -> SettingsPageController {
        page(CWL("画面")) { [unowned self] in
            if outputMode.ninebotMode != nil {
                return [
                    SettingsSection(CWL("九号 5 寸"), [
                        .info(CWL("仪表画面"), CWL("848×480 · H.264 · 最高 30 FPS"))
                    ]),
                    viewAreaSection(),
                    SettingsSection(CWL("图标"), [.control(CWL("CarPlay 图标大小"), icon: ("square.grid.2x2.fill", .systemPurple), iconSizeControl)])
                ]
            }
            var size: [SettingsRow] = [.control(CWL("画面尺寸"), icon: ("aspectratio.fill", .systemGreen), sizeModeControl)]
            if followsCarScreen {
                size.append(.page(CWL("车机屏幕"), icon: ("display", .systemGreen), detail: { [unowned self] in
                    self.targetScreen?.title ?? CWL("尚未记录")
                }) { [unowned self] in self.screensPage() })
            }
            size.append(.control(followsCarScreen ? CWL("最高分辨率") : CWL("分辨率"), icon: ("arrow.up.left.and.arrow.down.right", .systemGreen), resolutionControl))
            if !followsCarScreen {
                size.append(.control(CWL("画面比例"), icon: ("aspectratio", .systemGreen), aspectRatioControl))
            }
            if UIDevice.current.userInterfaceIdiom == .pad, modeControl.selectedSegmentIndex != 2 {
                size.append(.control(CWL("CarPlay 方向"), icon: ("rotate.right.fill", .systemGreen), orientationControl))
            }
            let plan = planDisplay(for: targetScreen)
            return [
                SettingsSection(footer: CWL("下次启动：{1}×{2} · {3} FPS · {4}", [String(describing: plan.width), String(describing: plan.height), String(describing: plan.fps), String(describing: plan.codec.displayName)]), size),
                SettingsSection(footer: CWL("自动帧率根据主网页选择 30 或 60 FPS。支持 H.265 的主网页会优先使用 H.265。"), [
                    .control(CWL("视频编码"), icon: ("film.fill", .systemGreen), codecControl),
                    .control(CWL("帧率"), icon: ("gauge.with.dots.needle.67percent", .systemGreen), frameRateControl)
                ]),
                SettingsSection(footer: CWL("浏览器画面持续卡顿时，自动以更轻的画面重启 CarPlay（先降到 30 FPS，再降到 720P），每次连接最多两次。"), [
                    .control(CWL("自动重启"), icon: ("arrow.clockwise", .systemGreen), autoRestartSwitch)
                ]),
                viewAreaSection(),
                SettingsSection(CWL("图标"), footer: CWL("图标越小，一页放下的越多。可以在「车机屏幕」为不同屏幕保存图标大小。"), [
                    .control(CWL("CarPlay 图标大小"), icon: ("square.grid.2x2.fill", .systemPurple), iconSizeControl)
                ]),
                SettingsSection(footer: editingLockedFooter, [])
            ].filter { !$0.rows.isEmpty || $0.footer != nil }
        }
    }

    private var editingLockedFooter: String {
        running ? CWL("停止 CarPlay 后可修改显示设置。") : ""
    }

    private func viewAreaSection() -> SettingsSection {
        SettingsSection(footer: CWL("只让 CarPlay 画在输出画面的一部分，其余留黑。"), [
            .page(CWL("CarPlay 显示区域"), icon: ("rectangle.inset.filled", .systemGreen), detail: { [unowned self] in
                let plan = self.planDisplay(for: self.targetScreen)
                let area = DisplayViewArea.load(output: self.outputMode.rawValue)
                guard !area.isFull else { return CWL("全屏") }
                let rect = area.rect(width: plan.width, height: plan.height)
                return "\(rect.width)×\(rect.height)"
            }) { [unowned self] in self.viewAreaPage() }
        ])
    }
    fileprivate func viewAreaPage() -> SettingsPageController {
        let output = outputMode.rawValue
        let preview = ViewAreaPreview()
        let summary = StatusLabel()
        summary.numberOfLines = 0
        summary.font = .preferredFont(forTextStyle: .footnote)
        summary.textColor = .secondaryLabel
        return page(CWL("CarPlay 显示区域")) { [unowned self] in
            let plan = self.planDisplay(for: self.targetScreen)
            func refresh() {
                let rect = DisplayViewArea.load(output: output).rect(width: plan.width, height: plan.height)
                preview.update(width: plan.width, height: plan.height, area: rect)
                summary.text = CWL("输出画面 {1}×{2}；CarPlay 区域 {3}×{4}，起点 ({5}, {6})。", [
                    String(plan.width), String(plan.height), String(rect.width), String(rect.height),
                    String(rect.x), String(rect.y)])
            }
            refresh()
            let current = DisplayViewArea.load(output: output)
            func margin(_ title: String, _ side: WritableKeyPath<DisplayViewArea, Int>, limit: Int) -> SettingsRow {
                let stepper = MarginStepper(maximum: limit)
                stepper.value = current[keyPath: side]
                stepper.isEnabled = !self.running
                stepper.addAction(UIAction { _ in
                    var area = DisplayViewArea.load(output: output)
                    area[keyPath: side] = stepper.value
                    area.save(output: output)
                    refresh()
                }, for: .valueChanged)
                return .control(title, stepper)
            }
            return [
                SettingsSection(self.headUnitOutput.selectedTitle, [.view(preview), .view(summary)]),
                SettingsSection(CWL("边距"), footer: CWL("按输出画面的像素计算，每种输出分别保存，下次启动 CarPlay 时生效。区域每边至少保留 320 像素。"), [
                    margin(CWL("左"), \.left, limit: plan.width),
                    margin(CWL("右"), \.right, limit: plan.width),
                    margin(CWL("上"), \.top, limit: plan.height),
                    margin(CWL("下"), \.bottom, limit: plan.height)
                ]),
                SettingsSection([.action(CWL("恢复全屏"), icon: ("arrow.up.left.and.arrow.down.right", .systemGray)) { [unowned self] in
                    guard !self.running else { return }
                    DisplayViewArea.full.save(output: output)
                    (self.settingsNavigation?.topViewController as? SettingsPageController)?.reload()
                }])
            ]
        }
    }

    fileprivate func screensPage() -> SettingsPageController {
        page(CWL("车机屏幕")) { [unowned self] in
            let screens = CarScreenStore.screens()
            let rows = screens.map { screen -> SettingsRow in
                var row = SettingsRow.action(screen.title) { CarScreenStore.setDefault(screen.key) }
                row.checked = { CarScreenStore.defaultKeyValue == screen.key }
                row.subtitle = { "\(screen.width)×\(screen.height) · \(screen.refreshHz) Hz" }
                return row
            }
            return [SettingsSection(footer: CWL("记录过的车机屏幕。选择一个作为下次启动的参考。"), rows)]
        }
    }

    private func screenIconSizePage(key: String, title: String) -> SettingsPageController {
        page(title) {
            guard let screen = CarScreenStore.screens().first(where: { $0.key == key }) else { return [] }
            let choices: [(title: String, width: Int?)] =
                [(CWL("跟随默认"), nil)] + ReceiverConfiguration.iconSizes.map { ($0.title, Optional($0.widthMM)) }
            let rows = choices.map { choice in
                var row = SettingsRow.action(choice.title) { CarScreenStore.setIconWidth(choice.width, for: key) }
                row.checked = { screen.iconWidthMM == choice.width }
                return row
            }
            return [SettingsSection(footer: CWL("设置会在下次使用这块屏幕时应用。"), rows)]
        }
    }

    // MARK: - 声音 / 车辆名称

    fileprivate func soundPage() -> SettingsPageController {
        page(CWL("声音")) { [unowned self] in
            guard outputMode == .browser else {
                let phone = SoundOutput.phone
                return [SettingsSection(footer: phone.explanation, [
                    .info(CWL("声音输出"), CWL("由 iPhone 输出")),
                    .info("当前声音路由", audioRouteDescription),
                    .control("选择耳机或扬声器", icon: ("headphones", .systemOrange), audioRoutePicker)
                ])]
            }
            let choices = SoundOutput.allCases.filter { output in
                switch output {
                case .carWithin: return receivesAudioFromAnotherDevice
                case .phone: return true
                case .browser: return videoOutputSwitch.isOn
                }
            }
            let rows = choices.map { output in
                let icons = ["speaker.wave.2.fill", "iphone", "wifi"]
                var row = SettingsRow.action(output.title, icon: (icons[output.rawValue], .systemOrange)) { [unowned self] in
                    guard !self.running else {
                        self.alert(CWL("请先停止 CarPlay"), CWL("停止后即可修改声音输出。"))
                        return
                    }
                    self.selectedSoundOutput = output
                    self.audioSettingChanged()
                }
                row.subtitle = { output.explanation }
                row.checked = { [unowned self] in self.soundOutput == output }
                return row
            }
            return [SettingsSection(footer: CWL("更改在下次启动 CarPlay 时生效。"), rows)]
        }
    }
    private let audioRoutePicker = AVRoutePickerView()
    private var audioRouteDescription: String {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portName)
        return outputs.isEmpty ? CWL("默认") : outputs.joined(separator: ", ")
    }

    private func savedSwitch(_ key: String, defaultValue: Bool = false, changed: @escaping (Bool) -> Void) -> UISwitch {
        let control = UISwitch()
        control.isOn = UserDefaults.standard.object(forKey: key) as? Bool ?? defaultValue
        control.addAction(UIAction { [weak control] _ in
            guard let control else { return }
            UserDefaults.standard.set(control.isOn, forKey: key)
            changed(control.isOn)
        }, for: .valueChanged)
        return control
    }

    private func projectionActivitySettingsRow() -> [SettingsRow] {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        if #available(iOS 16.2, *) {
            return [.page(CWL("灵动岛与实时活动"), icon: ("capsule.fill", .systemIndigo)) { [unowned self] in
                self.projectionActivitySettingsPage()
            }]
        }
        #endif
        return []
    }
    private func projectionActivitySettingsPage() -> SettingsPageController {
        page(CWL("灵动岛与实时活动")) { [unowned self] in
            let enabled = savedSwitch(projectionActivityEnabledKey, defaultValue: projectionActivityDefaultEnabled) { [weak self] active in
                guard let self else { return }
                if active { self.refreshProjectionActivity(force: true) }
                else { self.endProjectionActivity(clearPhase: false) }
            }
            let batteryOutput = savedSwitch(projectionBatteryOutputKey, defaultValue: projectsBatteryToActivity) { [weak self] _ in
                self?.refreshProjectionActivity(force: true)
            }
            let rows = projectionBatteryFields.map { field in
                SettingsRow.control(field.title, icon: ("battery.100", .systemGreen),
                    savedSwitch("projectionActivityBMS." + field.rawValue) { [weak self] _ in
                        self?.refreshProjectionActivity(force: true)
                    })
            }
            return [
                SettingsSection([
                    .control(CWL("显示实时活动"), icon: ("capsule.fill", .systemIndigo), enabled),
                    .control(CWL("在实时活动显示 BMS"), icon: ("battery.100", .systemGreen), batteryOutput)
                ]),
                SettingsSection(CWL("BMS 显示内容"), footer: CWL("未选项目时默认显示电量。"), rows)
            ]
        }
    }

    fileprivate func vehiclePage() -> SettingsPageController {
        page(CWL("车辆名称与按钮")) { [unowned self] in
            var sections: [SettingsSection] = []
            if modeControl.selectedSegmentIndex != 2 {
                sections.append(SettingsSection(footer: CWL("车辆名称显示在 iPhone 的 CarPlay 车辆列表中。"), [
                    .field(CWL("车辆名称"), nameField, placeholder: "CarWithin")
                ]))
            }
            var button: [SettingsRow] = [.control(CWL("显示车辆按钮"), icon: ("car.side.fill", .systemTeal), carButtonSwitch)]
            if let data = customVehicleIcon ?? Self.carButtonIcon, let image = UIImage(data: data) {
                let thumbnail = UIImageView(image: image)
                thumbnail.layer.cornerRadius = 8
                thumbnail.clipsToBounds = true
                thumbnail.widthAnchor.constraint(equalToConstant: 36).isActive = true
                thumbnail.heightAnchor.constraint(equalToConstant: 36).isActive = true
                let preview = UILabel()
                preview.text = customVehicleIcon == nil ? CWL("当前图标 · 默认") : CWL("当前图标 · 自选图片")
                preview.font = .preferredFont(forTextStyle: .body)
                let row = UIStackView(arrangedSubviews: [thumbnail, preview])
                row.spacing = 12; row.alignment = .center
                button.append(.view(row))
            }
            if importingVehicleIcon {
                button.append(.info(CWL("正在读取照片…"), ""))
            } else if !running {
                button.append(.action(CWL("从照片选择图标"), icon: ("photo", .systemBlue)) { [unowned self] in
                    self.pickVehicleIcon()
                })
                if customVehicleIcon != nil {
                    button.append(.action(CWL("恢复默认图标")) { [unowned self] in
                        UserDefaults.standard.removeObject(forKey: Self.customVehicleIconKey)
                        self.reloadVisibleSettings()
                    })
                }
            }
            let footer = running ? CWL("停止 CarPlay 后可更换图标。") : CWL("图片会居中裁成正方形，下次启动 CarPlay 时生效。")
            sections.append(SettingsSection(CWL("CarPlay 车辆按钮"), footer: footer, button))
            return sections
        }
    }
    private func pickVehicleIcon() {
        guard !running, !importingVehicleIcon else { return }
        var configuration = PHPickerConfiguration()
        configuration.filter = .images
        configuration.selectionLimit = 1
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = self
        (settingsNavigation ?? self).present(picker, animated: true)
    }

    // MARK: - Wi-Fi 表单与预设

    fileprivate func wifiForm(adding: Bool) -> SettingsPageController {
        page(adding ? CWL("添加 Wi-Fi") : CWL("Wi-Fi 与网络")) { [unowned self] in
            let ssid = SettingsRow.field(CWL("Wi-Fi 名称"), ssidField, placeholder: CWL("网络名称"))
            let passwordRow = SettingsRow.field(CWL("密码"), passwordField, placeholder: CWL("8–63 字节"))
            let channelRow = SettingsRow.field(CWL("兼容信道"), channelField, placeholder: "36")
            let openRow = SettingsRow.control(CWL("无密码网络"), icon: ("lock.open", .systemGreen), openNetworkSwitch)
            let saveRow = SettingsRow.action(CWL("保存预设"), icon: ("square.and.arrow.down", .systemBlue)) { [unowned self] in
                if self.saveCurrentWiFiPreset() { self.settingsNavigation?.popViewController(animated: true) }
            }
            let totalRows = adding ? 40 : 50
            return [
                SettingsSection(footer: CWL("iPhone 需实际加入该 Wi-Fi。有网、没网都能投屏。"), [ssid, passwordRow, openRow, channelRow]),
                SettingsSection([saveRow, .action(CWL("忘记当前网络密码"), destructive: true) { [unowned self] in self.forgetWiFiPassword() }]),
                SettingsSection(footer: passwordStatus.text ?? "", [])
            ]
        }
    }
    fileprivate func presetsPage() -> SettingsPageController {
        page(CWL("Wi-Fi 预设")) { [unowned self] in
            let presets = WiFiPresetStore.presets()
            var rows = presets.map { preset -> SettingsRow in
                var row = SettingsRow.action(preset.ssid) { [unowned self] in self.applyWiFiPreset(preset) }
                row.checked = { WiFiPresetStore.selected()?.ssid == preset.ssid }
                row.subtitle = { "\(CWL("信道")) \(preset.channel)" }
                return row
            }
            if rows.isEmpty { rows.append(.info(CWL("暂无预设"), CWL("在 Wi-Fi 与网络中添加。"))) }
            return [SettingsSection(footer: CWL("选择 iPhone 已加入的网络。"), rows)]
        }
    }

    // MARK: - 输出设置

    fileprivate func headUnitPage() -> SettingsPageController {
        page(CWL("输出设置")) { [unowned self] in self.headUnitConnectionSections() }
    }
    private func headUnitConnectionSections() -> [SettingsSection] {
        switch outputMode {
        case .browser: return browserOutputSections()
        case .ninebot:
            let startup = ninebotInstructions
            var instructions: [SettingsRow] = []
            if UIDevice.current.userInterfaceIdiom == .phone {
                instructions.append(.page(CWL("连接车辆蓝牙时打开 App"), icon: ("bolt.circle", .systemBlue)) { [unowned self] in
                    self.bikeLaunchAutomationPage()
                })
            }
            instructions.append(.control(CWL("九号蓝牙自动唤醒"), icon: ("antenna.radiowaves.left.and.right", .systemBlue), ninebotVehicleAutoWakeSwitch))
            if ninebotVehicle?.garage.selected == nil {
                instructions.append(.guide(CWL("启动顺序"), icon: ("play.circle", .systemBlue), startup))
                instructions.append(.guide(CWL("没有画面时"), icon: ("info.circle", .systemBlue),
                    CWL("保持 CarWithin 运行，再到九号出行开启投屏导航。仪表出画后，可尝试从多任务界面划掉九号出行。")))
            }
            instructions.append(.guide(CWL("端口被占用"), icon: ("exclamationmark.triangle", .systemOrange),
                CWL("若提示 UDP 5012 被占用，先停止 CarWithin，退出九号出行投屏导航及其他投屏 App，再重试。")))
            if let report = NinebotOutput.lastProjectionReport {
                instructions.append(.guide(CWL("最近一次投屏记录"), icon: ("doc.text", .systemGray), report))
            }
            return [
                SettingsSection(CWL("九号 5 寸"), [
                    .field(CWL("仪表 IP 地址"), ninebotAddressField, placeholder: "192.168.1.1"),
                    .note(ninebotStatus)
                ]),
                SettingsSection(CWL("使用说明"), instructions)
            ]
        }
    }

    private func bikeLaunchAutomationPage() -> SettingsPageController {
        page(CWL("连接车辆蓝牙时打开 App")) { [unowned self] in
            [SettingsSection(footer: CWL("需要自动投屏时，可在「快捷指令」中建立蓝牙连接自动化，打开 CarWithin。"), [
                .guide(CWL("选择车辆蓝牙"), icon: ("antenna.radiowaves.left.and.right", .systemBlue),
                       CWL("在「快捷指令」的「自动化」中轻点 +，选择「蓝牙」，再选择自己的车辆和连接时触发。")),
                .guide(CWL("添加打开 App 的操作"), icon: ("app", .systemIndigo),
                       CWL("在 iOS 17 或更高版本上选择「立即运行」。添加「打开 CarWithin」操作并保存。")),
                .externalLink(CWL("打开快捷指令"), icon: ("arrow.up.forward.app", .systemIndigo)) { [weak self] in
                    self?.openShortcutsForBikeLaunch()
                }
            ])]
        }
    }
    private func openShortcutsForBikeLaunch() {
        guard let navigation = settingsNavigation else { return }
        UIApplication.shared.open(URL(string: "shortcuts://")!) { [weak self, weak navigation] opened in
            guard let self, let navigation, self.settingsNavigation === navigation else { return }
            if opened {
                navigation.dismiss(animated: false) { self.settingsDismissed() }
            } else {
                self.alert(CWL("无法打开快捷指令"), CWL("请在 iPhone 上安装或打开 Apple 的「快捷指令」。"))
            }
        }
    }

    private func browserOutputSections() -> [SettingsSection] {
        let controls: [SettingsRow] = [
            .control(CWL("局域网接收页"), icon: ("globe", .systemTeal), videoOutputSwitch)
        ]
        let footer = videoOutputSwitch.isOn ? nil : CWL("开启后，同一局域网的浏览器可以查看并触控 CarPlay。")
        let browser = SettingsSection(footer: footer, controls)
        guard videoOutputSwitch.isOn else { return [browser] }
        var httpRows: [SettingsRow] = [.field(CWL("HTTP 端口"), videoOutputPortField), browserAddressRow(secure: false)]
        httpRows.append(.action(CWL("刷新地址"), icon: ("arrow.clockwise", .systemBlue)) { [unowned self] in
                self.refreshNetworkAddresses()
                self.reloadVisibleSettings()
            })
        httpRows.append(.action(CWL("在本机浏览器打开")) { [unowned self] in
            guard self.running, let url = self.localBrowserURL else {
                self.alert(CWL("请先启动 CarPlay"), CWL("启动后就可以在本机浏览器查看画面。"))
                return
            }
            UIApplication.shared.open(url)
        })
        return [
            browser,
            SettingsSection(CWL("HTTP · 兼容模式"), httpRows),
            SettingsSection(CWL("高级"), footer: CWL("浏览器性能默认自动。"), [
                .control(CWL("浏览器性能"), icon: ("speedometer", .systemBlue), performanceControl),
                .control(CWL("显示触摸点"), icon: ("hand.tap.fill", .systemOrange), showTouchesSwitch)
            ])
        ]
    }

    @objc private func httpsModeChanged() {
        guard !running else { httpsMode.selectedSegmentIndex = HTTPSConfiguration.mode.rawValue; return }
        HTTPSConfiguration.mode = HTTPSConfiguration.Mode(rawValue: httpsMode.selectedSegmentIndex) ?? .local
        refreshVideoOutputSummary(); reloadVisibleSettings()
    }
    @objc private func saveHTTPSFields() {
        guard !running else { return }
        let input = httpsDomainField.text ?? ""
        if let domain = HTTPSConfiguration.normalizedDomain(input) {
            HTTPSConfiguration.domain = domain
        } else if input.isEmpty { HTTPSConfiguration.domain = "" }
        else { httpsStatus.text = CWL("域名格式应为 name.duckdns.org，不包含协议或端口。"); return }
        do {
            try HTTPSConfiguration.saveSecret(Data((httpsTokenField.text ?? "").utf8), name: "duckToken")
            httpsStatus.text = CWL("配置已保存，停止并重新启动 CarPlay 后使用新证书或地址。")
        } catch { httpsStatus.text = CWL("无法安全保存 Token，请重试。") }
        refreshVideoOutputSummary()
    }
    fileprivate func httpsSettingsPage() -> SettingsPageController {
        let controller = page(CWL("HTTPS 设置")) { [unowned self] in
            self.httpsMode.isEnabled = !self.running
            self.httpsDomainField.isEnabled = !self.running
            self.httpsTokenField.isEnabled = !self.running
            var sections = [SettingsSection(CWL("地址与证书"), footer: self.editingLockedFooter, [
                .control(CWL("地址方案"), icon: ("globe", .systemTeal), self.httpsMode),
                .field(CWL("HTTPS 端口"), self.secureVideoOutputPortField), self.browserAddressRow(secure: true)
            ])]
            switch HTTPSConfiguration.mode {
            case .local, .sslip:
                sections.append(SettingsSection(footer: CWL("在接收设备的 HTTP 页面点「配置 HTTPS」，安装并信任证书。"), [
                    .page(CWL("证书安装说明"), icon: ("doc.text", .systemBlue)) { [unowned self] in self.httpsHelpPage() }
                ]))
            case .duckDNS:
                sections.append(SettingsSection("DuckDNS", footer: CWL("先在 duckdns.org 注册自己的域名。Token 请像密码一样保管。"), [
                    .externalLink(CWL("注册或管理域名"), icon: ("link", .systemBlue)) { UIApplication.shared.open(URL(string: "https://www.duckdns.org")!) },
                    .field(CWL("域名"), self.httpsDomainField, placeholder: "name.duckdns.org"),
                    .field("Token", self.httpsTokenField),
                    .action(CWL("更新到当前 IP")) { [unowned self] in self.updateDuckDNS() }
                ]))
            }
            sections.append(SettingsSection([.note(self.httpsStatus), .note(self.portStatus)]))
            return sections
        }
        controller.onLeave = { [weak self] in self?.saveHTTPSFields() }
        return controller
    }
    private func httpsHelpPage() -> SettingsPageController {
        page(CWL("HTTPS 低延迟")) {
            [
                SettingsSection(CWL("从 HTTP 接收页开始"), footer: CWL("在接收设备上打开 HTTP 接收页，点「配置 HTTPS」，再按页面步骤为该设备安装证书。"), []),
                SettingsSection(CWL("iPhone 和 iPad"), footer: CWL("下载描述文件后在系统设置安装，再前往「证书信任设置」开启完全信任。"), []),
                SettingsSection("Android", footer: CWL("下载 Android 证书，在系统设置中安装为 CA 证书。"), [])
            ]
        }
    }
    private func updateDuckDNS() {
        guard !running, let address = browserAddress else { httpsStatus.text = CWL("请先停止 CarPlay，并连接 Wi-Fi。"); return }
        saveHTTPSFields()
        guard HTTPSConfiguration.normalizedDomain(httpsDomainField.text ?? "") != nil else { return }
        httpsStatus.text = CWL("正在更新解析…")
        Task { [weak self] in
            do { try await HTTPSConfiguration.updateDNS(address: address); self?.httpsStatus.text = CWL("解析已更新到 {1}", [String(describing: address)]) }
            catch { self?.httpsStatus.text = error.localizedDescription }
        }
    }
    private func browserAddressRow(secure: Bool) -> SettingsRow {
        let address = { [unowned self] in secure ? self.secureBrowserURL : self.browserURL }
        var row = SettingsRow.action(secure ? CWL("复制 HTTPS 地址") : CWL("复制 HTTP 地址")) { [unowned self] in
            self.copySettingsAddress(address())
        }
        row.subtitle = { address() ?? CWL("地址暂不可用") }
        return row
    }
    private func copySettingsAddress(_ url: String?) {
        guard let url else {
            alert(CWL("无法复制地址"), browserPortError ?? CWL("请先连接 Wi-Fi。"))
            return
        }
        UIPasteboard.general.string = url
        alert(CWL("已复制"), url)
    }

    // MARK: - 日志 / 诊断 / 关于

    fileprivate func logPage() -> SettingsPageController {
        let controller = page(CWL("日志")) { [unowned self] in
            let debugEnabled = LocalDiagnosticLog.isDebugModeEnabled
            let footer = debugEnabled
                ? CWL("最近 200 条。调试模式已开启，可以查看和分享已存储的日志。")
                : CWL("最近 200 条。调试模式已关闭，诊断日志仍可导出。")
            return [
                SettingsSection(footer: footer, [.view(logView)]),
                SettingsSection([
                    .action(CWL("复制日志"), icon: ("doc.on.doc.fill", .systemBlue)) { [unowned self] in
                        self.copyLog(); self.alert(CWL("已复制"), CWL("日志已复制到剪贴板。"))
                    },
                    .action(CWL("导出诊断日志"), icon: ("square.and.arrow.up", .systemBlue)) { [unowned self] in
                        self.exportOrShareSessionLogs()
                    },
                    .page(CWL("调试模式"), icon: ("ant.fill", .systemOrange), detail: {
                        LocalDiagnosticLog.isDebugModeEnabled ? CWL("已开启") : CWL("已关闭")
                    }) { [unowned self] in self.debugModePage() }
                ])
            ]
        }
        logView.constraints.filter { $0.firstAttribute == .height }.forEach { $0.constant = 380 }
        controller.onAppear = { [unowned self] in
            self.logView.text = self.lines.joined(separator: "\n")
            if !self.logView.text.isEmpty { self.logView.scrollRangeToVisible(NSRange(location: self.logView.text.utf16.count - 1, length: 1)) }
        }
        return controller
    }
    @objc private func copyLog() { UIPasteboard.general.string = lines.joined(separator: "\n") }
    private func exportOrShareSessionLogs() {
        LocalDiagnosticLog.export { [weak self] url in
            guard let self else { return }
            if let url {
                self.presentShareSheet(for: url)
                return
            }
            LocalDiagnosticLog.exportTransientLines(self.lines) { [weak self] transientURL in
                guard let self else { return }
                guard let transientURL else {
                    self.alert(CWL("暂无日志"), CWL("当前没有可导出的日志。"))
                    return
                }
                self.presentShareSheet(for: transientURL)
            }
        }
    }
    fileprivate func debugModePage() -> SettingsPageController {
        page(CWL("调试模式")) { [unowned self] in
            let sizeDetail: () -> String? = { DiagnosticLogStore.formatByteCount(LocalDiagnosticLog.storageSummary().totalBytes) }
            let fileDetail: () -> String? = {
                let count = LocalDiagnosticLog.storageSummary().fileCount
                return count > 0 ? CWL("{1} 个文件", [String(count)]) : CWL("暂无文件")
            }
            return [
                SettingsSection(footer: CWL("开启后最多保留 4 天的日志。"), [.control(CWL("调试模式"), icon: ("ant.fill", .systemOrange), self.debugModeSwitch)]),
                SettingsSection(CWL("日志存储"), footer: CWL("清理将删除已保留在存储中的全部日志文件。"), [
                    SettingsRow(title: CWL("日志存储占用"), detail: sizeDetail, kind: .info),
                    .page(CWL("查看日志"), icon: ("doc.text.magnifyingglass", .systemBlue), detail: fileDetail) { DebugLogViewerController() },
                    .action(CWL("分享日志"), icon: ("square.and.arrow.up", .systemBlue)) { [unowned self] in self.shareStoredLogs() },
                    .action(CWL("一键清理日志"), icon: ("trash.fill", .systemRed), destructive: true) { [unowned self] in self.clearStoredLogs() }
                ])
            ]
        }
    }
    @objc private func debugModeChanged() {
        let enabled = debugModeSwitch.isOn
        LocalDiagnosticLog.isDebugModeEnabled = enabled
        if enabled {
            log(CWL("调试模式已开启，正在保留更多诊断日志")) { [weak self] in
                (self?.settingsNavigation?.topViewController as? SettingsPageController)?.refreshDetails()
            }
        }
    }
    private func shareStoredLogs() {
        LocalDiagnosticLog.export { [weak self] url in
            guard let self else { return }
            guard let url else {
                self.alert(CWL("暂无已存储的日志"), CWL("请先开启「调试模式」并运行后再分享，或在「日志」页面复制当前会话日志。"))
                return
            }
            self.presentShareSheet(for: url)
        }
    }
    private func clearStoredLogs() {
        LocalDiagnosticLog.clear { [weak self] in
            guard let self else { return }
            self.reloadVisibleSettings()
            self.alert(CWL("已清理"), CWL("已清空全部存储日志文件。"))
        }
    }
    private func presentShareSheet(for url: URL) {
        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        var presenter: UIViewController = self
        while let next = presenter.presentedViewController { presenter = next }
        sheet.popoverPresentationController?.sourceView = presenter.view
        sheet.popoverPresentationController?.sourceRect = CGRect(
            x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 1, height: 1
        )
        presenter.present(sheet, animated: true)
    }
    fileprivate func diagnosticsPage() -> SettingsPageController {
        page(CWL("诊断与实验")) { [unowned self] in
            [
                SettingsSection(footer: CWL("诊断信息可帮助排查投屏问题。"), [
                    .info(CWL("输出"), headUnitOutput.selectedTitle),
                    .info(CWL("本机 IP"), ReceiverConfiguration.wifiIPv4Address() ?? CWL("未连接")),
                    .info(CWL("应用版本"), installedAppVersion),
                    .page(CWL("九号蓝牙日志"), icon: ("antenna.radiowaves.left.and.right", .systemBlue)) { [unowned self] in self.ninebotVehicleLogPage() }
                ])
            ]
        }
    }

    fileprivate func aboutPage() -> SettingsPageController {
        page(CWL("关于")) { [unowned self] in
            [
                SettingsSection(CWL("CarWithin"), [
                    .info(CWL("版本"), installedAppVersion),
                    .info(CWL("输出"), CWL("浏览器 / 九号 5 寸"))
                ]),
                SettingsSection(CWL("项目"), aboutLinks())
            ]
        }
    }
    private func aboutLinks() -> [SettingsRow] {
        [
            .externalLink(CWL("GitHub 项目"), icon: ("chevron.left.forwardslash.chevron.right", .systemIndigo)) {
                UIApplication.shared.open(Self.projectURL)
            },
            .action(CWL("检查更新"), icon: ("arrow.clockwise.circle.fill", .systemBlue), detail: { [unowned self] in
                self.checkingForUpdates ? CWL("检查中…") : nil
            }) { [unowned self] in self.checkForUpdates() },
            .action(CWL("版本记录"), icon: ("clock.arrow.circlepath", .systemPurple)) { [unowned self] in
                self.showVersionHistory()
            },
            .page(CWL("赞赏与支持"), icon: ("hands.sparkles.fill", .systemOrange)) { ContributionsViewController() }
        ]
    }
    private func usagePage() -> SettingsPageController {
        page(CWL("使用说明")) {
            [
                SettingsSection(CWL("1. 先连 Wi-Fi"), [
                    .guide(CWL("让 iPhone 加入 Wi-Fi"), icon: ("wifi", .systemBlue),
                           CWL("运行 CarWithin 的 iPhone 需要实际加入 Wi-Fi，自己开热点不能代替这一步。")),
                    .guide(CWL("选择同名预设"), icon: ("list.bullet", .systemBlue),
                           CWL("在「Wi-Fi 预设」选择刚连的网络。第一次用，在「Wi-Fi 与网络」添加。"))
                ]),
                SettingsSection(CWL("2. 选一种输出"), [
                    .guide(CWL("浏览器"), icon: ("globe", .systemTeal),
                           CWL("车机连同一个 Wi-Fi。在「当前输出」选浏览器，启动 CarPlay，再用车机打开首页显示的 HTTP 地址。")),
                    .guide(CWL("九号 5 寸"), icon: ("scooter", .systemIndigo),
                           CWL("iPhone 加入仪表 Wi-Fi，打开仪表投屏页面后启动本机 CarPlay。"))
                ]),
                SettingsSection(CWL("3. 常见问题"), [
                    .guide(CWL("仪表没有画面"), icon: ("display", .systemPurple),
                           CWL("确认仪表已打开投屏，并在「输出设置」核对仪表 IP。先结束其他投屏。"))
                ])
            ]
        }
    }
    private var installedAppVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }
    private var canAutomaticallyCheckUpdates: Bool {
        UIApplication.shared.applicationState == .active && !running
            && viewIfLoaded?.window != nil && presentedViewController == nil
    }
    private func checkForUpdates(manual: Bool = true) {
        guard UIApplication.shared.applicationState == .active, !checkingForUpdates else { return }
        if !manual {
            guard canAutomaticallyCheckUpdates, AppUpdatePolicy().shouldCheck() else { return }
        }
        checkingForUpdates = true
        reloadVisibleSettings()
        updateCheckTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.checkingForUpdates = false
                self.updateCheckTask = nil
                self.reloadVisibleSettings()
            }
            do {
                let release = try await AppReleaseService().latest()
                try Task.checkCancellation()
                guard UIApplication.shared.applicationState == .active else { return }
                if manual {
                    guard self.settingsNavigation?.viewIfLoaded?.window != nil else { return }
                    AppUpdatePolicy().succeeded()
                    self.showVersionDetails(release, automatic: false)
                } else {
                    guard self.canAutomaticallyCheckUpdates else { return }
                    AppUpdatePolicy().succeeded()
                    if AppUpdatePolicy().shouldOffer(release, installedBuild: Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0") ?? 0) {
                        self.showVersionDetails(release, automatic: true)
                    }
                }
            } catch {
                if manual { self.alert(CWL("检查更新失败"), error.localizedDescription) }
            }
        }
    }
    private func showVersionHistory() {
        let controller = UIHostingController(rootView: NavigationStack { ReleaseHistoryView() })
        controller.title = CWL("版本记录")
        presentReleaseController(controller, automatic: false)
    }
    private func showVersionDetails(_ release: AppRelease, automatic: Bool) {
        let details = ReleaseDetailView(
            release: release, installed: installedAppVersion, latestTag: release.tag_name,
            canDownload: { [weak self] in
                self?.running == false && UIApplication.shared.applicationState == .active
            }, automatic: automatic, close: { [weak self] in
                self?.updateSheet?.dismiss(animated: true)
            })
        presentReleaseController(UIHostingController(rootView: NavigationStack { details }), automatic: automatic)
    }
    private func presentReleaseController(_ controller: UIViewController, automatic: Bool) {
        let presenter = settingsNavigation ?? self
        guard presenter.presentedViewController == nil else { return }
        controller.modalPresentationStyle = .pageSheet
        controller.sheetPresentationController?.detents = [.large()]
        updateSheet = controller
        updateSheetAutomatic = automatic
        controller.presentationController?.delegate = self
        presenter.present(controller, animated: true)
    }
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        if presentationController.presentedViewController === updateSheet { updateSheet = nil }
    }

    // MARK: - 设置导航

    @objc private func toggleSettings() { revealSettings() }
    func revealSettings(wifi: Bool = false, output: Bool = false, vehicle: Bool = false) {
        if let navigation = settingsNavigation {
            navigation.popToRootViewController(animated: true)
        } else {
            let root = rootSettingsPage()
            let navigation = UINavigationController(rootViewController: root)
            navigation.modalPresentationStyle = .pageSheet
            navigation.sheetPresentationController?.detents = [.large()]
            present(navigation, animated: true)
            settingsNavigation = navigation
        }
        if vehicle { push(ninebotVehiclePage()) }
        else if output { push(headUnitPage()) }
        else if wifi { push(wifiForm(adding: true)) }
    }
    private func push(_ controller: UIViewController) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            self?.settingsNavigation?.pushViewController(controller, animated: true)
        }
    }
    func settingsDismissed() { settingsNavigation = nil }

    @objc private func headUnitOutputChanged() {
        guard !running else {
            // 运行中拒绝切换输出。
            headUnitOutput.selectedSegmentIndex = outputMode.menuIndex
            alert(CWL("请先停止 CarPlay"), CWL("停止后即可切换当前输出。"))
            return
        }
        saveHeadUnitOutput()
        refreshVideoOutputSummary()
        reloadVisibleSettings()
    }
    private func saveHeadUnitOutput() {
        UserDefaults.standard.set(outputMode.rawValue, forKey: "headUnitOutputV2")
        UserDefaults.standard.set(ninebotAddressField.text ?? "", forKey: "ninebotAddress")
        refreshVideoOutputSummary()
    }
    @objc private func ninebotVehicleAutoWakeValueChanged() { ninebotVehicleAutoWakeChanged() }

    // MARK: - 设置控件初始化

    fileprivate func configureSettingsControls() {
        headUnitOutput.groups = [ChoiceMenu.Group(title: CWL("可用输出"), indices: HeadUnitOutput.menuOrder.map(\.menuIndex))]
        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: "didApplyLeftHandDefaultV2") {
            defaults.set(false, forKey: "rightHandDrive"); defaults.set(true, forKey: "didApplyLeftHandDefaultV2")
        }
        if !defaults.bool(forKey: "didApplyBrowserDefaultV3") {
            defaults.set(true, forKey: "videoOutputEnabled"); defaults.set(60, forKey: "displayMaxFPS")
            defaults.set(true, forKey: "didApplyBrowserDefaultV3")
        }
        driveControl.selectedSegmentIndex = defaults.bool(forKey: "rightHandDrive") ? 1 : 0
        driveControl.addTarget(self, action: #selector(driveChanged), for: .valueChanged)
        orientationControl.selectedSegmentIndex = defaults.bool(forKey: "portraitDisplay") ? 1 : 0
        orientationControl.addTarget(self, action: #selector(orientationChanged), for: .valueChanged)
        resolutionControl.selectedSegmentIndex = min(ReceiverConfiguration.resolutions.count - 1, max(0,
            defaults.object(forKey: "displayResolutionIndex") as? Int ?? ReceiverConfiguration.defaultResolutionIndex))
        aspectRatioControl.selectedSegmentIndex = ReceiverConfiguration.aspectRatios.firstIndex {
            $0.title == defaults.string(forKey: "displayAspectRatio")
        }.map { $0 + 1 } ?? 0
        sizeModeControl.selectedSegmentIndex = defaults.object(forKey: "displaySizeMode") as? Int ?? 0
        frameRateControl.selectedSegmentIndex = [0: 0, 30: 1, 60: 2][defaults.object(forKey: "displayMaxFPS") as? Int ?? 60] ?? 2
        codecControl.selectedSegmentIndex = ["auto": 0, "h264": 1, "h265": 2][defaults.string(forKey: "videoCodec") ?? "h264"] ?? 1
        let savedWidth = defaults.object(forKey: "widthPhysicalMM") as? Int ?? CarPlayInfo.defaultWidthPhysicalMM
        iconSizeControl.selectedSegmentIndex = ReceiverConfiguration.iconSizes.firstIndex { $0.widthMM == savedWidth } ?? 1
        performanceControl.selectedSegmentIndex = BrowserPerformance.allCases.firstIndex(of:
            BrowserPerformance(rawValue: defaults.string(forKey: "browserPerformance") ?? "") ?? .auto) ?? 0
        autoRestartSwitch.isOn = defaults.object(forKey: "autoRestart") as? Bool ?? false
        showTouchesSwitch.isOn = defaults.bool(forKey: "showTouches")
        carButtonSwitch.isOn = defaults.object(forKey: "carButton") as? Bool ?? true
        let displayControls: [UIControl] = [resolutionControl, aspectRatioControl, sizeModeControl, frameRateControl, codecControl, iconSizeControl,
                                            performanceControl, autoRestartSwitch, showTouchesSwitch, carButtonSwitch]
        displayControls.forEach { $0.addTarget(self, action: #selector(displaySettingChanged), for: .valueChanged) }
        appearanceControl.selectedSegmentIndex = defaults.integer(forKey: "carPlayAppearance")
        appearanceControl.addTarget(self, action: #selector(appearanceChanged), for: .valueChanged)
        passwordField.isSecureTextEntry = true
        httpsMode.selectedSegmentIndex = HTTPSConfiguration.mode.rawValue
        httpsMode.addTarget(self, action: #selector(httpsModeChanged), for: .valueChanged)
        httpsDomainField.text = HTTPSConfiguration.domain
        httpsDomainField.keyboardType = .URL
        httpsTokenField.isSecureTextEntry = true
        httpsStatus.text = CWL("修改地址或证书后，重新启动 CarPlay 生效。")
        httpsTokenField.text = (try? HTTPSConfiguration.secret("duckToken")).flatMap { String(data: $0, encoding: .utf8) }
        httpsDomainField.addTarget(self, action: #selector(saveHTTPSFields), for: .editingDidEnd)
        httpsTokenField.addTarget(self, action: #selector(saveHTTPSFields), for: .editingDidEnd)
        ipField.keyboardType = .decimalPad
        let legacyPiPEnabled = defaults.object(forKey: "pictureInPictureEnabled") as? Bool ?? true
        pictureInPictureTiming.selectedSegmentIndex = defaults.object(forKey: "pictureInPictureTiming") as? Int ?? (legacyPiPEnabled ? 1 : 0)
        pictureInPictureTiming.addTarget(self, action: #selector(pictureInPictureTimingChanged), for: .valueChanged)
        keepAliveSwitch.isOn = defaults.object(forKey: "backgroundKeepAlive") as? Bool ?? true
        keepAliveSwitch.addTarget(self, action: #selector(keepAliveChanged), for: .valueChanged)
        debugModeSwitch.isOn = LocalDiagnosticLog.isDebugModeEnabled
        debugModeSwitch.addTarget(self, action: #selector(debugModeChanged), for: .valueChanged)
        let savedOutput = defaults.object(forKey: "headUnitOutputV2") as? Int ?? HeadUnitOutput.browser.rawValue
        let restoredOutput = HeadUnitOutput(rawValue: savedOutput) ?? .browser
        headUnitOutput.selectedSegmentIndex = HeadUnitOutput.menuOrder.firstIndex(of: restoredOutput) ?? HeadUnitOutput.browser.menuIndex
        headUnitOutput.addTarget(self, action: #selector(headUnitOutputChanged), for: .valueChanged)
        ninebotAddressField.text = defaults.string(forKey: "ninebotAddress") ?? "192.168.1.1"
        ninebotAddressField.keyboardType = .decimalPad
        ninebotAddressField.addTarget(self, action: #selector(saveHeadUnitOutput), for: .editingDidEnd)
        defaults.register(defaults: [Self.ninebotVehicleAutoWakeKey: true])
        ninebotVehicleAutoWakeSwitch.isOn = defaults.bool(forKey: Self.ninebotVehicleAutoWakeKey)
        ninebotVehicleAutoWakeSwitch.addTarget(self, action: #selector(ninebotVehicleAutoWakeChanged), for: .valueChanged)
        videoOutputSwitch.isOn = defaults.object(forKey: "videoOutputEnabled") as? Bool ?? true
        videoOutputSwitch.addTarget(self, action: #selector(videoOutputToggled), for: .valueChanged)
        videoOutputPortField.text = String(defaults.object(forKey: "videoOutputPort") as? Int ?? 9888)
        secureVideoOutputPortField.text = (defaults.object(forKey: "secureVideoOutputPort") as? Int).map { String($0) }
        for (field, label) in [(videoOutputPortField, CWL("HTTP 端口")), (secureVideoOutputPortField, CWL("HTTPS 端口"))] {
            field.keyboardType = .numberPad
            field.accessibilityLabel = label
            field.addTarget(self, action: #selector(videoOutputSettingChanged), for: .editingChanged)
            field.addTarget(self, action: #selector(saveBrowserPorts), for: .editingDidEnd)
            let toolbar = UIToolbar()
            toolbar.items = [.flexibleSpace(), UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak field] _ in
                field?.resignFirstResponder()
            })]
            toolbar.sizeToFit()
            field.inputAccessoryView = toolbar
        }
        nameField.addTarget(self, action: #selector(receiverNameChanged), for: .editingDidEnd)
        channelField.keyboardType = .numberPad
        [nameField, ipField, ssidField, passwordField, channelField, ninebotAddressField,
         videoOutputPortField, secureVideoOutputPortField, httpsDomainField, httpsTokenField].forEach {
            $0.returnKeyType = .done
            $0.addTarget($0, action: #selector(UIResponder.resignFirstResponder), for: .editingDidEndOnExit)
            if $0.inputAccessoryView == nil {
                let field = $0
                let toolbar = UIToolbar()
                toolbar.items = [.flexibleSpace(), UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak field] _ in
                    field?.resignFirstResponder()
                })]
                toolbar.sizeToFit()
                field.inputAccessoryView = toolbar
            }
        }
    }

    // MARK: - 分享与导入

    private static let carButtonIconData: Data? = UIImage(systemName: "car.side.fill")?
        .withRenderingMode(.alwaysTemplate)
        .pngData()
    private static var carButtonIcon: Data? { carButtonIconData }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        if url.pathExtension.lowercased() == "p12" || url.pathExtension.lowercased() == "pfx" {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                try HTTPSConfiguration.importCertificate(data, password: "")
                httpsStatus.text = CWL("证书已导入，启动 CarPlay 时校验。")
            } catch { httpsStatus.text = CWL("证书导入失败：{1}", [error.localizedDescription]) }
        }
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard let provider = results.first?.itemProvider,
              provider.canLoadObject(ofClass: UIImage.self) else { return }
        importingVehicleIcon = true
        provider.loadObject(ofClass: UIImage.self) { [weak self] image, _ in
            DispatchQueue.main.async {
                guard let self, let image = image as? UIImage,
                      let data = self.resizedIconData(image) else {
                    self?.importingVehicleIcon = false
                    return
                }
                UserDefaults.standard.set(data, forKey: Self.customVehicleIconKey)
                self.importingVehicleIcon = false
                self.reloadVisibleSettings()
            }
        }
    }
    private func resizedIconData(_ image: UIImage) -> Data? {
        let target = CGSize(width: 192, height: 192)
        let renderer = UIGraphicsImageRenderer(size: target)
        let rendered = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        return rendered.pngData()
    }
}
