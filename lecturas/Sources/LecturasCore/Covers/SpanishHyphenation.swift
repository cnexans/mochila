import Foundation

/// Where a long cover-title word may be broken with «-»: Spanish syllable boundaries (review round 2; Implementation
/// decisions «Cover hyphenation»). Rules, over clusters folded to their lowercase base letter:
/// vowels `a e i o u` (accented or with diéresis) and `y` when no vowel follows it; adjacent vowels are never split
/// (diphthongs and hiatus stay together); between two vowel groups with consonants c₁…cₙ: n = 1 → before c₁;
/// n = 2 → before c₁ when c₁c₂ is an inseparable pair (`pl pr bl br cl cr dr fl fr gl gr kl kr tr ch ll rr`; «tl» splits, as in Spain: at-lán), else
/// before c₂; n ≥ 3 → before cₙ₋₁ when cₙ₋₁cₙ is inseparable, else before cₙ. A word with a letter outside a–z/ñ
/// (Greek, CJK…) or a digit has no syllable breaks (the old last-cluster-that-fits rule applies); punctuation clusters
/// split the word into independent runs. A break needs ≥ 3 clusters before it and ≥ 2 after it.
public enum SpanishHyphenation {
    static let inseparable: Set<String> = ["pl", "pr", "bl", "br", "cl", "cr", "dr", "fl", "fr", "gl", "gr", "kl", "kr",
                                           "tr", "ch", "ll", "rr"]

    /// The folded base letter of a cluster: «a»…«z», «ñ», or nil (not a Latin letter); `digit` when it is a number.
    static func base(_ cluster: String) -> Character? {
        guard let first = cluster.unicodeScalars.first else { return nil }
        let lower = String(first).lowercased()
        if lower == "ñ" { return "ñ" }
        let folded = lower.decomposedStringWithCanonicalMapping.unicodeScalars.first.map(Character.init)
        guard let f = folded, f.isASCII, f.isLetter else { return nil }
        return f
    }

    /// The cluster indices `k` (break before cluster k) allowed in `clusters`, ascending.
    public static func breaks(_ clusters: [String]) -> [Int] {
        var out: [Int] = []
        var runStart = 0
        var i = 0
        func isLetterCluster(_ c: String) -> Bool { c.unicodeScalars.first?.properties.isAlphabetic ?? false }
        func isDigitCluster(_ c: String) -> Bool { c.unicodeScalars.first.map { CharacterSet.decimalDigits.contains($0) } ?? false }
        if clusters.contains(where: { (isLetterCluster($0) && base($0) == nil) || isDigitCluster($0) }) { return [] }
        while i <= clusters.count {
            if i == clusters.count || !isLetterCluster(clusters[i]) {
                out += run(Array(clusters[runStart..<i]).compactMap(base), offset: runStart)
                runStart = i + 1
            }
            i += 1
        }
        return out.filter { $0 >= 3 && clusters.count - $0 >= 2 }
    }

    static func run(_ letters: [Character], offset: Int) -> [Int] {
        let n = letters.count
        guard n >= 2 else { return [] }
        let vowels: Set<Character> = ["a", "e", "i", "o", "u"]
        var isVowel = letters.map { vowels.contains($0) }
        for k in 0..<n where letters[k] == "y" { isVowel[k] = !(k + 1 < n && vowels.contains(letters[k + 1])) }
        var out: [Int] = []
        var k = 0
        var seenVowel = false
        while k < n {
            if isVowel[k] { seenVowel = true; k += 1; continue }
            let start = k
            while k < n && !isVowel[k] { k += 1 }
            guard seenVowel, k < n else { continue }  // leading or trailing consonants: no break
            let count = k - start
            func pair(_ a: Int) -> Bool { inseparable.contains(String([letters[a], letters[a + 1]])) }
            let at: Int
            switch count {
            case 1: at = start
            case 2: at = pair(start) ? start : start + 1
            default: at = pair(k - 2) ? k - 2 : k - 1
            }
            out.append(offset + at)
        }
        return out
    }
}
