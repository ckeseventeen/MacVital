import AppKit
import CoreImage
import MacVitalKit
import Network
import ScreenCaptureKit

/// Live screen broadcast over the local network.
///
/// **What this is not:** RTMP push to Twitch / YouTube / Bilibili. There is no
/// RTMP framework on macOS, so that path means hand-writing the handshake,
/// chunk stream, AMF encoding and FLV muxing — a thousand-plus lines that
/// cannot be tested without a stream key and a server, and that would be the
/// least reliable code in this app by a wide margin.
///
/// **What this is:** an HTTP server on the LAN serving the screen as MJPEG.
/// Anyone on the same network opens a URL in any browser — no plugin, no app,
/// no account. MJPEG rather than HLS on purpose: HLS means segmenting, a
/// playlist, fMP4 muxing and several seconds of built-in latency, while MJPEG
/// is a sequence of JPEGs in a multipart response that every browser has
/// rendered natively for twenty years. It costs bandwidth (no inter-frame
/// compression) and that is the right trade on a LAN, for the classroom and
/// meeting-room case this feature is actually for.
@MainActor
@Observable
final class LiveBroadcaster: NSObject {

    struct NetworkInterface: Identifiable, Equatable, Sendable {
        let name: String
        let address: String
        var id: String { "\(name):\(address)" }
        var title: String { "\(name)（\(address)）" }
    }

    static let allInterfacesSelection = "__all__"

    private(set) var isBroadcasting = false
    private(set) var isStarting = false
    private var generation = 0
    private(set) var viewerCount = 0
    private(set) var addresses: [String] = []
    private(set) var availableInterfaces: [NetworkInterface] = []
    /// Empty selects the first active LAN interface; `allInterfacesSelection`
    /// explicitly binds every interface.
    var selectedInterfaceAddress: String = ""
    var selectedDisplayID: CGDirectDisplayID?
    private(set) var availableDisplays: [ScreenDisplayOption] = []
    var errorMessage: String?
    /// Lower is smoother, higher costs bandwidth. Screen content tolerates a
    /// low rate far better than video does.
    var frameRate: Int = 12
    var quality: Double = 0.6

    let port: UInt16 = 8760

    private var listener: NWListener?
    private var stream: SCStream?
    private struct ClientState {
        let connection: NWConnection
        var isSending = false
        /// At most one unsent frame per viewer; newer frames replace older
        /// ones so a slow client cannot grow memory without bound.
        var pendingJPEG: Data?
    }
    private var clients: [ObjectIdentifier: ClientState] = [:]
    /// Connections that have not supplied a complete, valid request yet.
    /// Keeping them separate means they do not inflate the viewer count, but
    /// they can still be cancelled on stop and bounded against slow-client
    /// file-descriptor exhaustion.
    private var pendingConnections: [ObjectIdentifier: NWConnection] = [:]
    private var rateLimiter = BroadcastRateLimiter()
    private var encoder: FrameEncoder?
    private var latestJPEG: Data?
    /// Frames are encoded off the main actor and published back asynchronously,
    /// so a late arrival must not replace a newer frame already on screen.
    private var latestSequence: UInt64 = 0
    private let sampleQueue = DispatchQueue(label: "com.macvital.live.samples")

    /// An unguessable path component, regenerated for every broadcast.
    ///
    /// Defaults to binding the selected LAN interface rather than every
    /// interface, and still requires a per-session token because a shared Wi-Fi
    /// network is not trusted. Knowing the URL is the permission, and the URL
    /// stops working as soon as the broadcast stops.
    private var sessionToken = ""

    private static let boundary = "macvitalframe"
    private static let maximumConnections = 32
    private static let requestTimeout: TimeInterval = 5

    override init() {
        super.init()
        refreshInterfaces()
        refreshDisplays()
    }

    func refreshInterfaces() {
        let interfaces = Self.localInterfaces()
        availableInterfaces = interfaces
        if selectedInterfaceAddress == Self.allInterfacesSelection { return }
        if !selectedInterfaceAddress.isEmpty,
           interfaces.contains(where: { $0.address == selectedInterfaceAddress }) {
            return
        }
        selectedInterfaceAddress = interfaces.first?.address ?? ""
    }

    func refreshDisplays() {
        let displays = ScreenDisplayOption.current()
        availableDisplays = displays
        if let selected = selectedDisplayID, displays.contains(where: { $0.id == selected }) {
            return
        }
        selectedDisplayID = displays.first?.id
    }

    /// The address to read off the screen and type on another device.
    func viewerURL(for address: String) -> String {
        "http://\(address):\(port)/\(sessionToken)"
    }

    var url: String? { addresses.first.map { viewerURL(for: $0) } }

    // MARK: - Lifecycle

    func toggle(excluding ownWindow: NSWindow?) async {
        isBroadcasting ? stop() : await start(excluding: ownWindow)
    }

    func start(excluding ownWindow: NSWindow?) async {
        guard !isBroadcasting, !isStarting else { return }
        generation += 1
        let session = generation
        isStarting = true
        errorMessage = nil
        defer { if generation == session { isStarting = false } }
        do {
            refreshInterfaces()
            let bindAddress: String?
            let activeAddresses: [String]
            if selectedInterfaceAddress == Self.allInterfacesSelection {
                bindAddress = nil
                activeAddresses = availableInterfaces.map(\.address)
            } else {
                let target = availableInterfaces.first { $0.address == selectedInterfaceAddress }
                    ?? availableInterfaces.first
                guard let target else { throw BroadcastError.noNetworkInterface }
                bindAddress = target.address
                activeAddresses = [target.address]
            }

            sessionToken = BroadcastRoute.makeToken()
            try startServer(bindAddress: bindAddress, session: session)
            try await startCapture(excluding: ownWindow, session: session)
            guard generation == session else { return }
            addresses = activeAddresses
            isBroadcasting = true
        } catch {
            guard generation == session else { return }
            stop()
            errorMessage = Self.describe(error)
        }
    }

    func stop() {
        generation += 1
        isStarting = false
        listener?.cancel()
        listener = nil
        for connection in pendingConnections.values { connection.cancel() }
        pendingConnections.removeAll()
        for client in clients.values { client.connection.cancel() }
        clients.removeAll()
        rateLimiter.reset()
        viewerCount = 0

        let stream = self.stream
        self.stream = nil
        Task { try? await stream?.stopCapture() }

        encoder?.invalidate()
        encoder = nil
        latestJPEG = nil
        latestSequence = 0
        // A stopped broadcast's URL must not work again.
        sessionToken = ""
        addresses = []
        isBroadcasting = false
    }

    // MARK: - Server

    private func startServer(bindAddress: String?, session: Int) throws {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw BroadcastError.invalidInterfaceAddress("\(port)")
        }
        let listener: NWListener
        if let bindAddress {
            guard let ipv4 = IPv4Address(bindAddress) else {
                throw BroadcastError.invalidInterfaceAddress(bindAddress)
            }
            parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(ipv4), port: nwPort)
            listener = try NWListener(using: parameters)
        } else {
            listener = try NWListener(using: parameters, on: nwPort)
        }

        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in
                guard let self, self.generation == session else { connection.cancel(); return }
                self.accept(connection)
            }
        }
        listener.stateUpdateHandler = { [weak self] state in
            guard case .failed(let error) = state else { return }
            Task { @MainActor in
                guard let self, self.generation == session else { return }
                if case .posix(let code) = error, code == .EADDRINUSE {
                    self.errorMessage = "端口 \(self.port) 已被占用，请关闭占用该端口的程序后重试。"
                } else {
                    self.errorMessage = "监听端口 \(self.port) 失败：\(error.localizedDescription)"
                }
                self.stop()
            }
        }
        listener.start(queue: .main)
        self.listener = listener
    }

    private func accept(_ connection: NWConnection) {
        let host = Self.remoteHost(of: connection)
        guard !rateLimiter.isBlocked(host),
              pendingConnections.count + clients.count < Self.maximumConnections
        else {
            connection.cancel()
            return
        }
        let key = ObjectIdentifier(connection)
        pendingConnections[key] = connection

        // Set before `start`: a handler installed afterwards can miss the state
        // transition it was installed to catch.
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let connection else { return }
            switch state {
            case .cancelled, .failed:
                Task { @MainActor in self?.drop(ObjectIdentifier(connection)) }
            default:
                break
            }
        }
        connection.start(queue: .main)
        receiveRequest(on: connection, host: host, accumulated: Data())

        DispatchQueue.main.asyncAfter(deadline: .now() + Self.requestTimeout) { [weak self, weak connection] in
            guard let self, let connection,
                  self.pendingConnections[key] === connection
            else { return }
            self.drop(key)
        }
    }

    private func receiveRequest(on connection: NWConnection, host: String, accumulated: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) {
            [weak self] data, _, isComplete, error in
            Task { @MainActor in
                guard let self else { return }
                guard error == nil else {
                    connection.cancel()
                    return
                }
                var requestData = accumulated
                if let data { requestData.append(data) }
                guard requestData.count <= 8_192 else {
                    self.rateLimiter.recordFailure(host)
                    self.serveNotFound(on: connection)
                    return
                }

                let hasRequestLine = requestData.range(of: Data("\n".utf8)) != nil
                guard hasRequestLine || isComplete else {
                    self.receiveRequest(on: connection, host: host, accumulated: requestData)
                    return
                }

                let request = String(data: requestData, encoding: .utf8) ?? ""
                // Routing lives in the kit so it can be tested — it is the
                // only access control in the app. See `BroadcastRoute`.
                switch BroadcastRoute.parse(request: request, token: self.sessionToken) {
                case .page:
                    self.rateLimiter.recordSuccess(host)
                    self.servePage(on: connection)
                case .stream:
                    self.rateLimiter.recordSuccess(host)
                    self.beginStream(on: connection)
                case .reject:
                    self.rateLimiter.recordFailure(host)
                    self.serveNotFound(on: connection)
                }
            }
        }
    }

    private static func remoteHost(of connection: NWConnection) -> String {
        if case .hostPort(let host, _) = connection.endpoint {
            return "\(host)"
        }
        return "unknown"
    }

    private func serveNotFound(on connection: NWConnection) {
        let response = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in
            connection.cancel()
        })
    }


    private func servePage(on connection: NWConnection) {
        let html = Self.page(token: sessionToken)
        let body = Data(html.utf8)
        var response = "HTTP/1.1 200 OK\r\n"
        response += "Content-Type: text/html; charset=utf-8\r\n"
        response += "Content-Length: \(body.count)\r\n"
        response += "Connection: close\r\n\r\n"
        connection.send(content: Data(response.utf8) + body, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private func beginStream(on connection: NWConnection) {
        var header = "HTTP/1.1 200 OK\r\n"
        header += "Content-Type: multipart/x-mixed-replace; boundary=\(Self.boundary)\r\n"
        header += "Cache-Control: no-store\r\n"
        header += "Connection: close\r\n\r\n"

        let key = ObjectIdentifier(connection)
        pendingConnections.removeValue(forKey: key)
        clients[key] = ClientState(
            connection: connection,
            isSending: true,
            pendingJPEG: latestJPEG
        )
        viewerCount = clients.count
        encoder?.setHasViewers(true)

        connection.send(content: Data(header.utf8), completion: .contentProcessed { [weak self] error in
            Task { @MainActor in self?.sendCompleted(for: key, error: error) }
        })
    }

    private func drop(_ key: ObjectIdentifier) {
        pendingConnections.removeValue(forKey: key)?.cancel()
        clients.removeValue(forKey: key)?.connection.cancel()
        viewerCount = clients.count
        encoder?.setHasViewers(!clients.isEmpty)
    }

    private func broadcast(_ jpeg: Data) {
        for key in Array(clients.keys) {
            guard let client = clients[key], client.connection.state == .ready else {
                drop(key)
                continue
            }
            enqueue(jpeg, for: key)
        }
    }

    private func enqueue(_ jpeg: Data, for key: ObjectIdentifier) {
        guard var client = clients[key] else { return }
        if client.isSending {
            client.pendingJPEG = jpeg
            clients[key] = client
            return
        }
        client.isSending = true
        clients[key] = client
        send(jpeg, for: key, on: client.connection)
    }

    private func send(_ jpeg: Data, for key: ObjectIdentifier, on connection: NWConnection) {
        var part = "--\(Self.boundary)\r\n"
        part += "Content-Type: image/jpeg\r\n"
        part += "Content-Length: \(jpeg.count)\r\n\r\n"
        connection.send(content: Data(part.utf8) + jpeg + Data("\r\n".utf8),
                        completion: .contentProcessed { [weak self] error in
            Task { @MainActor in self?.sendCompleted(for: key, error: error) }
        })
    }

    private func sendCompleted(for key: ObjectIdentifier, error: NWError?) {
        guard error == nil, var client = clients[key] else {
            drop(key)
            return
        }
        if let pending = client.pendingJPEG {
            client.pendingJPEG = nil
            clients[key] = client
            send(pending, for: key, on: client.connection)
        } else {
            client.isSending = false
            clients[key] = client
        }
    }

    // MARK: - Capture

    private func startCapture(excluding ownWindow: NSWindow?, session: Int) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard generation == session else { throw CancellationError() }
        let display = selectedDisplayID.flatMap { targetID in
            content.displays.first { $0.displayID == targetID }
        } ?? content.displays.first
        guard let display else { throw ScreenRecorder.RecorderError.noDisplay }

        let excluded = ownWindow.map { window in
            content.windows.filter { $0.windowID == CGWindowID(window.windowNumber) }
        } ?? []

        let configuration = SCStreamConfiguration()
        // Broadcast at 1x, not Retina: viewers are watching in a browser window
        // and doubling the pixels quadruples the bandwidth for no visible gain.
        configuration.width = display.width
        configuration.height = display.height
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(frameRate))
        configuration.showsCursor = true
        configuration.queueDepth = 3
        configuration.pixelFormat = kCVPixelFormatType_32BGRA

        let stream = SCStream(
            filter: SCContentFilter(display: display, excludingWindows: excluded),
            configuration: configuration,
            delegate: self
        )

        // Encoding happens on `sampleQueue`, not the main actor. Only the
        // finished JPEG crosses over. See `FrameEncoder`.
        let encoder = FrameEncoder(frameRate: frameRate, quality: quality) { [weak self] jpeg, sequence in
            Task { @MainActor in
                guard self?.generation == session else { return }
                self?.publish(jpeg, sequence: sequence)
            }
        }
        self.encoder = encoder
        encoder.setHasViewers(!clients.isEmpty)

        try stream.addStreamOutput(encoder, type: .screen, sampleHandlerQueue: sampleQueue)
        self.stream = stream
        try await stream.startCapture()
        guard generation == session else {
            try? await stream.stopCapture()
            throw CancellationError()
        }
    }

    /// Takes a finished frame from the encoder and fans it out.
    fileprivate func publish(_ jpeg: Data, sequence: UInt64) {
        // Frames are encoded in order but published through independent tasks,
        // which are not ordered. Dropping a stale one is cheaper than showing
        // the screen going backwards.
        guard sequence > latestSequence else { return }
        latestSequence = sequence
        latestJPEG = jpeg
        guard !clients.isEmpty else { return }
        broadcast(jpeg)
    }

    // MARK: - Addresses

    /// Active IPv4 addresses on real LAN interfaces, so the user can pick one
    /// interface or read a URL off the screen. Loopback and down interfaces are skipped.
    private static func localInterfaces() -> [NetworkInterface] {
        var results: [NetworkInterface] = []
        var pointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&pointer) == 0, let first = pointer else { return [] }
        defer { freeifaddrs(pointer) }

        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let interface = entry.pointee
            let flags = Int32(interface.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0 else { continue }
            guard let addressPointer = interface.ifa_addr,
                  addressPointer.pointee.sa_family == UInt8(AF_INET)
            else { continue }
            let name = String(cString: interface.ifa_name)
            guard name.hasPrefix("en") || name.hasPrefix("bridge") else { continue }

            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addressPointer, socklen_t(addressPointer.pointee.sa_len),
                              &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let address = String(cString: host)
            if !address.isEmpty, address != "127.0.0.1",
               !results.contains(where: { $0.address == address }) {
                results.append(NetworkInterface(name: name, address: address))
            }
        }
        return results
    }

    enum BroadcastError: LocalizedError {
        case noNetworkInterface
        case invalidInterfaceAddress(String)

        var errorDescription: String? {
            switch self {
            case .noNetworkInterface:
                return "未检测到可用的局域网网卡（en* / bridge*），请连接网络或手动选择「所有网卡」。"
            case .invalidInterfaceAddress(let value):
                return "无效的监听地址或端口：\(value)"
            }
        }
    }

    private static func describe(_ error: Error) -> String {
        ScreenCapturePermission.isDenial(error) ? ScreenCapturePermission.message : error.localizedDescription
    }

    private static func page(token: String) -> String {
        """
        <!DOCTYPE html><html lang="zh"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <title>PureMark 屏幕直播</title>
        <style>
          html,body{margin:0;height:100%;background:#111;display:flex;
            align-items:center;justify-content:center;font-family:-apple-system,system-ui,sans-serif}
          img{max-width:100%;max-height:100%;object-fit:contain}
          p{color:#888;font-size:14px}
        </style></head>
        <body><img src="/\(token)/stream" alt="屏幕直播"
          onerror="document.body.innerHTML='<p>直播已结束</p>'"></body></html>
        """
    }
}

/// Rate-limits and JPEG-encodes frames on the capture queue.
///
/// This was a `Task { @MainActor in ... }` per frame, which put JPEG encoding
/// of a full display at 12 fps on the thread drawing the UI — and rate-limited
/// only *after* the hop, so a burst still queued up a task per frame. The
/// screen-capture queue is serial and already ordered; the only thing that
/// needs the main actor is the finished `Data`.
private final class FrameEncoder: NSObject, SCStreamOutput, @unchecked Sendable {
    private let context = CIContext()
    private let lock = NSLock()
    private let frameRate: Int
    private let quality: Double
    private let publish: @Sendable (Data, UInt64) -> Void

    private var lastFrameAt: CFAbsoluteTime = 0
    private var sequence: UInt64 = 0
    private var hasViewers = false
    private var hasCachedFrame = false
    private var invalidated = false

    init(frameRate: Int, quality: Double, publish: @escaping @Sendable (Data, UInt64) -> Void) {
        self.frameRate = max(frameRate, 1)
        self.quality = quality
        self.publish = publish
        super.init()
    }

    func setHasViewers(_ value: Bool) {
        lock.lock()
        hasViewers = value
        lock.unlock()
    }

    func invalidate() {
        lock.lock()
        invalidated = true
        lock.unlock()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid else { return }
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int,
              SCFrameStatus(rawValue: raw) == .complete
        else { return }

        let now = CFAbsoluteTimeGetCurrent()
        lock.lock()
        let skip = invalidated
            // Nobody is watching and a frame is already cached for whoever
            // connects next: encoding again is pure heat.
            || (!hasViewers && hasCachedFrame)
            || now - lastFrameAt < 1.0 / Double(frameRate)
        if !skip { lastFrameAt = now }
        lock.unlock()
        guard !skip else { return }

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let image = CIImage(cvPixelBuffer: pixelBuffer)
        guard let jpeg = context.jpegRepresentation(
            of: image,
            colorSpace: CGColorSpaceCreateDeviceRGB(),
            options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: quality]
        ) else { return }

        lock.lock()
        guard !invalidated else { lock.unlock(); return }
        sequence += 1
        let stamp = sequence
        hasCachedFrame = true
        lock.unlock()

        publish(jpeg, stamp)
    }
}

extension LiveBroadcaster: SCStreamDelegate {
    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in
            guard self.stream === stream else { return }
            self.errorMessage = Self.describe(error)
            self.stop()
        }
    }
}
