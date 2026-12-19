import Foundation

/// Lightweight registrable-domain helper covering common multi-label public suffixes
/// so host-lock does not misclassify same-site subdomains (e.g. `video.example.co.uk`)
/// as cross-site ad redirects.
enum PublicSuffixHelper {
    private static let multiPartSuffixes: Set<String> = [
        // UK / Commonwealth
        "co.uk", "org.uk", "ac.uk", "gov.uk", "me.uk", "net.uk",
        "com.au", "net.au", "org.au", "edu.au", "gov.au",
        "co.nz", "net.nz", "org.nz",
        "co.za", "org.za",
        // East Asia
        "com.cn", "net.cn", "org.cn", "gov.cn", "edu.cn", "ac.cn",
        "com.hk", "org.hk", "edu.hk", "gov.hk", "net.hk",
        "com.tw", "org.tw", "edu.tw", "gov.tw", "net.tw", "idv.tw",
        "co.jp", "ne.jp", "or.jp", "ac.jp", "go.jp", "gr.jp", "ed.jp",
        "co.kr", "or.kr", "ne.kr", "go.kr", "ac.kr", "re.kr",
        "com.sg", "org.sg", "edu.sg", "gov.sg",
        "com.my", "net.my", "org.my",
        // Americas / Europe / Others
        "com.br", "net.br", "org.br", "gov.br",
        "com.mx", "org.mx", "gob.mx",
        "com.ar", "org.ar",
        "co.in", "net.in", "org.in", "ac.in", "gov.in",
        "co.id", "or.id", "ac.id", "go.id",
        "co.th", "or.th", "ac.th", "go.th",
        "com.vn", "org.vn", "edu.vn", "gov.vn",
        "com.tr", "org.tr", "gov.tr",
        "com.ua", "org.ua", "net.ua",
        "com.pl", "net.pl", "org.pl",
        "co.il", "org.il", "ac.il",
        "com.es", "nom.es", "org.es",
        "co.za", "com.pe", "com.co", "com.ph", "com.pk", "com.eg", "com.sa"
    ]

    static func registrableDomain(of host: String) -> String {
        let cleaned = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let parts = cleaned.split(separator: ".").map(String.init)
        guard parts.count >= 2 else { return cleaned }

        // IPv4 address check: keep full IP
        if parts.count == 4 && parts.allSatisfy({ Int($0) != nil }) {
            return cleaned
        }

        let lastTwo = parts.suffix(2).joined(separator: ".")
        if parts.count >= 3 && multiPartSuffixes.contains(lastTwo) {
            return parts.suffix(3).joined(separator: ".")
        }
        return lastTwo
    }
}
