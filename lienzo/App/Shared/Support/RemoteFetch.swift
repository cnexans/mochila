import Foundation
import LienzoCore

/// GET of a remote resource the app fetches by itself (outside `LinkPreviewer.preview`) under the link
/// previewer's transport rules (docs/SPEC.md "Link previews"): http(s) only, redirects followed by hand (at
/// most `LinkPreviewer.maxRedirects`, each hop checked again), private network addresses refused unless
/// allowed, a per-request timeout within one total budget (`LinkPreviewer.timeout` / `totalTimeout`), and
/// the body capped at `maxBytes` (a larger one is a failure, never read whole). Used by `ImagePipeline` (a
/// card's remote `imageURL`) and by image URLs pasted or dropped on the canvas (`AppModel.fetchImage`).
enum RemoteFetch {
    enum Failure: Error, Equatable {
        /// The origin could not be reached (DNS failure, connection refused, connect timeout): asking it again
        /// for the same gesture would only wait once more (`LinkPreviewer` remembers such origins per preview).
        case unreachable(origin: String)
        /// Anything else: refused (private address, unsupported URL), timed out, too many redirects, a status
        /// outside 2xx, an empty or too large body.
        case failed
    }

    static func get(_ url: String, transport: HTTPTransport, accept: String, maxBytes: Int, allowPrivateNetwork: Bool,
                    timeout: TimeInterval, totalTimeout: TimeInterval) async -> Result<(url: String, response: HTTPResponse), Failure> {
        let deadline = Date().addingTimeInterval(totalTimeout)
        var current = url
        for _ in 0...LinkPreviewer.maxRedirects {
            guard let parsed = URL(string: current), let scheme = parsed.scheme?.lowercased(), scheme == "http" || scheme == "https",
                  let host = parsed.host, !host.isEmpty else { return .failure(.failed) }
            if !allowPrivateNetwork && NetworkAddress.isPrivateHost(host) { return .failure(.failed) }
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0.05 else { return .failure(.failed) }
            let request = HTTPRequest(url: current, accept: accept, maxBytes: maxBytes, timeout: min(timeout, remaining),
                                      allowPrivateNetwork: allowPrivateNetwork)
            let response: HTTPResponse
            do {
                response = try await transport.send(request)
            } catch let error as HTTPTransportError where error.kind == .unreachable {
                return .failure(.unreachable(origin: URLTools.origin(of: current) ?? current))
            } catch {
                return .failure(.failed)
            }
            if (300...399).contains(response.status) {
                guard let location = response.header("location"), let next = URLTools.resolve(location, against: current) else {
                    return .failure(.failed)
                }
                current = next
                continue
            }
            guard (200...299).contains(response.status), !response.truncated, !response.body.isEmpty else { return .failure(.failed) }
            return .success((current, response))
        }
        return .failure(.failed)
    }
}

/// A transport that answers "unreachable" at once for the given origins and passes every other request on.
/// An image URL whose host could not be reached becomes a link card: its preview then must not wait for the
/// same dead host again (`LinkPreviewer` only remembers dead origins within one preview).
struct UnreachableOriginsTransport: HTTPTransport {
    let base: HTTPTransport
    let origins: Set<String>

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        if let origin = URLTools.origin(of: request.url), origins.contains(origin) {
            throw HTTPTransportError("\(origin) is unreachable", kind: .unreachable)
        }
        return try await base.send(request)
    }

    func resolveHost(_ host: String, timeout: TimeInterval) async -> [[UInt8]]? {
        await base.resolveHost(host, timeout: timeout)
    }
}

extension LinkPreviewer {
    /// The same previewer, with `origins` already known to be unreachable (no request goes to them).
    func treatingAsUnreachable(_ origins: Set<String>) -> LinkPreviewer {
        guard !origins.isEmpty else { return self }
        return LinkPreviewer(timeout: timeout, isEnabled: isEnabled, maxBytes: maxBytes,
                             transport: UnreachableOriginsTransport(base: transport, origins: origins), totalTimeout: totalTimeout)
    }
}
