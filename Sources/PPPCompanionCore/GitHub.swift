// Build a business card from a public GitHub profile. Only the username you type is sent; the
// GitHub REST API is public (unauthenticated, rate-limited). Nothing about you is transmitted.
import AppKit
import Foundation

public enum GitHub {
    public enum GHError: LocalizedError {
        case notFound(String)
        case http(Int)
        case offline(String)
        public var errorDescription: String? {
            switch self {
            case let .notFound(u): return "No GitHub user “\(u)”."
            case let .http(c): return "GitHub returned HTTP \(c) (you may have hit the rate limit)."
            case let .offline(e): return "Could not reach GitHub: \(e)"
            }
        }
    }

    static func get(_ url: URL) async throws -> (Data, HTTPURLResponse) {
        var r = URLRequest(url: url)
        r.setValue("PPPCompanion", forHTTPHeaderField: "User-Agent") // GitHub requires a UA; generic on purpose
        r.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        do {
            let (d, resp) = try await URLSession.shared.data(for: r)
            return (d, resp as! HTTPURLResponse)
        } catch { throw GHError.offline(error.localizedDescription) }
    }

    /// Fetch `username`'s profile and top repositories, as a ready-to-print business card.
    public static func card(username raw: String, dark: Bool = false, maxRepos: Int = 4) async throws -> Designs.Card {
        let user = raw.trimmingCharacters(in: CharacterSet(charactersIn: " @/")).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? raw
        let (data, resp) = try await get(URL(string: "https://api.github.com/users/\(user)")!)
        if resp.statusCode == 404 { throw GHError.notFound(raw) }
        guard resp.statusCode == 200, let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw GHError.http(resp.statusCode) }

        let login = str(j["login"]).isEmpty ? user : str(j["login"])
        let name = str(j["name"]).isEmpty ? login : str(j["name"])
        let location = str(j["location"])
        var detail = location
        let blog = str(j["blog"])
        if !blog.isEmpty { detail = location.isEmpty ? blog : "\(location) · \(blog)" }

        // top owned, non-fork repos by stars
        var repos = [String]()
        if let (rd, rr) = try? await get(URL(string: "https://api.github.com/users/\(user)/repos?per_page=100&type=owner&sort=pushed")!),
           rr.statusCode == 200, let arr = try? JSONSerialization.jsonObject(with: rd) as? [[String: Any]] {
            repos = arr.filter { !($0["fork"] as? Bool ?? false) }
                .sorted { ($0["stargazers_count"] as? Int ?? 0) > ($1["stargazers_count"] as? Int ?? 0) }
                .prefix(maxRepos)
                .map { str($0["full_name"]) }
                .filter { !$0.isEmpty }
        }

        var avatar: CGImage?
        if let a = URL(string: str(j["avatar_url"])), let (ad, ar) = try? await get(a), ar.statusCode == 200,
           let src = CGImageSourceCreateWithData(ad as CFData, nil) {
            avatar = CGImageSourceCreateImageAtIndex(src, 0, nil)
        }

        return Designs.Card(name: name, title: str(j["bio"]).isEmpty ? str(j["company"]) : str(j["bio"]),
                            handle: "@\(login)", detail: detail, url: str(j["html_url"]),
                            reposHeading: repos.isEmpty ? "Contributor to" : "Programmer of", repos: repos,
                            avatar: avatar, dark: dark)
    }

    private static func str(_ v: Any?) -> String { (v as? String) ?? "" }
}
