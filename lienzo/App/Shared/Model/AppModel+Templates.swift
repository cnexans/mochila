import Foundation
import LienzoCore

/// The template bank in the app (docs/SPEC.md «Templates»).
extension AppModel {
    static let templateLanguageDefaultsKey = "lienzo.templateLanguage"

    /// The language the person chose last; until then English on an English device and Spanish on any other.
    static func storedTemplateLanguage(defaults: UserDefaults = .standard, preferred: [String] = Locale.preferredLanguages) -> TemplateLanguage {
        if let raw = defaults.string(forKey: templateLanguageDefaultsKey), let language = TemplateLanguage(rawValue: raw) { return language }
        return (preferred.first ?? "es").lowercased().hasPrefix("en") ? .en : .es
    }

    func setTemplateLanguage(_ language: TemplateLanguage) {
        templateLanguage = language
        UserDefaults.standard.set(language.rawValue, forKey: Self.templateLanguageDefaultsKey)
    }

    /// Puts a template on the current board (below what it holds) or on a new top-level board, as one undo step, and
    /// shows it.
    func useTemplate(_ preset: TemplatePreset, onNewBoard: Bool) {
        commitEditing()
        commitLabelEditing()
        let language = templateLanguage
        let title = preset.title[language]
        let target: TemplateTarget
        if onNewBoard {
            target = .new(title: uniqueBoardTitle(title, parentId: nil), parentId: nil)
        } else {
            guard let boardId = navigation.currentBoardId else { return }
            target = .board(boardId)
        }
        guard let result = perform("Plantilla «\(title)»", { w in try w.useTemplate(preset.id, language: language, target: target) }) else { return }
        showsTemplates = false
        let use = result.value
        if use.createdBoard {
            navigate(to: use.boardId)
            zoomToFit()
        } else {
            frameItems(Array(use.result.idMap.values))
        }
        show("Plantilla «\(title)» añadida")
    }
}
