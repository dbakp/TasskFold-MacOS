import SwiftUI
import CryptoKit

extension Store {
    /// Provider metadata supplies presentation only; project access is always checked by the server.
    var accountName: String {
        if localMode { return "Local Workspace" }
        let metadata = backend.session?.user.user_metadata ?? [:]
        let identity = backend.session?.user.identities?.first { $0.provider == "google" }?.identity_data ?? [:]
        let candidates = [profile.string("display_name"), identity["full_name"]?.text, identity["name"]?.text,
                          metadata["full_name"]?.text, metadata["name"]?.text, localMode ? "Local Workspace" : backend.session?.user.email]
        return candidates.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty } ?? "My Account"
    }
    var accountIdentity: Record {
        Record(["user_id": .string(userID), "display_name": .string(accountName),
                "avatar_url": (localMode ? nil : (avatarURL ?? backend.session?.user.googleAvatarURL)).map { .string($0.absoluteString) } ?? .null])
    }
}

struct MemberCache: Codable {
    var people: [String: [Record]] = [:]
    var dates: [String: Date] = [:]
    var signatures: [String: String] = [:]
}

extension Workspace {
    private var memberCacheURL: URL { store.cacheURL.deletingLastPathComponent().appending(path: "members-\(store.userID).json") }
    func restoreMemberCache() {
        guard rosterAccount != store.userID else { return }
        rosterAccount = store.userID
        rosterCache = (try? Data(contentsOf: memberCacheURL)).flatMap { try? TaskfoldJSONDecoder().decode(MemberCache.self, from: $0) } ?? MemberCache()
        // Rosters already in memory (a DEBUG fixture seeds them before the first load) win over the saved cache.
        projectMembers = rosterCache.people.merging(projectMembers) { _, current in current }
    }
    func persistMemberCache() {
        guard rosterAccount == store.userID else { return }
        rosterCache.people = projectMembers
        do {
            try FileManager.default.createDirectory(at: memberCacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try TaskfoldJSONEncoder().encode(rosterCache).write(to: memberCacheURL, options: .atomic)
        } catch { memberLoadError = "Names are available for this session, but couldn’t be saved for offline use." }
    }
    func refreshMemberDirectory(force projects: Set<String> = []) async {
        guard store.signedIn else { return }
        restoreMemberCache()
        guard !store.localMode else { return }
        guard store.online else { memberLoadError = "Offline. Showing cached names and photos; permissions are checked when changes sync."; return }
        let account = store.userID
        let available = Set(store.projects.map(\.id))
        projectMembers = projectMembers.filter { available.contains($0.key) }
        rosterCache.dates = rosterCache.dates.filter { available.contains($0.key) }
        rosterCache.signatures = rosterCache.signatures.filter { available.contains($0.key) }
        var failed = false
        for project in store.projects {
            guard !Task.isCancelled, store.userID == account else { return }
            let signature = ([project.string("user_id")] + store.rows("project_collaborators").filter { $0.string("project_id") == project.id }.map { [$0.id, $0.string("user_id"), $0.string("status"), $0.string("role")].joined(separator: ":") }.sorted()).joined(separator: "|")
            if !projects.contains(project.id), rosterCache.signatures[project.id] == signature,
               let date = rosterCache.dates[project.id], Date().timeIntervalSince(date) < 900 { continue }
            do {
                let data = try await store.backend.request("/rest/v1/rpc/taskfold_project_members", method: "POST", body: ["_project_id": .string(project.id)])
                guard !Task.isCancelled, store.userID == account else { return }
                projectMembers[project.id] = try TaskfoldJSONDecoder().decode([Record].self, from: data)
                rosterCache.dates[project.id] = Date(); rosterCache.signatures[project.id] = signature
            } catch { failed = true }
        }
        guard store.userID == account else { return }
        memberLoadError = failed ? "Some names and photos may be out of date. Cached identities are shown; retry when connected." : nil
        persistMemberCache()
    }
}

/// Small account-scoped photo cache; a failed refresh keeps an already downloaded photo available offline.
actor AvatarImages {
    static let shared = AvatarImages()
    private var memory: [String: (data: Data, date: Date)] = [:]
    func data(url: URL, account: String) async -> Data? {
        let key = SHA256.hash(data: Data((account + "|" + url.absoluteString).utf8)).map { String(format: "%02x", $0) }.joined()
        if let cached = memory[key], Date().timeIntervalSince(cached.date) < 86400 { return cached.data }
        let folder = URL.cachesDirectory.appending(path: "Taskfold/Avatars")
        let path = folder.appending(path: key)
        let fallback = try? Data(contentsOf: path)
        let modified = (try? path.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        if let fallback, Date().timeIntervalSince(modified) < 86400 { memory[key] = (fallback, modified); return fallback }
        do {
            var request = URLRequest(url: url); request.timeoutInterval = 15
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let response = response as? HTTPURLResponse, response.statusCode == 200,
                  data.count < 5_000_000, response.mimeType?.hasPrefix("image/") == true, NSImage(data: data) != nil else { return fallback }
            if memory.count >= 128, let oldest = memory.min(by: { $0.value.date < $1.value.date })?.key { memory.removeValue(forKey: oldest) }
            memory[key] = (data, Date())
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? data.write(to: path, options: .atomic)
            return data
        } catch { return fallback }
    }
}

/// The round avatar: the photo scaled to fill and clipped to a circle with a hairline edge, else initials on a tinted
/// circle (also while the photo loads or when it fails), else a person glyph when there is nothing to take initials from.
struct AvatarCircle: View {
    var name: String
    var email: String = ""
    var image: NSImage?
    var size: CGFloat = 30
    @Environment(\.colorScheme) private var scheme
    private static let hues: [Double] = [0.58, 0.08, 0.38, 0.75, 0.95, 0.13]
    var body: some View {
        let initials = ProfileInitials.make(name: name, email: email)
        let hue = Self.hues[ProfileInitials.bucket(for: name.isEmpty ? email : name, count: Self.hues.count)]
        ZStack {
            if let image {
                Image(nsImage: image).resizable().scaledToFill().frame(width: size, height: size).clipped()
            } else {
                Circle().fill(Color(hue: hue, saturation: 0.5, brightness: scheme == .dark ? 0.8 : 0.85).opacity(scheme == .dark ? 0.28 : 0.22))
                if initials.isEmpty { Image(systemName: "person.fill").font(.system(size: size * 0.46)).foregroundStyle(.secondary) }
                else {
                    Text(initials).font(.system(size: size * (initials.count > 1 ? 0.38 : 0.44), weight: .semibold))
                        .foregroundStyle(Color(hue: hue, saturation: 0.65, brightness: scheme == .dark ? 0.95 : 0.42)).minimumScaleFactor(0.6).lineLimit(1)
                }
            }
        }
        .frame(width: size, height: size).clipShape(.circle)
        .overlay(Circle().strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5))
        .animation(.easeOut(duration: 0.15), value: image == nil)
    }
}

/// Debug-only profile fixture (`--preview-profile-name=` and friends) so the sidebar row can be captured and UI-tested without
/// a session or network. The photo is a local file; nil shows initials.
struct ProfilePreview {
    var name: String
    var email: String
    var photo: NSImage?
    var photoURL: String = ""
}

/// One account row: avatar, name, and the email beneath it (omitted when it would repeat the name). Truncates, never wraps.
struct ProfileRow: View {
    var person: Record
    var email: String
    var preloaded: NSImage? = nil
    var size: CGFloat = 30
    var hasIssue = false
    var didLoad: ((Bool) -> Void)? = nil
    var body: some View {
        let name = person.string("display_name")
        HStack(spacing: DS.Space.s + 2) {
            PersonAvatar(person: person, email: email, size: size, preloaded: preloaded, didLoad: didLoad).accessibilityHidden(true)
                .overlay(alignment: .topTrailing) { if hasIssue { SyncIssueDot().offset(x: 3, y: -3) } }
            VStack(alignment: .leading, spacing: 1) {
                Text(name.isEmpty ? email : name).font(.body.weight(.medium)).foregroundStyle(.primary).lineLimit(1).truncationMode(name.contains("@") || name.isEmpty ? .middle : .tail)
                if !email.isEmpty, email != name {
                    Text(email).font(.subheadline).foregroundStyle(DS.Palette.textSecondary).lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: 0)
        }
        .contentShape(.rect)
    }
}

struct PersonAvatar: View {
    @Environment(Store.self) private var store
    let person: Record
    var email: String = ""
    var size: CGFloat = 24
    /// A local image shown without any download (debug fixtures).
    var preloaded: NSImage? = nil
    var didLoad: ((Bool) -> Void)? = nil
    @State private var photo: NSImage?
    private var url: URL? { ProfileAvatar.url(person.string("avatar_url")) }
    private var name: String { person.string("display_name") }
    var body: some View {
        AvatarCircle(name: name, email: email, image: photo ?? preloaded, size: size)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name.isEmpty ? "Profile photo" : "Photo of \(name)")
        .accessibilityValue((photo ?? preloaded) == nil ? "Placeholder" : "Loaded")
        .task(id: store.userID + (url?.absoluteString ?? "")) {
            photo = nil; didLoad?(false)
            guard let url, let data = await AvatarImages.shared.data(url: url, account: store.userID), !Task.isCancelled else { return }
            photo = NSImage(data: data); didLoad?(photo != nil)
        }
    }
}
