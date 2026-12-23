import AgtermWinKit
import Testing

struct RemoteLoginTests {
    @Test func onlyThisPCsDistributionsAndContainersNeedNoLogin() {
        for program in ["wsl.exe", "wsl", #"C:\Windows\System32\WSL.EXE"#, "docker", #"C:/Program Files/Docker/docker.exe"#, "podman"] {
            #expect(!RemoteLogin.needed(program: program))
        }
        for program in ["ssh", "ssh.exe", "plink", #"C:\tools\plink.exe"#, "cmd", "my-login.cmd", "", nil] {
            #expect(RemoteLogin.needed(program: program))
        }
    }
}
