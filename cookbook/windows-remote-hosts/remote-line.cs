using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;

// remote-line runs an ssh-style client for an agterm for Windows remote.properties line:
//   NAME = "C:\path\remote-line.exe" CLIENT ARGS... --
// agterm appends the remote command after the `--` as separate words: `/bin/sh -c SCRIPT`, a pane's
// `/usr/bin/env ... zmx attach ...`, or `cmd /d /c LINE` for a Windows host. ssh, plink and ssh inside wsl.exe hand
// their trailing arguments to the account's login shell as one line, so remote-line quotes them into one for it.
// A `{tty}` word among the client's arguments becomes -t when stdin is a console (a pane's attach) and is dropped on
// pipes, where plink's -t would force a pty.
public static class RemoteLine {
    [DllImport("kernel32.dll")] static extern IntPtr GetStdHandle(int handle);
    [DllImport("kernel32.dll")] static extern bool GetConsoleMode(IntPtr handle, out uint mode);

    public static int Main(string[] args) {
        int separator = Array.IndexOf(args, "--");
        if (separator < 1) {
            Console.Error.WriteLine("usage: remote-line CLIENT ARGS... -- REMOTE COMMAND...");
            return 2;
        }
        uint mode;
        bool console = GetConsoleMode(GetStdHandle(-10), out mode);
        var client = new List<string>();
        for (int i = 1; i < separator; i++) {
            if (args[i] == "{tty}") { if (console) client.Add("-t"); }
            else client.Add(args[i]);
        }
        var remote = new List<string>(args).GetRange(separator + 1, args.Length - separator - 1);
        if (remote.Count > 0) client.Add(Remote(remote));
        var start = new ProcessStartInfo(args[0], Join(client)) { UseShellExecute = false };
        using (var process = Process.Start(start)) {
            process.WaitForExit();
            return process.ExitCode;
        }
    }

    // Remote is the one line the login shell parses: POSIX quotes, or a cmd line in double quotes, which cmd and
    // PowerShell both take and which agterm's Windows lines never contain.
    static string Remote(List<string> words) {
        if (words.Count == 4 && words[0] == "cmd") return "cmd /d /c \"" + words[3] + "\"";
        var line = new StringBuilder();
        foreach (var word in words) {
            if (line.Length > 0) line.Append(' ');
            if (word.Length > 0 && Regex.IsMatch(word, "^[A-Za-z0-9_@%+=:,./-]+$")) line.Append(word);
            else line.Append('\'').Append(word.Replace("'", "'\\''")).Append('\'');
        }
        return line.ToString();
    }

    // Join quotes each word as CommandLineToArgvW splits it back.
    static string Join(List<string> words) {
        var line = new StringBuilder();
        foreach (var word in words) {
            if (line.Length > 0) line.Append(' ');
            if (word.Length > 0 && word.IndexOfAny(new[] { ' ', '\t', '"' }) < 0) { line.Append(word); continue; }
            line.Append('"');
            int slashes = 0;
            foreach (var c in word) {
                if (c == '\\') { slashes++; continue; }
                line.Append('\\', c == '"' ? slashes * 2 + 1 : slashes).Append(c);
                slashes = 0;
            }
            line.Append('\\', slashes * 2).Append('"');
        }
        return line.ToString();
    }
}
