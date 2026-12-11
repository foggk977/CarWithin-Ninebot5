import CoreImage
import Foundation
import ImageIO
import VideoToolbox

/// Runs codecs and UDP writes off the CarPlay receive queue.
/// 精简版：仅九号 5 寸（848×480 · H.264 Baseline · 30 FPS · UDP 5012/5013）。
final class NinebotOutput {
    static let width = 848
    static let height = 480
    static let fps = 30

    private static let reportKey = "ninebot5LastProjectionReport"
    static var lastProjectionReport: String? { UserDefaults.standard.string(forKey: reportKey) }

    /// Kept for source compatibility with existing callers/settings persistence.
    enum Mode {
        case fiveInch
    }

    /// Use the same source port, packet and reply parser as a running session.
    static func verifyInstrument(localIP: String, targetIP: String, mode: Mode = .fiveInch) -> Bool {
        do {
            let port = NinebotH264Packetizer.controlPort
            let socket = try NinebotUDPSocket(localIP: localIP, localPort: port, remoteIP: targetIP, remotePort: port)
            defer { socket.close() }
            let counter = UInt32.random(in: 1...UInt32.max)
            try socket.send(NinebotH264Packetizer.heartbeat(counter: counter), retryOnBackpressure: false)
            let deadline = ProcessInfo.processInfo.systemUptime + 0.6
            while ProcessInfo.processInfo.systemUptime < deadline {
                if let response = try socket.receive(),
                   NinebotH264Packetizer.heartbeatReplyCounter(response) == counter { return true }
                else { Thread.sleep(forTimeInterval: 0.02) }
            }
        } catch { return false }
        return false
    }

    private let queue = DispatchQueue(label: "CarWithin.ninebot", qos: .userInitiated)
    private var session: Session?

    private var bmsImage: CGImage?
    private var bmsConfiguration = ANTBMSCardConfiguration()

    func setBMSOverlay(_ image: CGImage?, configuration: ANTBMSCardConfiguration) {
        bmsImage = image; bmsConfiguration = configuration
        let current = session
        queue.async { current?.setBMSOverlay(image, configuration: configuration) }
    }

    deinit { stop() }

    func start(localAddress: String, targetAddress: String, mode: Mode = .fiveInch, onState: @escaping (String) -> Void,
               onLog: @escaping (String) -> Void, requestKeyframe: @escaping () -> Void,
               currentWiFiAddress: (() -> String?)? = nil, waitsForNavigationAfterLoss: Bool = false, requestNavigation: (() -> Void)? = nil, onTransportRecovered: ((String) -> Void)? = nil) {
        stop()
        let next = Session(queue: queue, targetAddress: targetAddress, onState: onState, onLog: onLog,
                           requestKeyframe: requestKeyframe, currentWiFiAddress: currentWiFiAddress,
                           waitsForNavigationAfterLoss: waitsForNavigationAfterLoss, requestNavigation: requestNavigation,
                           onTransportRecovered: onTransportRecovered)
        session = next
        let overlay = bmsImage, configuration = bmsConfiguration
        queue.async {
            next.setBMSOverlay(overlay, configuration: configuration)
            next.start(localAddress)
        }
    }

    func navigationConfirmed() {
        let current = session
        queue.async { current?.navigationConfirmed() }
    }

    func append(_ data: Data, codec: VideoCodec, keyframe: Bool) {
        guard codec == .h264 else { return }
        session?.append(data, keyframe: keyframe)
    }

    func stop() {
        guard let previous = session else { return }
        session = nil
        previous.cancel()
        queue.async { previous.close() }
    }

    private final class Session: @unchecked Sendable {
        let queue: DispatchQueue
        let onState: (String) -> Void
        let onLog: (String) -> Void
        let requestKeyframe: () -> Void
        private let targetAddress: String
        private let currentWiFiAddress: (() -> String?)?
        private let waitsForNavigationAfterLoss: Bool
        private let requestNavigation: (() -> Void)?
        private let onTransportRecovered: ((String) -> Void)?
        private var lastNavigationConfirmation = -Double.infinity
        private var recoveryAt: Double?
        private var recoveryNeedsNavigation = false
        private var waitingForRecoveryReply = false
        private var boundAddress: String?
        private var recoveryAttempt = 0
        private let lock = NSLock()
        private var cancelled = false
        private var acceptingFrames = true
        private var queued = 0
        private var skipping = false
        private var decoded: CVPixelBuffer?
        private var decodeError: Error?
        private var encoded: Result<H264EncodedFrame, Error>?

        private var timer: DispatchSourceTimer?
        private var video: NinebotUDPSocket?
        private var control: NinebotUDPSocket?
        private let packetizer = NinebotH264Packetizer()
        private static let replyTimeout: TimeInterval = 4
        private var pendingHeartbeats: [UInt32: TimeInterval] = [:]
        private var startupRetries = 0
        private var decoder: NinebotH264Decoder?
        private var encoder: H264Encoder?
        private var parameters = VideoParameterSets(codec: .h264)
        private var waitingForIDR = true
        private var latest: CVPixelBuffer?
        private let canvas = InstrumentVideoCanvas()
        private var fresh = false
        private var origin = ProcessInfo.processInfo.systemUptime
        private var lastFrame = -Double.infinity
        private var lastKeyframe = -Double.infinity
        private var lastCodecFailure = -Double.infinity
        private var nextHeartbeat = 0.0
        private var counter: UInt32 = 0
        private var lastReply: Double?
        private var sentPicture = false
        private var nextVideoFrame = 0.0
        private var status = ""

        init(queue: DispatchQueue, targetAddress: String,
             onState: @escaping (String) -> Void, onLog: @escaping (String) -> Void,
             requestKeyframe: @escaping () -> Void, currentWiFiAddress: (() -> String?)?,
             waitsForNavigationAfterLoss: Bool, requestNavigation: (() -> Void)?, onTransportRecovered: ((String) -> Void)?) {
            self.queue = queue
            self.targetAddress = targetAddress
            self.currentWiFiAddress = currentWiFiAddress
            self.waitsForNavigationAfterLoss = waitsForNavigationAfterLoss
            self.requestNavigation = requestNavigation
            self.onTransportRecovered = onTransportRecovered
            self.onState = onState
            self.onLog = onLog
            self.requestKeyframe = requestKeyframe
        }

        func setBMSOverlay(_ image: CGImage?, configuration: ANTBMSCardConfiguration) {
            canvas.setBMSOverlay(image, configuration: configuration)
            fresh = true
        }

        func start(_ local: String) {
            guard lock.withLock({ !cancelled && acceptingFrames }) else { return }
            do {
                try openTransport(local)
                report(CWL("等待九号仪表回应…"))
                onLog(CWL("九号 5 寸：UDP 5012/5013 · 848×480 · H.264 Baseline · 30 FPS"))
                scheduleTicks()
            } catch let error as NinebotSocketError where startupRetries < 8 && error.isAddressInUse {
                startupRetries += 1
                if startupRetries == 1 { onLog(error.localizedDescription) }
                report(CWL("投屏端口正在使用，正在等待释放…"))
                queue.asyncAfter(deadline: .now() + 1) { [weak self] in
                    guard let self else { return }
                    if let currentWiFiAddress = self.currentWiFiAddress {
                        guard let address = currentWiFiAddress() else {
                            self.beginTransportRecovery("等待仪表 Wi-Fi 恢复")
                            self.scheduleTicks()
                            return
                        }
                        self.start(address)
                    } else {
                        self.start(local)
                    }
                }
            } catch let error as NinebotSocketError where error.isRoutingError && currentWiFiAddress != nil {
                beginTransportRecovery(error.localizedDescription)
                scheduleTicks()
            } catch { fail(error) }
        }

        private func openTransport(_ local: String) throws {
            let videoPort = NinebotH264Packetizer.videoPort
            let controlPort = NinebotH264Packetizer.controlPort
            let videoSocket = try NinebotUDPSocket(localIP: local, localPort: videoPort, remoteIP: targetAddress, remotePort: videoPort)
            control = try NinebotUDPSocket(localIP: local, localPort: controlPort, remoteIP: targetAddress, remotePort: controlPort)
            video = videoSocket
            boundAddress = local
        }

        private func scheduleTicks() {
            guard timer == nil else { return }
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(33), leeway: .milliseconds(3))
            timer.setEventHandler { [weak self] in self?.tick() }
            self.timer = timer
            timer.resume()
        }

        func navigationConfirmed() {
            lastNavigationConfirmation = ProcessInfo.processInfo.systemUptime
            recoveryNeedsNavigation = false
        }

        private func beginTransportRecovery(_ reason: String, needsNavigation: Bool = false) {
            acknowledgedVideo = false
            video = nil
            control = nil
            recoveryNeedsNavigation = needsNavigation
            let delays = [1.5, 3.0, 5.0]
            let delay = delays[recoveryAttempt]
            recoveryAttempt = min(recoveryAttempt + 1, delays.count - 1)
            onLog("九号 UDP 暂停：\(reason)，\(delay) 秒后检查连接")
            report(CWL("仪表连接中断，正在等待恢复…"))
            recoveryAt = ProcessInfo.processInfo.systemUptime + delay
        }

        private func recoverTransportIfReady(at now: Double) {
            guard let recoveryAt, now >= recoveryAt else { return }
            self.recoveryAt = now + 2
            guard let local = currentWiFiAddress?() else { return }
            if recoveryNeedsNavigation {
                requestNavigation?()
            }
            do {
                try openTransport(local)
            } catch {
                beginTransportRecovery(error.localizedDescription)
                return
            }
            self.recoveryAt = nil
            origin = now
            waitingForRecoveryReply = true
            recoveryNeedsNavigation = false
            nextHeartbeat = 0
            lastReply = nil
            pendingHeartbeats.removeAll()
            sentPicture = false
            lastFrame = -.infinity
            lastKeyframe = -.infinity
            nextVideoFrame = 0
            onLog("九号 UDP 已重新绑定 5012/5013（本机 Wi-Fi \(local)），等待仪表回应")
            report(CWL("等待九号仪表回应…"))
        }

        private var active: Bool { lock.withLock { !cancelled } }

        func cancel() { lock.withLock { cancelled = true } }

        func append(_ data: Data, keyframe: Bool) {
            let (accepted, needsKeyframe) = lock.withLock {
                guard !cancelled, acceptingFrames else { return (false, false) }
                if queued >= 6 {
                    let request = !skipping
                    skipping = true
                    return (false, request)
                }
                guard !skipping || keyframe else { return (false, false) }
                skipping = false
                queued += 1
                return (true, false)
            }
            if needsKeyframe { requestKeyframe() }
            guard accepted else { return }
            queue.async { [self] in
                defer {
                    let needsKeyframe = lock.withLock {
                        queued -= 1
                        return queued == 0 && skipping && acceptingFrames && !cancelled
                    }
                    if needsKeyframe { requestKeyframe() }
                }
                guard lock.withLock({ !cancelled && acceptingFrames }) else { return }
                decode(data, keyframe: keyframe)
            }
        }

        private func decode(_ data: Data, keyframe: Bool) {
            do {
                var picture: [Data] = []
                for unit in try AnnexB.units(in: data) {
                    if VideoCodec.h264.parameterSet(unit) != nil {
                        if parameters.absorb(unit) { waitingForIDR = true }
                    } else { picture.append(unit) }
                }
                if waitingForIDR {
                    guard parameters.isComplete, keyframe, !picture.isEmpty else { return }
                    guard ProcessInfo.processInfo.systemUptime - lastCodecFailure >= 0.5 else {
                        requestKeyframe()
                        return
                    }
                    decoder?.invalidate()
                    decoder = try NinebotH264Decoder(configuration: parameters.decoderConfigurationRecord(),
                        output: { [weak self] image in
                            guard let self else { return }
                            self.lock.withLock { self.decoded = image }
                        }, failure: { [weak self] error in
                            guard let self else { return }
                            self.lock.withLock { self.decodeError = error }
                        })
                    waitingForIDR = false
                }
                guard let decoder, !picture.isEmpty else { return }
                try decoder.decode(AnnexB.lengthPrefixed(picture),
                    presentationTimeMicroseconds: Int64(ProcessInfo.processInfo.systemUptime * 1_000_000), isKeyframe: keyframe)
                decoder.waitForFrames()
                let (image, error) = lock.withLock {
                    defer { decoded = nil; decodeError = nil }
                    return (decoded, decodeError)
                }
                if let error { throw error }
                if let image {
                    latest = image
                    fresh = true
                }
            } catch {
                decoder?.invalidate()
                decoder = nil
                lock.withLock { decoded = nil; decodeError = nil }
                waitingForIDR = true
                logCodecFailure(CWL("解码"), error)
                requestKeyframe()
            }
        }

        private func tick() {
            guard active else { return }
            let now = ProcessInfo.processInfo.systemUptime
            recoverTransportIfReady(at: now)
            guard let video, let control else { return }
            do {
                if now >= nextHeartbeat {
                    if let currentWiFiAddress, currentWiFiAddress() != boundAddress {
                        beginTransportRecovery("Wi-Fi 地址已断开或改变", needsNavigation: needsNavigationForRecovery)
                        return
                    }
                    nextHeartbeat = now + 1
                    counter &+= 1
                    do {
                        try control.send(NinebotH264Packetizer.heartbeat(counter: counter))
                        pendingHeartbeats = pendingHeartbeats.filter { now - $0.value < Self.replyTimeout }
                        pendingHeartbeats[counter] = now
                    }
                    catch let error as NinebotSocketError where error.isTransient {}
                }
                for _ in 0..<8 {
                    guard let response = try control.receive() else { break }
                    if let reply = NinebotH264Packetizer.heartbeatReplyCounter(response) {
                        guard counter &- reply < 8, let sentAt = takeHeartbeat(reply, at: now) else { continue }
                        if now - (lastReply ?? -.infinity) >= Self.replyTimeout {
                            // The instrument may have missed every frame sent before it was ready.
                            lastFrame = -.infinity
                            lastKeyframe = -.infinity
                            sentPicture = false
                            onLog("九号 5 寸收到 RTCP 回应 #\(reply)")
                        }
                        confirmTransportRecovery()
                        recoveryAttempt = 0
                        lastReply = sentAt
                    }
                }
                if currentWiFiAddress != nil, let lastReply, now - lastReply >= Self.replyTimeout {
                    beginTransportRecovery("5 寸 RTCP 超时", needsNavigation: needsNavigationForRecovery)
                    return
                }
                if let lastReply, now - lastReply < 4 {
                    report(sentPicture ? CWL("仪表已回应，正在发送画面") : CWL("仪表已回应，等待发送画面…"))
                } else if now - origin > 4 {
                    report(CWL("未收到仪表回应，请检查 Wi-Fi 和仪表 IP。"))
                }
                guard !waitingForRecoveryReply, let latest, fresh || now - lastFrame >= 0.5 else { return }
                lastFrame = now
                fresh = false
                guard let frame = encode(latest, at: now) else { return }
                let timestamp = UInt32(truncatingIfNeeded: Int64(now * 1_000))
                let packets = packetizer.packets(for: frame.data, timestampMilliseconds: timestamp,
                                                isKeyframe: frame.isKeyframe, repeatKeyframe: false)
                do {
                    for (index, packet) in packets.enumerated() {
                        guard active else { return }
                        try video.send(packet)
                        if packets.count > 12, index + 1 < packets.count, (index + 1).isMultiple(of: 8) {
                            usleep(750)
                        }
                    }
                    sentPicture = true
                    if frame.isKeyframe { lastKeyframe = now }
                } catch let error as NinebotSocketError where error.isTransient {
                    lastKeyframe = -.infinity
                }
            } catch { handleTransportError(error) }
        }

        private func takeHeartbeat(_ counter: UInt32, at now: TimeInterval) -> TimeInterval? {
            guard let sentAt = pendingHeartbeats.removeValue(forKey: counter),
                  sentAt > (lastReply ?? -.infinity), now - sentAt < Self.replyTimeout else { return nil }
            return sentAt
        }

        private func confirmTransportRecovery() {
            guard waitingForRecoveryReply, let boundAddress else { return }
            waitingForRecoveryReply = false
            requestKeyframe()
            onTransportRecovered?(boundAddress)
        }

        private var needsNavigationForRecovery: Bool {
            waitsForNavigationAfterLoss && lastNavigationConfirmation <= (lastReply ?? -.infinity)
        }

        private func handleTransportError(_ error: Error) {
            if currentWiFiAddress != nil, (error as? NinebotSocketError)?.requiresRebind == true {
                beginTransportRecovery(error.localizedDescription, needsNavigation: needsNavigationForRecovery)
            } else {
                fail(error)
            }
        }

        private func encode(_ image: CVPixelBuffer, at now: Double) -> H264EncodedFrame? {
            do {
                if encoder == nil {
                    guard now - lastCodecFailure >= 0.5 else { return nil }
                    encoder = try H264Encoder(width: NinebotOutput.width, height: NinebotOutput.height, fps: NinebotOutput.fps,
                                              bitrate: 1_500_000, profileLevel: kVTProfileLevel_H264_Baseline_AutoLevel) { [weak self] result in
                        guard let self else { return }
                        self.lock.withLock { self.encoded = result }
                    }
                    lastKeyframe = -.infinity
                }
                guard let encoder else { return nil }
                try encoder.encode(try fittedImage(image), presentationTime: CMTime(seconds: now, preferredTimescale: 1_000_000),
                                   forceKeyframe: now - lastKeyframe >= 0.5)
                encoder.complete()
                let result = lock.withLock {
                    defer { encoded = nil }
                    return encoded
                }
                return try result?.get()
            } catch H264EncoderError.frameDropped {
                return nil
            } catch {
                encoder?.invalidate()
                encoder = nil
                lock.withLock { encoded = nil }
                logCodecFailure(CWL("编码"), error)
                return nil
            }
        }

        private func fittedImage(_ image: CVPixelBuffer) throws -> CVPixelBuffer {
            try canvas.fittedImage(image, width: NinebotOutput.width, height: NinebotOutput.height)
        }

        private func logCodecFailure(_ stage: String, _ error: Error) {
            let now = ProcessInfo.processInfo.systemUptime
            if now - lastCodecFailure > 4 { onLog(CWL("九号恢复：{1}：{2}", [String(describing: stage), String(describing: error.localizedDescription)])) }
            lastCodecFailure = now
        }

        private func report(_ message: String) {
            guard active, message != status else { return }
            status = message
            DispatchQueue.main.async { [weak self] in
                guard let self, self.active else { return }
                self.onState(message)
            }
        }

        private func fail(_ error: Error) {
            let message = CWL("九号输出失败：{1}", [String(describing: error.localizedDescription)])
            onLog(message)
            report(message)
            close()
        }

        func close() {
            guard lock.withLock({
                let wasOpen = acceptingFrames
                acceptingFrames = false
                return wasOpen
            }) else { return }
            timer?.cancel()
            timer = nil
            try? control?.send(NinebotH264Packetizer.bye)
            control = nil
            video = nil
            decoder?.invalidate()
            decoder = nil
            encoder?.invalidate()
            encoder = nil
            latest = nil
            canvas.setBMSOverlay(nil, configuration: ANTBMSCardConfiguration())
            canvas.reset()
        }
    }
}
