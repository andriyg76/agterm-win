/// WindowsCommandLine quotes and splits arguments the way CommandLineToArgvW reads them.
public enum WindowsCommandLine {
    public static func quoted(_ argument: String) -> String {
        if !argument.isEmpty, !argument.contains(where: { $0 == " " || $0 == "\t" || $0 == "\"" }) { return argument }
        var quoted = "\""
        var backslashes = 0
        for character in argument {
            switch character {
            case "\\":
                backslashes += 1
            case "\"":
                quoted += String(repeating: "\\", count: backslashes * 2 + 1) + "\""
                backslashes = 0
            default:
                quoted += String(repeating: "\\", count: backslashes) + String(character)
                backslashes = 0
            }
        }
        return quoted + String(repeating: "\\", count: backslashes * 2) + "\""
    }

    /// split reads a process's command line as CommandLineToArgvW does: argv[0] ends at the first blank, or at its closing
    /// quote, with no escapes; after it, 2n backslashes before a quote are n and toggle quoting, 2n+1 are n and a literal
    /// quote, and `""` inside quotes is a literal quote.
    public static func split(_ line: String) -> [String] {
        var characters = Substring(line)[...]
        var arguments: [String] = []
        if characters.first == "\"" {
            characters.removeFirst()
            let end = characters.firstIndex(of: "\"") ?? characters.endIndex
            arguments.append(String(characters[..<end]))
            characters = end < characters.endIndex ? characters[characters.index(after: end)...] : characters[end...]
        } else {
            let end = characters.firstIndex { $0 == " " || $0 == "\t" } ?? characters.endIndex
            arguments.append(String(characters[..<end]))
            characters = characters[end...]
        }
        let rest = Array(characters)
        var current = "", started = false, quoted = false, backslashes = 0, index = 0
        while index < rest.count {
            let character = rest[index]
            index += 1
            if character == "\\" {
                backslashes += 1
                started = true
                continue
            }
            if character == "\"" {
                current += String(repeating: "\\", count: backslashes / 2)
                if backslashes % 2 == 1 {
                    current += "\""
                } else if quoted, index < rest.count, rest[index] == "\"" {
                    current += "\""
                    index += 1
                } else {
                    quoted.toggle()
                }
                backslashes = 0
                started = true
                continue
            }
            current += String(repeating: "\\", count: backslashes)
            backslashes = 0
            if (character == " " || character == "\t") && !quoted {
                if started { arguments.append(current) }
                current = ""
                started = false
            } else {
                current.append(character)
                started = true
            }
        }
        current += String(repeating: "\\", count: backslashes)
        if started { arguments.append(current) }
        return arguments
    }
}
