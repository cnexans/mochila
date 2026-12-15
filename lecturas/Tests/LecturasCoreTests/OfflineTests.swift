import XCTest
@_spi(Lecturas) import LibretaCore
@testable import LecturasCore

final class OfflineTests: XCTestCase {
    func testRecoveryRequiresLocalEvidenceAndRespectsReviewScope() {
        let title = "Retrieval-Augmented Generation for Search"
        XCTAssertNil(OfflineOrganization.reviewSubject(title: title, text: ""))
        let sample = "retrieval augmented generation. Retrieval-augmented generation."
        XCTAssertEqual(OfflineOrganization.reviewSubject(title: title, text: sample),
                       "Generación aumentada por recuperación")
        var analysis = LibraryTopics.Analysis()
        analysis.assignments = ["strong": "Redes", "weak": "Otros", "ambiguous": "Otros"]
        analysis.uncertain = ["weak", "ambiguous"]
        let candidates = ["strong": "Informática", "weak": "Física", "missing": "Historia", "saved": "Otro"]
        analysis.recover(candidates, eligible: ["strong", "weak", "missing", "ambiguous"])
        XCTAssertEqual(analysis.assignments, ["strong": "Redes", "weak": "Física", "missing": "Historia", "ambiguous": "Otros"])
        XCTAssertEqual(analysis.uncertain, ["ambiguous"])
    }

    func testColdStart() {
        let text = "Álgebra lineal\nAutor: Laura Ruiz\nTrabajo práctico\nCalcular matrices y autovalores"
        let o = OfflineOrganization.predict(text, metadata: BookMetadata(), pages: 5)
        XCTAssertEqual(o.category, "guias-practicas")
        XCTAssertEqual(o.title, "Álgebra lineal")
        XCTAssertEqual(o.author, "Laura Ruiz")
        XCTAssertEqual(o.tags.first, "Álgebra lineal")
        XCTAssertTrue(OfflineOCR.needsRecognition("1"))
        XCTAssertFalse(OfflineOCR.needsRecognition(text))
        XCTAssertNil(OfflineOrganization.predict("", metadata: BookMetadata(), pages: 1).category)
    }

    func testTypesetHeading() {
        let result = OfflineOrganization.predict("Geometr´ıa T.P. 2\nCalcular el radio de una circunferencia", metadata: BookMetadata(), pages: 2)
        XCTAssertEqual(result.title, "Geometría T.P. 2")
        XCTAssertEqual(result.category, "guias-practicas")
        XCTAssertEqual(result.tags.first, "Geometría")
    }

    func testConsensus() {
        let examples = [("Geometría proyectiva I", ["Geometría"]), ("Geometría proyectiva II", ["Geometría", "Física"])]
        XCTAssertEqual(TopicClusters.infer("Geometría proyectiva III", examples: examples), ["Geometría"])
        XCTAssertEqual(TopicClusters.infer("Literatura comparada", examples: examples), [])
    }

    func testImportRespectsEditsAndExplicitCategory() throws {
        let temp = try TempLibrary()
        let file = try temp.write("001.pdf", Fixtures.pdf(pages: [["Geometry and algebra", "Abstract", "Keywords and references", "A sufficiently long line for this example"]]))
        let options = ImportOptions(categoryId: Category.defaultId, tags: ["Manual"], organizeOffline: true)
        let book = try XCTUnwrap(Importer.run(temp.library, paths: [file], options: options).first?.book)
        XCTAssertEqual(book.category.id, Category.defaultId)
        XCTAssertEqual(book.tags.first, "Manual")
        XCTAssertTrue(book.tags.contains("Geometría"))
        XCTAssertEqual(Importer.run(temp.library, paths: [file], options: options).first?.status, .skipped)
    }
}

extension OfflineTests {
    func testPaperUsesGeneratedCoverButRetainsFirstPage() throws {
        let temp = try TempLibrary()
        let file = try temp.write("paper.pdf", Fixtures.pdf(pages: [["A research paper", "Abstract and keywords", "A long line of text for the test"]], imageCover: true))
        let id = try XCTUnwrap(Category.builtins.first { $0.slug == "papers" }?.id)
        let options = ImportOptions(categoryId: id, minimumFreeBytes: 0, organizeOffline: true)
        let book = try XCTUnwrap(Importer.run(temp.library, paths: [file], options: options).first?.book)
        XCTAssertEqual(book.cover.mode, .generated)
        XCTAssertEqual(book.cover.source, .pdfPage)
        XCTAssertEqual(try temp.library.setCover(book.id, CoverChange(generated: false)).cover.mode, .book)
    }
}

extension OfflineTests {
    func testIndexedSuggestionsPreserveExistingMetadata() throws {
        let temp = try TempLibrary()
        let file = try temp.write("sample.pdf", Fixtures.pdf(pages: [["Abstract", "Keywords", "We propose a novel approach to machine learning and neural networks.", "References"]], title: "Study"))
        let book = try XCTUnwrap(temp.add([file], options: ImportOptions(tags: ["Manual"], minimumFreeBytes: 0)).first?.book)
        let guess = try temp.library.offlineSuggestions(for: book)
        XCTAssertEqual(guess.category, "papers")
        XCTAssertTrue(guess.tags.contains("Inteligencia artificial"))
        let saved = try XCTUnwrap(temp.library.book(id: book.id))
        XCTAssertEqual(saved.tags, ["Manual"])
        XCTAssertEqual(saved.category, book.category)
    }
}

extension OfflineTests {
    func testBothGuideKindsDefaultToGeneratedWhileBooksKeepImage() throws {
        for slug in ["guias-practicas", "guias-teoricas", "apuntes", "ejercicios", "libros"] {
            let temp = try TempLibrary()
            let file = try temp.write("material.pdf", Fixtures.pdf(pages: [["Material"]], imageCover: true))
            let id = try XCTUnwrap(Category.builtins.first { $0.slug == slug }?.id)
            let options = ImportOptions(categoryId: id, minimumFreeBytes: 0)
            let b = try XCTUnwrap(Importer.run(temp.library, paths: [file], options: options).first?.book)
            XCTAssertEqual(b.cover.mode, slug == "libros" ? .book : .generated)
            XCTAssertEqual(b.cover.source, .pdfPage)
        }
    }
}

extension OfflineTests {
    func testSubjectUsesIndexedBodyNotImportedLabels() throws {
        let temp = try TempLibrary()
        let file = try temp.write("geometry.pdf", Fixtures.pdf(pages: [
            ["This is an introduction to the course."],
            ["Saving throw and hit points. The dungeon master checks armor class."]
        ], title: "Álgebra lineal"))
        let options = ImportOptions(tags: ["Matemáticas", "Física"], minimumFreeBytes: 0)
        let b = try XCTUnwrap(temp.add([file], options: options).first?.book)
        XCTAssertEqual(try temp.library.indexedSubject(b), "Juegos de rol")
        XCTAssertEqual(OfflineOrganization.subject(text: "Machine learning and neural networks"), "Informática")
        XCTAssertEqual(OfflineOrganization.subject(text: "Álgebra lineal y espacios vectoriales"), "Matemáticas")
        XCTAssertNil(OfflineOrganization.subject(text: "Página 1 de 20"))
        XCTAssertNil(OfflineOrganization.subject(text: "Machine learning. Saving throw."))
    }
}

extension OfflineTests {
    func testDiscoversNewTopicsWithoutMetadata() {
        var corpus = ["empty": "", "outlier": "A short unrelated story"]
        for i in 0..<4 {
            corpus["a\(i)"] = "coral reefs and coral reefs"
            corpus["b\(i)"] = "energía solar y energía solar"
        }
        let topics = LibraryTopics.discover(corpus)
        XCTAssertEqual(topics.count, 8)
        XCTAssertEqual(topics["a0"], "Coral reefs")
        XCTAssertEqual(topics["b1"], "Energía solar")
        XCTAssertEqual(topics, LibraryTopics.discover(corpus))
        XCTAssertTrue(LibraryTopics.discover(["1": "cold fusion", "2": "cold fusion"]).isEmpty)
    }
}

extension OfflineTests {
    func testTopicNamingUnifiesTranslationsAndProtectsEdits() async {
        let evidence = ["Solar energy": "solar panels", "Energía solar": "paneles solares", "Music": "music"]
        let names = await TopicNaming.suggest(evidence: evidence, saved: ["Music": "Música"]) { prompt in
            prompt.contains("paneles solares") ? "0|Energía solar\n1|Energía fotovoltaica\n9|Ruido" : "2|0\n1|0\n99|1"
        }
        XCTAssertEqual(names["Energía solar"], "Energía solar")
        XCTAssertEqual(names["Solar energy"], "Energía solar")
        XCTAssertEqual(names["Music"], "Música")
        let offline = await TopicNaming.suggest(evidence: evidence, saved: [:]) { _ in nil }
        XCTAssertEqual(offline["Solar energy"], offline["Energía solar"])
    }
}

extension OfflineTests {
    func testAmbiguousInitialsNeverMergeUnrelatedTopics() async {
        let evidence = ["Nearest neighbor": "neighbors", "Neural network": "network"]
        let names = await TopicNaming.suggest(evidence: evidence, saved: [:]) {
            $0.contains("origen|destino") ? "1|0" : "0|NN\n1|NN"
        }
        XCTAssertEqual(names["Nearest neighbor"], "Vecinos más cercanos")
        XCTAssertEqual(names["Neural network"], "Redes neuronales")
    }
}

extension OfflineTests {
    func testEquivalenceNeedsSharedTranslatedEvidence() async {
        let terms = ["Coastal ecology": "coast", "Ecología litoral": "litoral", "Music theory": "music"]
        let result = await TopicNaming.suggest(evidence: terms, saved: [:]) { prompt in
            prompt.contains("origen|destino") ? "0|1" : "0|Ecología costera\n1|Ecología litoral\n2|Teoría musical"
        }
        XCTAssertEqual(result["Coastal ecology"], "Ecología litoral")
        XCTAssertEqual(result["Music theory"], "Teoría musical")
        let nonsense = await TopicNaming.suggest(evidence: terms, saved: [:]) { prompt in
            prompt.contains("origen|destino") ? "0|1\n1|2" : "0|Ecología costera\n1|Ecología litoral\n2|Teoría musical"
        }
        XCTAssertEqual(nonsense["Coastal ecology"], "Ecología costera")
    }
}

extension OfflineTests {
    func testReusingCorpusAcrossGranularities() {
        var samples: [String: String] = [:]
        for phrase in ["coral reefs", "solar energy", "complex analysis", "machine learning"] {
            for i in 1...4 { samples["\(phrase)\(i)"] = "\(phrase) and \(phrase)" }
        }
        let corpus = LibraryTopics.prepare(samples)
        XCTAssertEqual(corpus.recommended, 5)
        let four = LibraryTopics.analyze(corpus, count: 4)
        XCTAssertEqual(four.evidence.count, 4)
        XCTAssertEqual(four.assignments.count, 16)
        let two = LibraryTopics.analyze(corpus, count: 2)
        XCTAssertEqual(two.evidence.count, 2)
        XCTAssertEqual(two.assignments.count, 16)
        XCTAssertFalse(two.uncertain.isEmpty)
        XCTAssertEqual(four.assignments, LibraryTopics.analyze(corpus, count: 4).assignments)
    }
}

extension OfflineTests {
    func testOnlyIgnoreStaleLinearizationOnInMemoryCopy() throws {
        let source = Data("%PDF-1.4\n1 0 obj <</Linearized 1/L 30/N 2>> endobj\n%%EOF".utf8)
        let copy = try XCTUnwrap(PDFBook.withoutStaleHint(source))
        XCTAssertEqual(copy.count, source.count)
        XCTAssertTrue(String(decoding: source, as: UTF8.self).contains("/Linearized"))
        XCTAssertFalse(String(decoding: copy, as: UTF8.self).contains("/Linearized"))
        XCTAssertNil(PDFBook.withoutStaleHint(Data("%PDF-1.4\n1 0 obj <</Linearized 1/L 999>> endobj".utf8)))
        XCTAssertNil(PDFBook.withoutStaleHint(Data("invalid".utf8)))
    }
}

#if DEBUG
extension OfflineTests {
    func testRepairPreservesRecordAndRequiresCorrectDigest() throws {
        let t = try TempLibrary()
        let file = try t.write("a.pdf", Fixtures.pdf(pages: [["original"]], title: "A"))
        let b = try XCTUnwrap(t.add([file], index: false).first?.book)
        let lib = t.library
        try lib.db.run("UPDATE books SET text_state='failed' WHERE id=?", [b.id])
        let failed = try lib.requireBook(b.id)
        let copy = try t.write("b.pdf", Fixtures.pdf(pages: [["repaired"]], title: "B"))
        let hash = try Hashing.sha256(fileAt: copy)
        XCTAssertThrowsError(try lib.installRepairedPDF(failed, from: copy, expected: "wrong"))
        try lib.installRepairedPDF(failed, from: copy, expected: hash)
        XCTAssertEqual(try lib.requireBook(b.id).sha256, hash)
        XCTAssertEqual(try lib.requireBook(b.id).title, b.title)
        XCTAssertTrue(try lib.check(deep: true).isEmpty)
    }
}
#endif

final class SemanticTests: XCTestCase {
    func testSignedVectorsAndEquivalentLabels() {
        let vectors = ["a": [1.0, 0], "b": [0.9, -0.1], "c": [-1, 0], "d": [-1, 0.1]]
        let groups = LibraryTopics.semanticGroups(vectors, count: 2)
        XCTAssertEqual(Set(groups.map { $0.sorted().joined() }), ["ab", "cd"])
        let result = LibraryTopics.namedGroups(groups, names: ["Tema", "Tema"])
        XCTAssertEqual(result.assignments.count, 4)
        XCTAssertEqual(Set(result.assignments.values), ["Tema"])
        XCTAssertTrue(LibraryTopics.semanticGroups(["a":[0]], count: 2).isEmpty)
        XCTAssertEqual(LibraryTopics.semanticGroups(["a":[1],"b":[1]], count: 4).count, 1)
    }
}

final class TopicPoolTests: XCTestCase {
    func testThresholdCoverageAndGranularity() {
        var types = ["x":"guides", "y":"notes"]
        for i in 0..<12 { types["b\(i)"] = "books"; types["p\(i)"] = "papers" }
        let pools = TopicPool.plan(types, books: "books")
        XCTAssertEqual(pools.map(\.recommended), [3, 4, 2])
        XCTAssertEqual(pools.last?.ids, ["x", "y"])
        XCTAssertEqual(pools.flatMap(\.ids).sorted(), types.keys.sorted())
        XCTAssertEqual(TopicPool.plan(["x":"books"], books: "books").first?.recommended, 1)
        XCTAssertTrue(TopicPool.plan([:], books: "books").isEmpty)
    }
}

final class Semantic17Tests: XCTestCase {
    func testDistributedWindowsAndBoundaryExamples() {
        let text = String(repeating: "a", count: 8000) + String(repeating: "b", count: 2000)
        let sample = SemanticTopics.sample(title: "Título", text: text)
        XCTAssertTrue(sample.hasPrefix("Título | "))
        XCTAssertTrue(sample.contains("bbbb"))
        XCTAssertLessThanOrEqual(sample.utf8.count, 1600)
        let ids = (0..<15).map(String.init)
        XCTAssertEqual(SemanticTopics.examples(ids), ["0","2","4","6","8","10","12","14"])
    }
    func testClusteringAndIsolation() {
        let data = ["a":[1.0,0],"b":[0.98,0.02],"c":[0,1],"d":[0.02,0.98],"e":[-1,-1]]
        let result = SemanticTopics.cluster(data, count: 3)
        XCTAssertEqual(Set(result.groups.map { $0.sorted().joined() }), ["ab","cd","e"])
        XCTAssertEqual(result.pending, ["e"])
        XCTAssertEqual(SemanticTopics.cluster(["a":[1],"b":[1]], count: 2).groups.count, 1)
        XCTAssertEqual(SemanticTopics.blend(title: [1,0], sample: [0,1])[0], 3/sqrt(10), accuracy: 0.00001)
    }
}
