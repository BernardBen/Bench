import CoreGraphics
import Foundation
import Vision

// MARK: - OCR, table, barcode, and redaction models

struct CaptureOCRLine: Equatable, Sendable {
    let text: String
    /// Normalized bounding box with top-left origin (`0...1` in both axes).
    let normalizedRect: CGRect
}

struct CaptureOCRResult: Equatable, Sendable {
    let fullText: String
    let lines: [CaptureOCRLine]
    let markdownTable: String?
}

struct CaptureWiFiCredentials: Equatable, Sendable {
    let ssid: String
    let password: String?
    let security: String?
}

struct CaptureBarcodeHit: Identifiable, Equatable, Sendable {
    let payload: String
    let normalizedRect: CGRect
    let wifi: CaptureWiFiCredentials?

    var id: String {
        "\(payload)|\(Int(round(normalizedRect.minX * 1000)))|\(Int(round(normalizedRect.minY * 1000)))"
    }

    var url: URL? {
        guard let url = URL(string: payload),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return nil
        }
        return url
    }
}

struct CaptureOCRSession: Sendable {
    let ocrResult: CaptureOCRResult
    let barcodes: [CaptureBarcodeHit]
}

// MARK: - Pure parsers & matchers (unit-testable)

enum CaptureWiFiPayloadParser {
    /// Parses ZXing `WIFI:T:WPA;S:My\;SSID;P:pass\:word;;` payloads with proper backslash unescaping.
    static func parse(_ payload: String) -> CaptureWiFiCredentials? {
        guard payload.uppercased().hasPrefix("WIFI:") else { return nil }
        let body = payload.dropFirst(5)
        var fields: [String] = []
        var current = ""
        var escaped = false

        for ch in body {
            if escaped {
                current.append(ch)
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if ch == ";" {
                if !current.isEmpty { fields.append(current) }
                current = ""
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty { fields.append(current) }

        var ssid: String?
        var password: String?
        var security: String?
        for field in fields {
            guard let colon = field.firstIndex(of: ":") else { continue }
            let key = field[..<colon].uppercased()
            let value = String(field[field.index(after: colon)...])
            switch key {
            case "S": ssid = value
            case "P": password = value
            case "T": security = value
            default: break
            }
        }
        guard let ssid, !ssid.isEmpty else { return nil }
        return CaptureWiFiCredentials(ssid: ssid, password: password, security: security)
    }
}

enum CaptureSensitiveMatcher {
    private static let directPatterns: [String] = [
        // API keys, tokens, JWTs
        #"\b(?:sk|pk|rk|ghp|gho|ghu|ghs|glpat|xoxb|xoxp|AIza|AKIA)[A-Za-z0-9_\-]{12,}\b"#,
        #"\beyJ[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{8,}\b"#,
        // Email addresses
        #"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#,
        // Mainland China mobile numbers
        #"(?<!\d)1[3-9]\d{9}(?!\d)"#,
        // 18-digit Chinese national ID
        #"(?<!\d)[1-9]\d{5}(?:19|20)\d{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01])\d{3}[\dXx](?!\d)"#,
        // IPv4 addresses
        #"(?<!\d)(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)(?:\.(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)){3}(?!\d)"#
    ]

    private static let cardRegex = try? NSRegularExpression(
        pattern: #"(?<!\d)(?:\d[ \-]?){15,18}\d(?!\d)"#,
        options: []
    )

    private static let compiledDirectRegexes: [NSRegularExpression] = directPatterns.compactMap {
        try? NSRegularExpression(pattern: $0, options: [])
    }

    static func sensitiveRanges(in text: String) -> [Range<String.Index>] {
        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
        var raw: [Range<String.Index>] = []
        for regex in compiledDirectRegexes {
            for match in regex.matches(in: text, options: [], range: fullRange) {
                if let range = Range(match.range, in: text) { raw.append(range) }
            }
        }
        if let cardRegex {
            for match in cardRegex.matches(in: text, options: [], range: fullRange) {
                if let range = Range(match.range, in: text), passesLuhn(String(text[range])) {
                    raw.append(range)
                }
            }
        }
        // Merge overlapping/duplicate ranges so one token never produces stacked mosaics.
        let sorted = raw.sorted { $0.lowerBound < $1.lowerBound }
        var merged: [Range<String.Index>] = []
        for r in sorted {
            if let last = merged.last, r.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, r.upperBound)
            } else {
                merged.append(r)
            }
        }
        return merged
    }

    private static func passesLuhn(_ candidate: String) -> Bool {
        let digits = candidate.compactMap { $0.wholeNumberValue }
        guard (16...19).contains(digits.count) else { return false }
        var sum = 0
        for (idx, d) in digits.reversed().enumerated() {
            if idx % 2 == 1 {
                let doubled = d * 2
                sum += doubled > 9 ? doubled - 9 : doubled
            } else {
                sum += d
            }
        }
        return sum % 10 == 0
    }
}

enum CaptureTableFormatter {
    /// Attempts to reconstruct a Markdown table when OCR lines form >= 2 rows and >= 2 aligned columns.
    static func markdownTable(from lines: [CaptureOCRLine]) -> String? {
        guard lines.count >= 4 else { return nil }

        // Group into visual rows by vertical midpoint overlap.
        let sortedByY = lines.sorted { $0.normalizedRect.midY < $1.normalizedRect.midY }
        var rows: [[CaptureOCRLine]] = []
        for line in sortedByY {
            if var lastRow = rows.last,
               let anchor = lastRow.first,
               abs(line.normalizedRect.midY - anchor.normalizedRect.midY) <= max(anchor.normalizedRect.height, line.normalizedRect.height) * 0.6 {
                lastRow.append(line)
                rows[rows.count - 1] = lastRow
            } else {
                rows.append([line])
            }
        }

        guard rows.count >= 2 else { return nil }
        let sortedRows = rows.map { $0.sorted { $0.normalizedRect.minX < $1.normalizedRect.minX } }
        let multiColRowCount = sortedRows.filter { $0.count >= 2 }.count
        guard multiColRowCount >= 2, multiColRowCount * 2 >= sortedRows.count else { return nil }

        // Cluster column anchor X coordinates.
        var colAnchors: [CGFloat] = []
        let allCells = sortedRows.flatMap { $0 }.sorted { $0.normalizedRect.minX < $1.normalizedRect.minX }
        for cell in allCells {
            if let idx = colAnchors.firstIndex(where: { abs($0 - cell.normalizedRect.minX) < 0.08 }) {
                colAnchors[idx] = (colAnchors[idx] + cell.normalizedRect.minX) * 0.5
            } else {
                colAnchors.append(cell.normalizedRect.minX)
            }
        }
        colAnchors.sort()
        guard colAnchors.count >= 2 else { return nil }

        func escapeCell(_ s: String) -> String {
            s.replacingOccurrences(of: "|", with: "\\|").trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var grid: [[String]] = []
        for row in sortedRows {
            var cells = Array(repeating: "", count: colAnchors.count)
            for item in row {
                let bestCol = colAnchors.enumerated().min(by: {
                    abs($0.element - item.normalizedRect.minX) < abs($1.element - item.normalizedRect.minX)
                })?.offset ?? 0
                if cells[bestCol].isEmpty {
                    cells[bestCol] = escapeCell(item.text)
                } else {
                    cells[bestCol] += " " + escapeCell(item.text)
                }
            }
            grid.append(cells)
        }

        guard let header = grid.first else { return nil }
        var mdLines: [String] = []
        mdLines.append("| " + header.joined(separator: " | ") + " |")
        mdLines.append("| " + header.map { _ in "---" }.joined(separator: " | ") + " |")
        for row in grid.dropFirst() {
            mdLines.append("| " + row.joined(separator: " | ") + " |")
        }
        return mdLines.joined(separator: "\n")
    }
}

// MARK: - Live Vision service

enum CaptureVisionService {
    /// Converts a Vision bottom-left normalized rect into a top-left normalized rect.
    private static func topLeftNormalizedRect(_ visionRect: CGRect) -> CGRect {
        CGRect(
            x: visionRect.minX,
            y: max(0, 1.0 - visionRect.maxY),
            width: visionRect.width,
            height: visionRect.height
        )
    }

    static func recognizeText(in cgImage: CGImage) async -> CaptureOCRResult {
        await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.recognitionLanguages = ["zh-Hans", "en-US", "zh-Hant", "ja-JP"]

            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            do {
                try handler.perform([request])
            } catch {
                return CaptureOCRResult(fullText: "", lines: [], markdownTable: nil)
            }

            let observations = request.results ?? []
            var lines: [CaptureOCRLine] = []
            for obs in observations {
                guard let top = obs.topCandidates(1).first else { continue }
                let text = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                lines.append(CaptureOCRLine(
                    text: text,
                    normalizedRect: topLeftNormalizedRect(obs.boundingBox)
                ))
            }

            let sorted = lines.sorted { lhs, rhs in
                if abs(lhs.normalizedRect.midY - rhs.normalizedRect.midY) > 0.015 {
                    return lhs.normalizedRect.midY < rhs.normalizedRect.midY
                }
                return lhs.normalizedRect.minX < rhs.normalizedRect.minX
            }

            let fullText = sorted.map(\.text).joined(separator: "\n")
            let table = CaptureTableFormatter.markdownTable(from: sorted)
            return CaptureOCRResult(fullText: fullText, lines: sorted, markdownTable: table)
        }.value
    }

    static func detectBarcodes(in cgImage: CGImage) async -> [CaptureBarcodeHit] {
        await Task.detached(priority: .userInitiated) {
            let request = VNDetectBarcodesRequest()
            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            do {
                try handler.perform([request])
            } catch {
                return []
            }
            let observations = request.results ?? []
            return observations.compactMap { obs in
                guard let payload = obs.payloadStringValue, !payload.isEmpty else { return nil }
                return CaptureBarcodeHit(
                    payload: payload,
                    normalizedRect: topLeftNormalizedRect(obs.boundingBox),
                    wifi: CaptureWiFiPayloadParser.parse(payload)
                )
            }
        }.value
    }

    /// Detects sensitive tokens (API keys, emails, phones, IDs, IPs, bank cards) and returns
    /// their top-left normalized bounding boxes ready to be converted into mosaic annotations.
    static func detectSensitiveNormalizedRects(in cgImage: CGImage) async -> [CGRect] {
        await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            request.recognitionLanguages = ["en-US", "zh-Hans"]

            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            do {
                try handler.perform([request])
            } catch {
                return []
            }

            var rects: [CGRect] = []
            for obs in request.results ?? [] {
                guard let candidate = obs.topCandidates(1).first else { continue }
                let str = candidate.string
                let ranges = CaptureSensitiveMatcher.sensitiveRanges(in: str)
                for range in ranges {
                    if let box = try? candidate.boundingBox(for: range)?.boundingBox {
                        let padded = topLeftNormalizedRect(box).insetBy(dx: -0.004, dy: -0.004)
                        rects.append(padded.intersection(CGRect(x: 0, y: 0, width: 1, height: 1)))
                    }
                }
            }
            // Merge overlapping normalized boxes so redaction produces clean non-duplicate patches.
            var merged: [CGRect] = []
            for rect in rects {
                if let idx = merged.firstIndex(where: { $0.intersects(rect) }) {
                    merged[idx] = merged[idx].union(rect)
                } else {
                    merged.append(rect)
                }
            }
            return merged
        }.value
    }
}
