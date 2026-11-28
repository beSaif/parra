import Foundation

struct ReleaseUpdates {
    private struct Release: Decodable {
        let tag_name: String
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]

        struct Asset: Decodable {
            let name: String
        }
    }

    let repository: String
    let installedBuild: Int

    init?(bundle: Bundle = .main) {
        guard let repository = bundle.object(forInfoDictionaryKey: "ParraGitHubRepository") as? String,
              repository.range(of: #"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$"#, options: .regularExpression) != nil,
              let build = bundle.object(forInfoDictionaryKey: "ParraReleaseBuild") as? String,
              let installedBuild = Int(build), installedBuild > 0 else { return nil }
        self.repository = repository
        self.installedBuild = installedBuild
    }

    func check(completion: @escaping (URL?) -> Void) {
        let url = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        URLSession.shared.dataTask(with: request) { data, response, _ in
            guard (response as? HTTPURLResponse)?.statusCode == 200, let data else {
                completion(nil)
                return
            }
            completion(Self.updateURL(data: data, repository: repository, installedBuild: installedBuild))
        }.resume()
    }

    static func updateURL(data: Data, repository: String, installedBuild: Int) -> URL? {
        guard let release = try? JSONDecoder().decode(Release.self, from: data),
              !release.draft, !release.prerelease,
              release.assets.contains(where: { $0.name == "Parra.dmg" }) else { return nil }
        let tag = release.tag_name
        guard tag.range(of: #"^build-[0-9]+-[a-f0-9]{40}$"#, options: .regularExpression) != nil,
              let build = Int(tag.split(separator: "-")[1]),
              build > installedBuild else { return nil }
        return URL(string: "https://github.com/\(repository)/releases/tag/\(tag)")
    }
}
