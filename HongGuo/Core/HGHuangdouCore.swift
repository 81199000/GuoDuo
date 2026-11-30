#if DEBUG && HUANGDOU_TEST
import Foundation

@_silgen_name("DuanjuRequest")
private func HDNativeRequest(_ input: UnsafeMutablePointer<CChar>) -> UnsafeMutablePointer<CChar>?
@_silgen_name("DuanjuFree")
private func HDNativeFree(_ value: UnsafeMutablePointer<CChar>)

final class HGHuangdouCore: @unchecked Sendable {
    typealias Contract = HGHuangdouContract
    static let shared = HGHuangdouCore()
    private let work = DispatchQueue(label: "guoduo.huangdou")
    private var initialized = false
    private var sequence = 0

    private func request(_ input: Contract.JSON) throws -> Data {
        let bytes = try JSONSerialization.data(withJSONObject: input)
        var text = String(decoding: bytes, as: UTF8.self).utf8CString
        guard let response = text.withUnsafeMutableBufferPointer({ $0.baseAddress.flatMap(HDNativeRequest) }) else {
            throw Contract.failure("无法读取黄豆响应")
        }
        defer { HDNativeFree(response) }
        return Data(bytes: response, count: strlen(response))
    }

    private func prepare() throws {
        guard !initialized else { return }
        let files = FileManager.default
        let root = try files.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                 appropriateFor: nil, create: true).appendingPathComponent("HuangdouProbe")
        let cache = root.appendingPathComponent("cache")
        try files.createDirectory(at: cache, withIntermediateDirectories: true)
        _ = try Contract.payload(request(["action": "initialize", "directory": root.path, "cache": cache.path]))
        let boards = try Contract.payload(request(["action": "rankingBoards", "source": "huangdou"]))
        guard (boards["items"] as? [Contract.JSON])?.contains(where: { $0["id"] as? String == "huangdou-all" }) == true else {
            throw Contract.failure("黄豆模块未就绪")
        }
        initialized = true
    }

    private func perform<T>(_ operation: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            work.async { continuation.resume(with: Result(catching: operation)) }
        }
    }

    func ranking() async throws -> [Contract.Title] {
        try await perform {
            try self.prepare()
            return try Contract.titles(self.request(["action": "rankings", "source": "huangdou", "board": "huangdou-all", "page": 1]))
        }
    }

    func detail(_ title: Contract.Title) async throws -> Contract.Detail {
        try await perform {
            try self.prepare()
            return try Contract.detail(self.request(["action": "detail", "source": "huangdou", "drama": title.raw]))
        }
    }

    func resolve(_ episode: Contract.Episode, detail: Contract.Detail) async throws -> Contract.Plan {
        guard !episode.locked else { throw Contract.failure("该集需要站源会员权限") }
        return try await perform {
            try self.prepare()
            self.sequence += 1
            let value = try Contract.payload(self.request(["action": "resolve", "drama": detail.drama, "chapter": episode.raw,
                                                           "index": episode.number, "sequence": self.sequence]))
            do { return try Contract.plan(value) }
            catch {
                if let session = value["session"] as? String, !session.isEmpty { self.release(session) }
                throw error
            }
        }
    }

    func release(_ session: String) {
        work.async { _ = try? self.request(["action": "release", "session": session]) }
    }
}
#endif
