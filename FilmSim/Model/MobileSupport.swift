import Foundation

/// Public places FilmSim points people to. The settings sheet and the contact
/// sheet share these values so a changed address only has to be updated once.
enum MobileSupport {
    static let homepageURLString = "https://filmsim.pages.dev"
    static let privacyURLString = "https://filmsim.pages.dev/privacy"
    static let email = "filmsim@outlook.com"
    /// Public home of the GPL corresponding source for the engine and this
    /// app. The repository is still private while the release is prepared.
    static let sourceCodeURLString = "https://github.com/lytaiyuan/FilmSim-public"
    static let spektrafilmURLString = "https://github.com/andreavolpato/spektrafilm"
    static let gplURLString = "https://www.gnu.org/licenses/gpl-3.0.html"
    static let ccBYSAURLString = "https://creativecommons.org/licenses/by-sa/4.0/"

    static var homepageURL: URL? { URL(string: homepageURLString) }
    static var privacyURL: URL? { URL(string: privacyURLString) }
    static var sourceCodeURL: URL? { URL(string: sourceCodeURLString) }
    static var spektrafilmURL: URL? { URL(string: spektrafilmURLString) }
    static var gplURL: URL? { URL(string: gplURLString) }
    static var ccBYSAURL: URL? { URL(string: ccBYSAURLString) }
    static var mailURL: URL? { URL(string: "mailto:\(email)") }
}
