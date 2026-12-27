// AttachmentPreview.swift — inline preview content for attachments
// (attachment-preview sprint, v0.9.0). Pure helper so the smoke suite can
// exercise preview logic headlessly; MainViewController owns the views.
//
// Images render as NSImage; PDFs as the first page's thumbnail (PDFKit);
// text-ish types as decoded text truncated to 64 KiB; everything else gets
// an info string pointing at the registered app (NSWorkspace open stays the
// user's primary path — the preview never replaces it).

import AppKit
import PDFKit

enum AttachmentPreviewContent: Equatable {
    case image(NSImage)
    case text(String)
    case info(String)
}

enum AttachmentPreview {
    static let imageExts: Set<String> =
        ["png", "jpg", "jpeg", "gif", "tiff", "bmp", "heic", "webp"]
    static let textExts: Set<String> =
        ["txt", "md", "csv", "log", "json", "xml", "yaml", "yml",
         "swift", "py", "sh", "html", "htm", "ics", "eml"]

    static func content(for path: String) -> AttachmentPreviewContent? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
            return nil
        }
        let ext = (path as NSString).pathExtension.lowercased()
        if imageExts.contains(ext), let img = NSImage(data: data) {
            return .image(img)
        }
        if ext == "pdf", let doc = PDFDocument(data: data), let page = doc.page(at: 0) {
            let thumb = page.thumbnail(of: NSSize(width: 800, height: 1000), for: .mediaBox)
            return .image(thumb)
        }
        if textExts.contains(ext) {
            var s = String(decoding: data.prefix(65_536), as: UTF8.self)
            if data.count > 65_536 { s += "\n… (truncated)" }
            return .text(s)
        }
        let kind = ext.isEmpty ? "unknown type" : ext
        return .info("No inline preview — \(data.count) bytes (\(kind)). " +
                     "Open with the registered app (📎).")
    }
}

/// Shared MIME transfer-decoding (IMAP attachment parts and POP3 bodies use
/// the same two encodings in practice).
enum TransferEncoding {
    static func decode(_ body: String, cte: String) -> Data {
        decode(Data(body.utf8), cte: cte)
    }

    /// Transfer encodings operate on octets, before applying a text charset.
    static func decode(_ body: Data, cte: String) -> Data {
        switch cte.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) {
        case "base64":
            var clean = Data(body.filter { ![9,10,13,32].contains($0) })
            clean.append(Data(repeating: 61, count: (4 - clean.count % 4) % 4))
            return Data(base64Encoded: clean) ?? body
        case "quoted-printable":
            func hex(_ b: UInt8) -> UInt8? {
                switch b {
                case 48...57: return b - 48
                case 65...70: return b - 55
                case 97...102: return b - 87
                default: return nil
                }
            }
            var output = Data()
            var i = body.startIndex
            while i < body.endIndex {
                if body[i] == 61, i + 1 < body.endIndex {
                    if body[i+1] == 10 { i += 2; continue }
                    if i + 2 < body.endIndex {
                        if body[i+1] == 13 && body[i+2] == 10 { i += 3; continue }
                        if let a = hex(body[i+1]), let b = hex(body[i+2]) {
                            output.append(a * 16 + b)
                            i += 3
                            continue
                        }
                    }
                }
                output.append(body[i])
                i += 1
            }
            return output
        default: return body
        }
    }
}
