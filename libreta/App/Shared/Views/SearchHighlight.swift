import Foundation
import LibretaCore
import SwiftUI

/// A search hit's context drawn with its matched terms highlighted (docs/SPEC.md "Search hits carry ranges"): the
/// core's `text` holds the user's words as they are (their own « » included) and `matches` the UTF-16 ranges of the
/// terms, so nothing in the text is ever taken for a marker. Used by the library's results and both editors' search.
enum SearchHighlight {
    /// `text` split into runs, `true` for matched ones. Ranges out of bounds, overlapping, or cutting a surrogate pair
    /// are skipped (the text is still shown whole).
    static func runs(text: String, matches: [Range<Int>]) -> [(String, Bool)] {
        let utf16Count = text.utf16.count
        var out: [(String, Bool)] = []
        var cursor = text.startIndex
        for m in matches.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            guard m.lowerBound >= 0, m.upperBound <= utf16Count, !m.isEmpty,
                  let r = Range(NSRange(location: m.lowerBound, length: m.count), in: text),
                  // An offset inside a surrogate pair is not a scalar boundary: such a range is not the core's.
                  r.lowerBound.samePosition(in: text.unicodeScalars) != nil,
                  r.upperBound.samePosition(in: text.unicodeScalars) != nil,
                  !r.isEmpty, r.lowerBound >= cursor else { continue }
            if cursor < r.lowerBound { out.append((String(text[cursor..<r.lowerBound]), false)) }
            out.append((String(text[r]), true))
            cursor = r.upperBound
        }
        if cursor < text.endIndex { out.append((String(text[cursor...]), false)) }
        return out
    }

    /// Matched runs bold on a soft yellow, the rest plain.
    static func attributed(text: String, matches: [Range<Int>]) -> AttributedString {
        var out = AttributedString()
        for (piece, matched) in runs(text: text, matches: matches) {
            var a = AttributedString(piece)
            if matched {
                a.inlinePresentationIntent = .stronglyEmphasized
                a.backgroundColor = Color.yellow.opacity(0.35)
            }
            out += a
        }
        return out
    }

    static func attributed(_ hit: SearchHit) -> AttributedString { attributed(text: hit.text, matches: hit.matches) }
}
