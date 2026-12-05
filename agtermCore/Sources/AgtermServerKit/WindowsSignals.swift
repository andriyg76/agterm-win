#if os(Windows)
// The UCRT defines no SIGHUP or SIGKILL; ProcProcessTable.signal ends the process for any of them.
let SIGHUP: Int32 = 1
let SIGKILL: Int32 = 9
#endif
