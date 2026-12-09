import Foundation

/// スキームハンドラーが返す応答 (WebKit 非依存)。`docs/contracts/bridge.md`。
package struct ServedResponse: Sendable, Equatable {
    package var status: Int
    package var headers: [String: String]
    package var body: Data

    package init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    static func ok(_ body: Data = Data(), type: String = "text/plain; charset=utf-8") -> ServedResponse {
        ServedResponse(status: 200, headers: ["Content-Type": type], body: body)
    }

    package static func error(_ code: String) -> ServedResponse {
        ServedResponse(status: status(for: code), headers: [bridgeErrorHeader: code])
    }

    package static func error(_ e: any Error) -> ServedResponse { error((e as? GameFSError)?.code ?? "EIO") }

    /// bridge.md §3 の表。
    package static func status(for code: String) -> Int {
        switch code {
        case "ENOENT": 404
        case "EACCES", "EROFS": 403
        case "ENOTDIR", "EISDIR", "EINVAL", "ENOTEMPTY": 400
        case "ENOSYS": 501
        default: 500
        }
    }
}

/// GET `hatoba://<gameID>/<仮想パス>` の配信。
package struct GameFileServer: Sendable {
    package let fs: any GameFileSystem

    package init(fs: any GameFileSystem) { self.fs = fs }

    /// `path` はパーセントデコード済み。
    package func serve(path: String, rangeHeader: String?) -> ServedResponse {
        guard let vp = VirtualPath(path), let st = fs.stat(vp), st.kind == .file else { return ServedResponse(status: 404) }
        var headers = ["Content-Type": Self.mimeType(for: vp.pathExtension), "Accept-Ranges": "bytes", "Cache-Control": "no-cache"]
        do {
            if let h = rangeHeader, let r = Self.parseRange(h, size: st.size) {
                let body = try fs.read(vp, range: r)
                // stat と実際の内容が食い違うなら 206 を作らない
                guard UInt64(body.count) == UInt64(r.count) else { return ServedResponse(status: 500) }
                headers["Content-Range"] = "bytes \(r.lowerBound)-\(r.upperBound - 1)/\(st.size)"
                return ServedResponse(status: 206, headers: headers, body: body)
            }
            return ServedResponse(status: 200, headers: headers, body: try fs.read(vp, range: nil))
        } catch {
            return ServedResponse(status: error.code == "ENOENT" ? 404 : 500)
        }
    }

    /// `bytes=a-` に返す最大長。Range の無い要求は切らない。
    static let openRangeLimit: UInt64 = 4 << 20

    /// 不正・範囲外は `nil` (全体を返す)。複数範囲は最初だけ。
    static func parseRange(_ h: String, size: UInt64) -> Range<UInt64>? {
        guard h.hasPrefix("bytes="), size > 0 else { return nil }
        let spec = h.dropFirst(6).split(separator: ",").first.map(String.init) ?? ""
        let ab = spec.trimmingCharacters(in: .whitespaces).split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard ab.count == 2 else { return nil }
        // `+1` などを弾く
        func num(_ s: String) -> UInt64? { s.isEmpty || !s.allSatisfy({ ("0"..."9").contains($0) }) ? nil : UInt64(s) }
        if ab[0].isEmpty {
            guard let n = num(ab[1]), n > 0 else { return nil }
            return (size - min(n, size))..<size
        }
        guard let s = num(ab[0]), s < size else { return nil }
        if ab[1].isEmpty { return s..<min(size, s + openRangeLimit) }
        guard let e = num(ab[1]), e >= s else { return nil }
        return s..<(min(e, size - 1) + 1)
    }

    static func mimeType(for ext: String) -> String {
        switch ext.lowercased() {
        case "html", "htm": "text/html; charset=utf-8"
        case "js", "mjs": "text/javascript; charset=utf-8"
        case "json": "application/json; charset=utf-8"
        case "css": "text/css; charset=utf-8"
        case "txt", "ks", "tjs", "csv": "text/plain; charset=utf-8"
        case "xml": "application/xml"
        case "png": "image/png"
        case "jpg", "jpeg": "image/jpeg"
        case "gif": "image/gif"
        case "webp": "image/webp"
        case "bmp": "image/bmp"
        case "svg": "image/svg+xml"
        case "ico": "image/x-icon"
        case "ogg": "audio/ogg"
        case "m4a": "audio/mp4"
        case "mp3": "audio/mpeg"
        case "wav": "audio/wav"
        case "webm": "video/webm"
        case "mp4": "video/mp4"
        case "ttf": "font/ttf"
        case "otf": "font/otf"
        case "woff": "font/woff"
        case "woff2": "font/woff2"
        case "wasm": "application/wasm"
        default: "application/octet-stream"
        }
    }
}
