import Foundation

/// Power state reported by the Redfish API.
enum PowerState: String {
    case on = "On"
    case off = "Off"
    case unknown = "Unknown"

    var label: String {
        switch self {
        case .on: return "On"
        case .off: return "Off"
        case .unknown: return "Unknown"
        }
    }
}

/// Reset action types supported by ComputerSystem.Reset.
enum ResetType: String {
    case on = "On"
    case forceOff = "ForceOff"
    case gracefulShutdown = "GracefulShutdown"
}

enum IDRACError: LocalizedError {
    case invalidHost
    case missingCredentials
    case http(Int, String)
    case decoding
    case transport(String)

    var errorDescription: String? {
        switch self {
        case .invalidHost:
            return "Invalid iDRAC address."
        case .missingCredentials:
            return "Missing address, username or password. Fill in the settings."
        case .http(let code, let message):
            return "HTTP error \(code): \(message)"
        case .decoding:
            return "Failed to read the response from iDRAC."
        case .transport(let message):
            return "Connection error: \(message)"
        }
    }
}

/// Redfish API client for iDRAC.
/// iDRAC usually uses a self-signed TLS certificate, so URLSession trusts the
/// host's certificate through its delegate (trust limited to the configured host).
final class IDRACClient: NSObject, URLSessionDelegate {
    private let host: String
    private let username: String
    private let password: String
    private lazy var session: URLSession = {
        URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
    }()

    private let systemPath = "/redfish/v1/Systems/System.Embedded.1"

    init(host: String, username: String, password: String) {
        // Strip any scheme prefix and trailing slash, keep just "host[:port]".
        var cleaned = host.trimmingCharacters(in: .whitespacesAndNewlines)
        cleaned = cleaned.replacingOccurrences(of: "https://", with: "")
        cleaned = cleaned.replacingOccurrences(of: "http://", with: "")
        if cleaned.hasSuffix("/") { cleaned.removeLast() }
        self.host = cleaned
        self.username = username
        self.password = password
    }

    private var baseURL: URL? {
        guard !host.isEmpty else { return nil }
        return URL(string: "https://\(host)")
    }

    private func authorizedRequest(path: String, method: String) throws -> URLRequest {
        guard !host.isEmpty, !username.isEmpty, !password.isEmpty else {
            throw IDRACError.missingCredentials
        }
        guard let url = baseURL?.appendingPathComponent(path) else {
            throw IDRACError.invalidHost
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 15

        let credentials = "\(username):\(password)"
        let encoded = Data(credentials.utf8).base64EncodedString()
        request.setValue("Basic \(encoded)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    /// Fetches the server's current power state.
    func fetchPowerState() async throws -> PowerState {
        let request = try authorizedRequest(path: systemPath, method: "GET")
        let (data, response) = try await perform(request)
        try validate(response: response, data: data)

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let state = json["PowerState"] as? String else {
            throw IDRACError.decoding
        }
        return PowerState(rawValue: state) ?? .unknown
    }

    /// Sends a power action (On / ForceOff) via ComputerSystem.Reset.
    func sendReset(_ type: ResetType) async throws {
        var request = try authorizedRequest(
            path: "\(systemPath)/Actions/ComputerSystem.Reset",
            method: "POST"
        )
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body = ["ResetType": type.rawValue]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await perform(request)
        try validate(response: response, data: data)
    }

    /// Fetches the server screen preview (Virtual Console Preview) as image data.
    /// Tries the iDRAC7/8 method first (session login + capconsole), then falls
    /// back to the OEM Redfish extension (iDRAC9).
    func fetchScreenPreview() async throws -> Data {
        do {
            return try await fetchScreenPreviewLegacy()
        } catch {
            return try await fetchScreenPreviewRedfish()
        }
    }

    /// Preview for iDRAC9: OEM Redfish DellLCService.ExportServerScreenShot (base64 PNG).
    private func fetchScreenPreviewRedfish() async throws -> Data {
        var request = try authorizedRequest(
            path: "/redfish/v1/Managers/iDRAC.Embedded.1/Oem/Dell/DellLCService/Actions/DellLCService.ExportServerScreenShot",
            method: "POST"
        )
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["FileType": "Preview"])

        let (data, response) = try await perform(request)
        try validate(response: response, data: data)

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let base64 = json["ServerScreenShotFile"] as? String,
              let imageData = Data(base64Encoded: base64) else {
            throw IDRACError.decoding
        }
        return imageData
    }

    /// Preview for iDRAC7/8: form login (/data/login), ST2 token header,
    /// screenshot trigger (consolepreview) and download of capconsole/scapture0.png.
    private func fetchScreenPreviewLegacy() async throws -> Data {
        guard !host.isEmpty, !username.isEmpty, !password.isEmpty else {
            throw IDRACError.missingCredentials
        }
        guard let base = baseURL else { throw IDRACError.invalidHost }

        // 1. Form login.
        var login = URLRequest(url: base.appendingPathComponent("data/login"))
        login.httpMethod = "POST"
        login.timeoutInterval = 15
        login.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let escape: (String) -> String = { value in
            value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? value
        }
        login.httpBody = Data("user=\(escape(username))&password=\(escape(password))".utf8)

        let (loginData, loginResp) = try await perform(login)
        try validate(response: loginResp, data: loginData)
        let loginBody = String(data: loginData, encoding: .utf8) ?? ""

        if let result = firstMatch(loginBody, pattern: "<authResult>([^<]+)</authResult>"),
           result != "0" {
            throw IDRACError.http(401, "Login failed (authResult \(result)).")
        }
        guard let st2 = firstMatch(loginBody, pattern: "ST2=([0-9a-f]+)")
            ?? firstMatch(loginBody, pattern: "TOKEN_VALUE = \"([0-9a-f]+)\"") else {
            throw IDRACError.decoding
        }

        defer {
            // 4. Logout (best-effort) so we don't leave open iDRAC sessions behind.
            var logout = URLRequest(url: base.appendingPathComponent("data/logout"))
            logout.setValue(st2, forHTTPHeaderField: "ST2")
            Task { _ = try? await self.perform(logout) }
        }

        let timestamp = Int(Date().timeIntervalSince1970)

        // 2. Trigger the screenshot capture.
        if let triggerURL = URL(string: "\(base.absoluteString)/data?get=consolepreview%5Bauto%20\(timestamp)%5D") {
            var trigger = URLRequest(url: triggerURL)
            trigger.setValue(st2, forHTTPHeaderField: "ST2")
            _ = try? await perform(trigger)
        }

        // Give iDRAC a moment to generate the screenshot.
        try? await Task.sleep(nanoseconds: 1_200_000_000)

        // 3. Download the PNG file.
        guard let imageURL = URL(string: "\(base.absoluteString)/capconsole/scapture0.png?\(timestamp)") else {
            throw IDRACError.invalidHost
        }
        var imageRequest = URLRequest(url: imageURL)
        imageRequest.setValue(st2, forHTTPHeaderField: "ST2")
        let (imageData, imageResp) = try await perform(imageRequest)
        try validate(response: imageResp, data: imageData)

        // Make sure this is actually an image (and not an error/HTML page).
        guard isImageData(imageData) else { throw IDRACError.decoding }
        return imageData
    }

    private func firstMatch(_ text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              match.numberOfRanges > 1,
              let group = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[group])
    }

    /// Checks the PNG/JPEG signature to reject non-image responses.
    private func isImageData(_ data: Data) -> Bool {
        guard data.count > 8 else { return false }
        let bytes = [UInt8](data.prefix(4))
        let isPNG = bytes == [0x89, 0x50, 0x4E, 0x47]
        let isJPEG = bytes[0] == 0xFF && bytes[1] == 0xD8
        return isPNG || isJPEG
    }

    private func perform(_ request: URLRequest) async throws -> (Data, URLResponse) {
        do {
            return try await session.data(for: request)
        } catch {
            throw IDRACError.transport(error.localizedDescription)
        }
    }

    private func validate(response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else {
            throw IDRACError.decoding
        }
        guard (200...299).contains(http.statusCode) else {
            // Try to extract a message from the Redfish response.
            var message = HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let error = json["error"] as? [String: Any] {
                if let extended = error["@Message.ExtendedInfo"] as? [[String: Any]],
                   let first = extended.first,
                   let msg = first["Message"] as? String {
                    message = msg
                } else if let msg = error["message"] as? String {
                    message = msg
                }
            }
            throw IDRACError.http(http.statusCode, message)
        }
    }

    // MARK: - URLSessionDelegate (accept iDRAC's self-signed certificate)

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              challenge.protectionSpace.host == host.components(separatedBy: ":").first,
              let trust = challenge.protectionSpace.serverTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
}
