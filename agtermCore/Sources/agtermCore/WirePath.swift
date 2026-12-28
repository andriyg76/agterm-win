/// WirePath is the one place a path changes form between a host and the protocols (#629): on the wire a path uses `/`
/// only, a drive path travels as `/C:/x` and a UNC path as `//server/share/x`. A POSIX host sends and reads paths as
/// they are; only a Windows host converts, and only where a request, response or frame is built or read.
public enum WirePath {
    /// wire is `path` as a Windows host sends it; any other path, relative ones included, is unchanged.
    public static func wire(windows path: String) -> String {
        if isDrive(path) { return "/" + path.replacingOccurrences(of: "\\", with: "/") }
        if path.hasPrefix("\\\\") { return path.replacingOccurrences(of: "\\", with: "/") }
        return path
    }

    /// local is a wire path as a Windows host uses it; any other path is unchanged.
    public static func local(windows path: String) -> String {
        let drive = path.dropFirst()
        if path.hasPrefix("/"), isDrive(String(drive)) {
            let local = drive.replacingOccurrences(of: "/", with: "\\")
            return local.count == 2 ? local + "\\" : local
        }
        if path.hasPrefix("//"), !path.hasPrefix("///") { return path.replacingOccurrences(of: "/", with: "\\") }
        return path
    }

    /// toWire is `path` as this host sends it.
    public static func toWire(_ path: String) -> String {
        #if os(Windows)
            wire(windows: path)
        #else
            path
        #endif
    }

    /// fromWire is a received path as this host uses it.
    public static func fromWire(_ path: String) -> String {
        #if os(Windows)
            local(windows: path)
        #else
            path
        #endif
    }

    /// isAbsolute tells a path this host can read without a folder to resolve it in: `/x`, and on Windows `C:\x` or a UNC path.
    public static func isAbsolute(_ path: String) -> Bool {
        #if os(Windows)
            path.hasPrefix("/") || (isDrive(path) && path.count > 2) || path.hasPrefix("\\\\")
        #else
            path.hasPrefix("/")
        #endif
    }

    /// isDrive tells `C:`, `C:\x` and `C:/x` from every other path.
    public static func isDrive(_ path: String) -> Bool {
        let head = Array(path.prefix(3))
        guard head.count >= 2, head[0].isASCII, head[0].isLetter, head[1] == ":" else { return false }
        return head.count == 2 || head[2] == "/" || head[2] == "\\"
    }
}

extension ControlRequest {
    /// wirePaths is this request with its path arguments as this host sends them.
    public var wirePaths: ControlRequest {
        var request = mappingPaths(WirePath.toWire)
        // a review's path names the document in its answer, so a host keeps the wire form a reader of any host can use
        if let path = request.args?.review?.open?.path { request.args?.review?.open?.path = WirePath.toWire(path) }
        return request
    }

    /// localPaths is a received request with its path arguments as this host uses them.
    public var localPaths: ControlRequest { mappingPaths(WirePath.fromWire) }

    func mappingPaths(_ map: (String) -> String) -> ControlRequest {
        guard var args else { return self }
        args.cwd = args.cwd.map(map)
        args.path = args.path.map(map)
        args.html = args.html.map(map)
        args.image = args.image.map(map)
        args.markdownFile = args.markdownFile.map(map)
        args.textFile = args.textFile.map(map)
        args.pdf = args.pdf.map(map)
        if var open = args.review?.open {
            open.file = map(open.file)
            open.cards = open.cards.map(map)
            args.review?.open = open
        }
        var request = self
        request.args = args
        return request
    }
}
