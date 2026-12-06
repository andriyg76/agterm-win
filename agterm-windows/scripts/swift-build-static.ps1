# swift build -c release with the Swift runtime and vcruntime linked into each exe, so a package ships only msvcp140.dll (and the vcruntime DLLs it imports) beside
# them: the static Swift libraries are built /MD, and lld refuses libcpmt.lib, the static C++ library, beside them.
# usage: scripts\swift-build-static.ps1 [swift build arguments], e.g. --product agtermctl; run in the package's directory
$static = "-c", "release", "--static-swift-stdlib", "-Xlinker", "/NODEFAULTLIB:vcruntime.lib", "-Xlinker", "/DEFAULTLIB:libvcruntime.lib"
# Windows PowerShell stops on a compiler warning written to stderr under Stop; the exit code decides instead
$ErrorActionPreference = "Continue"
swift build @static @args
exit $LASTEXITCODE
