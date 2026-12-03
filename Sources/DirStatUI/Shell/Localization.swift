import Foundation

extension Bundle {
    /// The bundle that holds the app's strings (`Resources/Localizable.xcstrings`).
    ///
    /// In the assembled app that is the main bundle: `make-app.sh` installs the compiled
    /// `<lang>.lproj` folders in `Contents/Resources`, which is where SwiftUI looks up its
    /// literals and what tells macOS which languages the app speaks. Everywhere else
    /// (`swift test`, `swift run`) it is SwiftPM's resource bundle for this target.
    ///
    /// Pass it to every `String(localized:bundle:comment:)` in DirStatUI and the app target.
    public static let l10n: Bundle = {
        let main = Bundle.main
        if main.url(forResource: "Localizable", withExtension: "strings") != nil
            || main.url(forResource: "Localizable", withExtension: "stringsdict") != nil {
            return main
        }
        return .module
    }()
}
