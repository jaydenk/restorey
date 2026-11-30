import Foundation

/// Reads what the folder-listings check needs from `restic cat config`.
public enum RepositoryConfig {
    /// The repository ID in `restic cat config` output (`{"version":2,"id":"<64 hex>","chunker_polynomial":"..."}`, which
    /// restic 0.20.0 prints indented over several lines, `--json` or not),
    /// which names the repository's folder inside restic's cache. Nil unless it is 64 lower-case hex characters, so
    /// nothing odd in the output can become part of a path.
    public static func id(fromCatConfig output: String) -> String? {
        struct Config: Decodable { let id: String? }
        guard let config = try? JSONDecoder().decode(Config.self, from: Data(output.utf8)), let id = config.id,
            id.utf8.count == 64, id.utf8.allSatisfy({ ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) })
        else { return nil }
        return id
    }
}
