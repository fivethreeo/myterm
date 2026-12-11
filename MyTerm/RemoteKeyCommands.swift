import Foundation

enum RemoteKeyCommands {
    static var generate: String {
        shell(#"""
        umask 077
        dir=$(mktemp -d "${TMPDIR:-/tmp}/myterm-key.XXXXXXXX") || exit 1
        trap 'rm -f "$dir/key" "$dir/key.pub"; rmdir "$dir"' EXIT
        trap 'exit 1' HUP INT TERM
        ssh-keygen -q -t ed25519 -N '' -C MyTerm -f "$dir/key" </dev/null || exit 1
        private=$(cat "$dir/key") || exit 1
        rm -f "$dir/key" "$dir/key.pub" && rmdir "$dir" || exit 1
        trap - EXIT HUP INT TERM
        printf '%s\n' "$private"
        """#)
    }

    static func authorize(ed25519PublicKey: Data) -> String {
        shell(#"""
        umask 077
        dir=${HOME:?}/.ssh
        file=$dir/authorized_keys
        test ! -L "$dir" && mkdir -p "$dir" && test ! -L "$file" || exit 1
        if test -e "$file"; then
            test -f "$file" && test -r "$file" || exit 1
            awk -v key="$1" '
                /^[[:space:]]*#/ { next }
                { for (i = 1; i < NF; i++) if ($i == "ssh-ed25519" && $(i+1) == key) found = 1 }
                END { exit !found }
            ' "$file"
            case $? in
                0) printf '%s\n' present; exit 0 ;;
                1) ;;
                *) exit 1 ;;
            esac
        fi
        printf '\nssh-ed25519 %s MyTerm\n' "$1" >> "$file" || exit 1
        printf '%s\n' installed
        """#, argument: encodedBlob(ed25519PublicKey))
    }

    static func publicKeyLine(_ ed25519PublicKey: Data) -> String {
        "ssh-ed25519 \(encodedBlob(ed25519PublicKey))"
    }

    private static func encodedBlob(_ ed25519PublicKey: Data) -> String {
        let algorithm = Data("ssh-ed25519".utf8)
        return (Data([0, 0, 0, 11]) + algorithm + Data([0, 0, 0, 32]) + ed25519PublicKey).base64EncodedString()
    }

    private static func shell(_ script: String, argument: String? = nil) -> String {
        let quoted = script.replacingOccurrences(of: "'", with: "'\\''")
        return "/bin/sh -c '\(quoted)' myterm" + (argument.map { " \($0)" } ?? "")
    }
}
