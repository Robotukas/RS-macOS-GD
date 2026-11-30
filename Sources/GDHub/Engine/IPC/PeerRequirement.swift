import Foundation
import Security

/// The code-signing requirement both ends of the link set on the connection (engine-agent-plan §5.5, macOS 13+
/// `setConnectionCodeSigningRequirement` / `setCodeSigningRequirement`). It is built from the running binary's own signature,
/// not written down: the engine and the app are the same signed program, so a build signed with another team (a dev identity
/// today, a release one later) still gets a requirement it satisfies, and the rename of the bundle id changes nothing here.
///
/// The string asks for Apple's anchor, the team the running binary is signed by (the leaf certificate's OU) and its
/// identifier. A binary that is not signed by a team (a SwiftPM test run, an ad-hoc `bundle.sh` copy) has no requirement:
/// the link is then open to any local process of the same user, so the caller logs that, and the peer policy still keeps the
/// controller to the installed app.
enum PeerRequirement {
    enum Outcome: Equatable {
        case requirement(String)
        /// No requirement can be built; the reason is for the log.
        case skipped(String)
    }

    /// Pure: the requirement for a binary with this signing information (`SecCodeCopySigningInformation`'s dictionary).
    static func outcome(signingInfo: [String: Any]) -> Outcome {
        guard let team = signingInfo[kSecCodeInfoTeamIdentifier as String] as? String, !team.isEmpty else {
            return .skipped("the binary has no team identifier (unsigned or ad hoc)")
        }
        guard let identifier = signingInfo[kSecCodeInfoIdentifier as String] as? String, !identifier.isEmpty else {
            return .skipped("the binary has no signing identifier")
        }
        guard isSafe(team, extra: ""), isSafe(identifier, extra: ".-_") else {
            return .skipped("the team or identifier has characters a requirement string does not take")
        }
        return .requirement(string(teamID: team, identifier: identifier))
    }

    static func string(teamID: String, identifier: String) -> String {
        "anchor apple generic and certificate leaf[subject.OU] = \"\(teamID)\" and identifier \"\(identifier)\""
    }

    /// The requirement for this process, checked against this process: a requirement the running binary does not itself
    /// satisfy would lock the app out of its own engine, so that is skipped (and logged) too.
    static func forSelf() -> Outcome {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return .skipped("SecCodeCopySelf failed") }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else {
            return .skipped("SecCodeCopyStaticCode failed")
        }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else {
            return .skipped("SecCodeCopySigningInformation failed")
        }
        let result = outcome(signingInfo: dict)
        guard case .requirement(let text) = result else { return result }
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement else {
            return .skipped("the requirement string does not parse")
        }
        guard SecCodeCheckValidity(code, [], requirement) == errSecSuccess else {
            return .skipped("this binary does not satisfy its own requirement")
        }
        return result
    }

    /// Letters and digits (and `extra`) only: the team and the identifier go inside quotes of a requirement string.
    private static func isSafe(_ s: String, extra: String) -> Bool {
        s.unicodeScalars.allSatisfy { ($0.value < 128) && (CharacterSet.alphanumerics.contains($0) || extra.unicodeScalars.contains($0)) }
    }
}
