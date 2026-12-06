import XCTest

/// Defect guarded (12-07 design pass): words drawn in a system colour too light to read on a light row. Orange text is
/// 2.2:1 on white, teal 2.6:1, green 2.2:1, under the 4.5:1 of text and even the 3:1 of bold text (HIG Accessibility ›
/// Vision: "Up to 17 pts | All | 4.5:1", "All | Bold | 3:1"). The 「现在在跑」 card drew its percent, the running step,
/// 「进行中」 and the finish time in the script's colour (orange for 终末地); warnings were orange words; Android's stamina
/// tiles titled 终末地 / 鸣潮 in orange / teal. The colour stays on symbols, dots and bars; words use the text colours.
/// The check: no `.foregroundStyle(<orange | green | teal | yellow | a script colour>)` on a chain that starts at a Text or a
/// warningLabel (whose triangle carries the orange itself).
final class TintedTextContrastTests: XCTestCase {
    static let light = try! NSRegularExpression(
        pattern: #"\.foregroundStyle\([^)]*(?:(?:Color)?\.(?:orange|green|teal|yellow)\b|\b(?:color|segColor|colour)\b)"#)

    /// "line text" of every light-tinted modifier whose chain begins at a Text.
    static func tintedText(_ lines: [String]) -> [String] {
        var out: [String] = []
        for (i, line) in lines.enumerated() {
            let c = RepoFiles.code(line)
            guard let m = light.firstMatch(in: c, range: NSRange(c.startIndex..., in: c)),
                  let r = Range(m.range, in: c) else { continue }
            // the chain's head: this line's code before the modifier, else the nearest line above that does not go on a
            // chain (`.`), a preprocessor branch (`#`) or a wrapped ternary (`?` / `:`)
            var head = String(c[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
            var j = i
            while head.isEmpty || head.first.map({ ".#?:".contains($0) }) == true {
                guard j > 0 else { break }
                j -= 1
                head = RepoFiles.code(lines[j]).trimmingCharacters(in: .whitespaces)
            }
            if (head.contains("Text(") || head.contains("warningLabel(")) && !head.contains("Image(") { out.append("\(i + 1) \(c.trimmingCharacters(in: .whitespaces))") }
        }
        return out
    }

    func testNoWordsInLightTints() throws {
        var hits: [String] = []
        for (path, lines) in try RepoFiles.swiftSources() { hits += Self.tintedText(lines).map { "\(path):\($0)" } }
        XCTAssertEqual(hits, [], "text in a colour under 3:1 on a light row")
    }

    func testTheScanCatchesTheOldLines() {
        XCTAssertEqual(Self.tintedText([#"Text("\(shiftPct)%").font(.headline).foregroundStyle(color)"#]).count, 1)
        XCTAssertEqual(Self.tintedText(["Text(\"进行中\")", "    .font(.caption2)", "    .foregroundStyle(color)"]).count, 1)
        XCTAssertEqual(Self.tintedText(["warningLabel(x)", "#if os(iOS)", "    .foregroundStyle(.orange)"]).count, 1)
        XCTAssertEqual(Self.tintedText(["Text(t.label).font(.subheadline).bold().foregroundStyle(colour)"]).count, 1)
        XCTAssertEqual(Self.tintedText(["Text(x)", "    .foregroundStyle(st.status == .running ? color : (st.done ? .primary : .secondary))"]).count, 1)
        XCTAssertEqual(Self.tintedText(["warningLabel(stale ? \"a\"", "             : \"b\")", "    .font(.footnote)",
                                        "    .foregroundStyle(.orange)"]).count, 1)
        // colour on a symbol or a shape is fine
        XCTAssertEqual(Self.tintedText(["Image(systemName: \"play.fill\").foregroundStyle(color)"]), [])
        XCTAssertEqual(Self.tintedText(["Image(systemName: \"checkmark.circle.fill\")", "    .font(.caption)",
                                        "    .foregroundStyle(color)"]), [])
    }
}
