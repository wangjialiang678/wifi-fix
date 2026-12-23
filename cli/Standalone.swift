import Foundation
import Darwin
import MachO

// The signed executable is also its own WebKit / network helper. The CLI and
// the app use the same zsh code, with no sidecar files in the download folder.
enum Standalone {
    static func dispatch() -> [String] {
        let arguments = CommandLine.arguments.dropFirst()
        if arguments.first == "--internal-transport" {
            return Array(arguments.dropFirst())
        }
        if arguments.first == "--print-script", arguments.count == 1 {
            let header = #dsohandle.assumingMemoryBound(to: mach_header_64.self)
            var size: UInt = 0
            guard let bytes = getsectiondata(header, "__TEXT", "__wifi_cli", &size),
                  size > 0, fwrite(bytes, 1, Int(size), stdout) == Int(size),
                  fflush(stdout) == 0 else { exit(1) }
            exit(0)
        }

        var count: UInt32 = 0
        _NSGetExecutablePath(nil, &count)
        var path = [CChar](repeating: 0, count: Int(count))
        guard _NSGetExecutablePath(&path, &count) == 0,
              let resolved = realpath(path, nil) else {
            perror("wifi-fix: executable")
            exit(1)
        }

        // exec preserves PID, stdin and signal delivery. Read the bundled code
        // over a pipe, keeping it out of ps and avoiding temporary executables.
        // The user's arguments are passed as positional parameters, never code.
        let bootstrap = #"""
        export PATH=/usr/bin:/bin:/usr/sbin:/sbin
        readonly WIFI_FIX_SELF="$0"
        WIFI_FIX_NO_MAIN=1
        source <("$WIFI_FIX_SELF" --print-script) || exit 1
        (( $+functions[main] && $+functions[load_wifi_snapshot] )) || exit 1
        main "$@"
        """#
        var argv: [UnsafeMutablePointer<CChar>?] = [strdup("zsh"), strdup("-fc"), strdup(bootstrap), resolved]
        argv.append(contentsOf: arguments.map { strdup($0) })
        guard argv.allSatisfy({ $0 != nil }) else { exit(1) }
        argv.append(nil)
        execv("/bin/zsh", &argv)
        perror("wifi-fix: /bin/zsh")
        exit(1)
    }
}
