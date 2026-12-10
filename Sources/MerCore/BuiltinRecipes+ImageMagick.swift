import Foundation

/// Restrictive ImageMagick policy and explicit coder pinning helpers.
/// Ensures every `magick` invocation runs under a locked-down `policy.xml` and decodes each file
/// strictly with the coder matching its expected format.
enum ImageMagickSecurity {
    private static let policyLock = NSLock()

    static let policyXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE policymap [
          <!ELEMENT policymap (policy)*>
          <!ATTLIST policymap xmlns CDATA #FIXED ''>
          <!ELEMENT policy EMPTY>
          <!ATTLIST policy xmlns CDATA #FIXED '' domain NMTOKEN #REQUIRED
            name NMTOKEN #IMPLIED pattern CDATA #IMPLIED rights NMTOKEN #IMPLIED
            stealth NMTOKEN #IMPLIED value CDATA #IMPLIED>
        ]>
        <policymap>
          <policy domain="resource" name="memory" value="512MiB"/>
          <policy domain="resource" name="map" value="1GiB"/>
          <policy domain="resource" name="area" value="256MP"/>
          <policy domain="resource" name="disk" value="1GiB"/>
          <policy domain="resource" name="time" value="120"/>
          <policy domain="path" rights="none" pattern="@*"/>
          <policy domain="delegate" rights="none" pattern="https"/>
          <policy domain="delegate" rights="none" pattern="http"/>
          <policy domain="delegate" rights="none" pattern="ftp"/>
          <policy domain="delegate" rights="none" pattern="curl"/>
          <policy domain="delegate" rights="none" pattern="wget"/>
          <policy domain="coder" rights="none" pattern="HTTPS"/>
          <policy domain="coder" rights="none" pattern="HTTP"/>
          <policy domain="coder" rights="none" pattern="FTP"/>
          <policy domain="coder" rights="none" pattern="MVG"/>
          <policy domain="coder" rights="none" pattern="MSL"/>
          <policy domain="coder" rights="none" pattern="TEXT"/>
          <policy domain="coder" rights="none" pattern="LABEL"/>
          <policy domain="coder" rights="none" pattern="CAPTION"/>
          <policy domain="coder" rights="none" pattern="EPHEMERAL"/>
          <policy domain="coder" rights="none" pattern="URL"/>
          <policy domain="coder" rights="none" pattern="INFO"/>
          <policy domain="coder" rights="none" pattern="SHOW"/>
          <policy domain="coder" rights="none" pattern="WIN"/>
          <policy domain="coder" rights="none" pattern="XPS"/>
          <policy domain="coder" rights="none" pattern="PATTERN"/>
        </policymap>

        """

    /// Writes `policy.xml` once into a private directory under `baseDirectory` and returns that directory.
    static func policyDirectory(baseDirectory: URL = Tooling.supportDirectory) throws -> URL {
        policyLock.lock(); defer { policyLock.unlock() }
        let dir = baseDirectory.appendingPathComponent("ImageMagick", isDirectory: true)
        let file = dir.appendingPathComponent("policy.xml")
        let fm = FileManager.default
        if let existing = try? String(contentsOf: file, encoding: .utf8), existing == policyXML {
            return dir
        }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        try policyXML.write(to: file, atomically: true, encoding: .utf8)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        return dir
    }

    /// Environment overrides confining ImageMagick to Mer's restrictive `policy.xml`.
    static func environment(baseDirectory: URL = Tooling.supportDirectory) throws -> [String: String] {
        let dir = try policyDirectory(baseDirectory: baseDirectory)
        return ["MAGICK_CONFIGURE_PATH": dir.path]
    }

    /// Maps an accepted input file to its explicit ImageMagick coder prefix (without trailing `:`).
    /// Adobe Illustrator (`.ai`) files can be PDF-compatible or legacy EPS, so their header is inspected.
    static func coder(for input: URL) throws -> String {
        let ext = input.fullExt
        switch ext {
        case "png": return "png"
        case "jpg", "jpeg": return "jpeg"
        case "webp": return "webp"
        case "ico": return "ico"
        case "psd": return "psd"
        case "xcf": return "xcf"
        case "jxl": return "jxl"
        case "svg": return "svg"
        case "eps": return "eps"
        case "ai": return illustratorCoder(for: input)
        default:
            throw MerError.unsupported("Unsupported ImageMagick input format: .\(ext)")
        }
    }

    private static func illustratorCoder(for input: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: input) else { return "pdf" }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 1024), !header.isEmpty else { return "pdf" }
        let pdfMagic = Data("%PDF-".utf8)
        let psMagic = Data("%!PS-Adobe".utf8)
        let dosEPSMagic = Data([0xC5, 0xD0, 0xD3, 0xC6])
        if header.starts(with: pdfMagic) { return "pdf" }
        if header.starts(with: psMagic) || header.starts(with: dosEPSMagic) { return "eps" }
        if header.range(of: pdfMagic) != nil { return "pdf" }
        return "pdf"
    }

    /// True if `path` contains syntax ImageMagick could misparse (`:`, `[`, `]`, `@`, or a filename starting with `-`).
    static func needsStaging(path: String) -> Bool {
        if (path as NSString).lastPathComponent.hasPrefix("-") { return true }
        return path.contains { $0 == ":" || $0 == "[" || $0 == "]" || $0 == "@" }
    }

    /// Symlinks (or copies if symlink fails) an input whose path has special ImageMagick characters into `tempDir`.
    static func stageInputIfNeeded(_ input: URL, tempDir: URL, index: Int = 0) throws -> URL {
        guard needsStaging(path: input.path) else { return input }
        let ext = input.fullExt
        let cleanName = ext.isEmpty ? "input-\(index)" : "input-\(index).\(ext)"
        let staged = tempDir.appendingPathComponent(cleanName)
        let fm = FileManager.default
        if fm.fileExists(atPath: staged.path) { try fm.removeItem(at: staged) }
        do {
            try fm.createSymbolicLink(at: staged, withDestinationURL: input.standardizedFileURL)
        } catch {
            try fm.copyItem(at: input, to: staged)
        }
        return staged
    }

    /// Returns `<coder>:<safePath>` with explicit coder pinning and safe staging when needed.
    static func pinnedInput(for input: URL, tempDir: URL, index: Int = 0) throws -> String {
        let prefix = try coder(for: input)
        let safeURL = try stageInputIfNeeded(input, tempDir: tempDir, index: index)
        return "\(prefix):\(safeURL.path)"
    }
}

/// ImageMagick recipes. Kept in their own file so each engine can be maintained independently.
extension BuiltinRecipes {
    // MARK: ImageMagick

    private static let magickProbeLock = NSLock()
    private nonisolated(unsafe) static var magickProbe: (path: String, jxl: Bool)?

    /// Whether this ImageMagick build can decode JPEG XL. Homebrew's plain `imagemagick` has no JXL (nor
    /// librsvg) delegate, so we only offer what actually works. Probed once per magick binary.
    private static var magickSupportsJXL: Bool {
        guard let tool = Tooling.find("magick") else { return false }
        magickProbeLock.lock(); defer { magickProbeLock.unlock() }
        if let probe = magickProbe, probe.path == tool { return probe.jxl }
        guard let magickEnv = try? ImageMagickSecurity.environment() else { return false }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = ["-list", "format"]
        p.environment = ProcessInfo.processInfo.environment.merging(magickEnv) { _, new in new }
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        var jxl = false
        if (try? p.run()) != nil {
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            // Lines look like "      JXL  JXL       rw-   JPEG XL ..." (mode column starts with r when readable).
            jxl = String(decoding: data, as: UTF8.self).split(separator: "\n").contains { line in
                let f = line.split(separator: " ", omittingEmptySubsequences: true)
                return f.count >= 3 && f[0].trimmingCharacters(in: CharacterSet(charactersIn: "*")) == "JXL" && f[2].hasPrefix("r")
            }
        }
        magickProbe = (tool, jxl)
        return jxl
    }

    /// ImageMagick 7 ships no font configuration on Homebrew, so SVG text fails with "unable to read font"
    /// unless a font is named explicitly.
    private static let magickFont = ["-font", "/System/Library/Fonts/Helvetica.ttc"]

    static var magick: [Recipe] {
        // Vector sources are rasterised at 192 dpi (2x their nominal size); raster sources are read as-is.
        // PDF page size: vector sources keep their physical size (192 dpi raster -> 72 pt); raster ones map 1 px = 1 pt.
        // `[0]` keeps one frame: PSD would otherwise also emit its layers, ICO every size, XCF every layer.
        struct Group { let inputs: [String]; let read: [String]; let pdfDPI: String }
        let groups = [
            Group(inputs: ["svg", "eps", "ai"],
                  read: ["-background", "none", "-density", "192"] + magickFont + ["{input}[0]"], pdfDPI: "192"),
            Group(inputs: ["ico", "psd"] + (magickSupportsJXL ? ["jxl"] : []),
                  read: ["-background", "none"] + magickFont + ["{input}[0]"], pdfDPI: "72"),
            // GIMP files are layered: merge them (honouring each layer's offset) instead of taking one.
            Group(inputs: ["xcf"],
                  read: ["-background", "none", "{input}", "-flatten", "+repage"], pdfDPI: "72"),
        ]

        let targets: [(ext: String, title: String, tail: [String])] = [
            ("png", "PNG", ["-depth", "8"]),
            // JPEG has no alpha: composite on white instead of the default black.
            ("jpg", "JPG", ["-background", "white", "-alpha", "remove", "-alpha", "off", "-depth", "8", "-quality", "92"]),
            ("webp", "WebP", ["-depth", "8", "-quality", "90"]),
            // PDF: placeholder, the page-size density is filled in per group below.
            ("pdf", "PDF", ["-background", "white", "-alpha", "remove", "-alpha", "off", "-units", "PixelsPerInch", "-density", "@DPI@"]),
        ]

        var out: [Recipe] = []
        // Vector-preserving routes first (the registry keeps the first action per title).
        out.append(Recipe(id: "gs.eps-ai-pdf", title: "PDF", subtitle: "via Ghostscript (vector)", kind: .convert, category: .image,
                          symbol: "photo", inputs: ["eps", "ai"], output: "pdf", requires: "gs",
                          command: ["{tool}", "-dSAFER", "-dBATCH", "-dNOPAUSE", "-dQUIET", "-dEPSCrop",
                                    "-sDEVICE=pdfwrite", "-sOutputFile={output}", "{input}"],
                          params: nil, collect: false, batch: false, suffix: nil, accepts: nil))
        out.append(Recipe(id: "rsvg.svg-pdf", title: "PDF", subtitle: "via librsvg (vector)", kind: .convert, category: .image,
                          symbol: "photo", inputs: ["svg"], output: "pdf", requires: "rsvg-convert",
                          command: ["{tool}", "-f", "pdf", "-o", "{output}", "{input}"],
                          params: nil, collect: false, batch: false, suffix: nil, accepts: nil))

        for (gi, g) in groups.enumerated() {
            for t in targets {
                out.append(Recipe(id: gi == 0 ? "magick.\(t.ext)" : "magick.\(t.ext).\(gi == 1 ? "raster" : "xcf")",
                                  title: t.title, subtitle: "via ImageMagick", kind: .convert, category: .image,
                                  symbol: "photo", inputs: g.inputs, output: t.ext, requires: "magick",
                                  command: ["{tool}"] + g.read + t.tail.map { $0 == "@DPI@" ? g.pdfDPI : $0 } + ["{output}"],
                                  params: nil, collect: false, batch: false, suffix: nil, accepts: nil))
            }
        }

        // PNG/JPG/SVG/WebP -> multi-size ICO. Fit into a square first so non-square art is not distorted.
        out.append(Recipe(id: "magick.ico", title: "ICO", subtitle: "16–256 px icon", kind: .convert, category: .image,
                          symbol: "photo", inputs: ["png", "jpg", "jpeg", "svg", "webp"], output: "ico", requires: "magick",
                          command: ["{tool}", "-background", "none", "-density", "192"] + magickFont
                              + ["{input}[0]", "-resize", "256x256", "-gravity", "center", "-extent", "256x256",
                                 "-define", "icon:auto-resize=256,128,64,48,32,16", "{output}"],
                          params: nil, collect: false, batch: false, suffix: nil, accepts: nil))
        return out
    }
}
