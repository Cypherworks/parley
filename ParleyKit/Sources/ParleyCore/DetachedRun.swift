import Foundation

/// Claude Code running on the server apart from any SSH connection, so it keeps working while
/// the phone is away.
///
/// Each run has a folder, `~/.parley/runs/<id>`, holding:
/// - `in`: a named pipe that is Claude Code's stdin. A `sleep` holds it open for writing, so
///   Claude Code doesn't see end-of-file when a connection writing to it drops.
/// - `out`: Claude Code's stdout, kept in full. A connection reads it from where it left off.
///   When Claude Code exits, a last line `{"type":"parley_exit","status":N}` is added.
/// - `pid`: Claude Code's process id, removed when it exits, and `boot`: which start of the
///   server that id belongs to. After a restart the same id can be any other process.
/// - `err` and `run.sh`.
///
/// Everything is plain POSIX sh, so it works on macOS and Linux without tmux or anything else.
public struct DetachedRun: Sendable, Equatable {
    public let id: String

    public init(id: String) {
        self.id = id
    }

    /// A new run with a fresh id.
    public static func new() -> DetachedRun {
        DetachedRun(id: UUID().uuidString.lowercased())
    }

    /// The message type of the line added when Claude Code exits.
    public static let exitType = "parley_exit"

    private var folder: String { #""$HOME"/.parley/runs/"# + id }

    /// Shell functions the commands share. `boot` prints an id for this start of the server
    /// (Linux, then macOS), and `alive FOLDER` says whether that run's Claude Code is running.
    private static let functions = """
        boot() { cat /proc/sys/kernel/random/boot_id 2>/dev/null || /usr/sbin/sysctl -n kern.bootsessionuuid 2>/dev/null; }
        alive() { [ -f "$1/pid" ] && [ "$(cat "$1/boot" 2>/dev/null)" = "$(boot)" ] && kill -0 "$(cat "$1/pid")" 2>/dev/null; }
        """

    /// SSH runs commands in the user's login shell, which may be zsh or fish; these scripts are
    /// written for sh, so hand them to it.
    private static func sh(_ script: String) -> String {
        "exec /bin/sh -c " + ClaudeCommand.quote(script)
    }

    /// Starts Claude Code in the background, prints `started`, and returns at once. Also clears
    /// away earlier runs whose Claude Code has ended.
    public func startCommand(_ claude: ClaudeCommand) -> String {
        // Inside run.sh, $d is the run's folder. Claude Code runs in the background so its pid
        // can be recorded for stopping it; `exec` in its command line keeps that pid Claude's.
        let script = """
            d="$1"
            sleep 2147483647 > "$d/in" &
            holder=$!
            \(claude.backgroundCommand) < "$d/in" > "$d/out" 2> "$d/err" &
            echo $! > "$d/pid"
            wait $!
            status=$?
            rm -f "$d/pid"
            printf '{"type":"\(Self.exitType)","status":%d}\\n' "$status" >> "$d/out"
            kill "$holder" 2>/dev/null
            """
        return Self.sh("""
            \(Self.functions)
            d=\(folder)
            for r in "$HOME"/.parley/runs/*; do
              [ -f "$r/pid" ] || grep -q '"type":"\(Self.exitType)"' "$r/out" 2>/dev/null || continue
              alive "$r" || rm -rf "$r"
            done
            mkdir -p "$d" && rm -f "$d/in" && mkfifo "$d/in" && : > "$d/out" && boot > "$d/boot" || exit 1
            cat > "$d/run.sh" <<'PARLEY_RUN'
            \(script)
            PARLEY_RUN
            nohup sh "$d/run.sh" "$d" > /dev/null 2>&1 < /dev/null &
            echo started
            """)
    }

    /// The word a command printed. A login shell may print lines of its own first.
    public static func reply(in output: String) -> String {
        output.split(whereSeparator: \.isNewline).last.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
    }

    /// Prints `running`, `exited` or `missing`.
    public var statusCommand: String {
        Self.sh("""
        \(Self.functions)
        d=\(folder)
        if [ ! -f "$d/out" ]; then echo missing
        elif alive "$d"; then echo running
        else echo exited; fi
        """)
    }

    /// Streams Claude Code's output from `offset` bytes in, and keeps following it.
    public func followCommand(from offset: Int) -> String {
        Self.sh("exec tail -c +\(offset + 1) -f \(folder)/out")
    }

    /// Prints Claude Code's output from `offset` bytes in, then exits.
    public func readCommand(from offset: Int) -> String {
        Self.sh("exec tail -c +\(offset + 1) \(folder)/out")
    }

    /// Passes this connection's stdin to Claude Code.
    public var inputCommand: String {
        Self.sh("exec cat > \(folder)/in")
    }

    /// The end of Claude Code's stderr, for saying why it stopped.
    public var errorsCommand: String {
        Self.sh("tail -c 2000 \(folder)/err 2>/dev/null")
    }

    /// Stops Claude Code and removes the run's folder, then prints `stopped`. If it's still going
    /// after five seconds, prints `running` and leaves the folder. Prints `missing` if this
    /// server has no such run.
    public var stopCommand: String {
        Self.sh("""
        \(Self.functions)
        d=\(folder)
        [ -d "$d" ] || { echo missing; exit 0; }
        if alive "$d"; then
          pid=$(cat "$d/pid")
          kill "$pid" 2>/dev/null
          tries=0
          while kill -0 "$pid" 2>/dev/null; do
            tries=$((tries + 1))
            if [ "$tries" -gt 50 ]; then echo running; exit 1; fi
            sleep 0.1
          done
        fi
        rm -rf "$d"
        echo stopped
        """)
    }
}
