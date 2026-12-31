# CI flake record

Every intermittent CI failure investigated so far, with what it looks like in the log, what caused it, the
evidence, and the fix. Search this file for the failing test name or the error text before starting a new
investigation. Most entries come from the investigation in PR #968.

Each entry separates a demonstrated cause from one that is only consistent with the evidence.

## How these were found

- **Raw job logs name the failing test.** Read them with
  `gh api repos/umputun/agterm/actions/jobs/<job-id>/logs --allow-escape-sequences`. Without the flag `gh`
  refuses logs carrying terminal escapes.
- **A probe workflow repeats the suites on CI hardware.** A 3-vCPU `macos-26` runner fails tests that never
  fail on a 20-core Mac, so a local pass proves little. The temporary `flake-probe.yml` ran on every push to
  the branch, with `cancel-in-progress` concurrency and a 75-minute cap per job. Each job copied the setup
  steps, caches and environment of the matching `ci.yml` job, then looped the suite, counting failures and
  continuing past them:
  - teardown: `scripts/build.sh`, then `scripts/test-surface-teardown.py` 8 times with `--evidence` per
    iteration, in 4 shards;
  - core: `scripts/watchdog.sh swift test` 6 times in `agtermCore`, each run's output to its own log, in 4
    shards;
  - hosted: one `xcodebuild build-for-testing`, then `scripts/watchdog.sh xcodebuild test-without-building` 3
    times, in 2 shards.

  Each job printed the failure and summary lines of every run, ended with `failed runs: N of M`, and uploaded
  the full logs and evidence as an artifact, even after a failure.
  Probe run 43089788763 (42f2296f, before the core fixes) had one failure in 24 core runs (the DA double answer),
  none in 6 hosted runs, and one in 32 teardown iterations (`spam-8`). Three of its teardown jobs and two others
  show red only because the artifact upload failed during a GitHub Actions outage. Probe run 43109344255
  (3ec6ebfd, with the fixes) had no failure in 24 core runs, 6 hosted runs or 32 teardown iterations.
- **Local repetition with the suspected component swapped.** For example the DA test ran 24 times against the
  patched zmx and 24 times against the unpatched one.

## Core tests (`swift test` in `agtermCore`)

### `SessionHostServerTests.realHostStartupReplyAndClientlessControl`

- **Symptom.** `Expectation failed: controlMatches`, with
  `DA2 outcome="\u{1B}[?62;22c"` and `phase at emission=client-connected`.
- **Runs.** Job 125552897879 (2026-11-02); probe run 43089788763, job 130763495095 (core shard 2).
- **Cause, demonstrated.** A device-attributes (DA) query the shell wrote was answered twice. While no client has
  sent `Init`, the zmx daemon answers DA queries itself, and it also forwarded the query to an attach client that
  had connected but not yet sent `Init`. The session host's terminal behind that client answered it again. The
  probe script read one reply per phase, so the spare DA1 reply stayed in the tty input and phase 2 read it as
  its DA2 answer. A user can see the same race as stray `62;22c` at a prompt.
- **Evidence.** The CI message matches the mechanism: phase 2 received the DA1 reply. Locally, unpatched zmx
  failed 1 of 24 runs with the same message and patched zmx 0 of 24. The test's phase label only says whether
  `zmx list` counted a connected client when the query was written (`client-connected` in all 24 patched runs, 23
  of 24 unpatched runs, `clientless` in one); it does not show that `Init` was still pending, so it does not prove
  each run reached the race. With a failure rate near 1 in 24, 0 of 24 alone does not separate the two builds. The
  zmx unit test below pins the pre-`Init` relay deterministically, and `setup.sh` runs it before staging zmx.
- **Fix.** `scripts/zmx-patches/0006-single-da-answer.patch`: until a client sends `Init`, the daemon removes
  each DA query it answered from the output it forwards. A query split across two reads is forwarded unanswered,
  as before. Test: `a DA query the daemon answers is not forwarded until a client sent Init` in zmx's
  `loop.zig`.

### `SessionHostServerTests.aFastCommandsOutputReachesThePaneAndNoShellStarts`

Named `paneAttachAfterTheCreatedCommandEndedStartsNoShell` in the runs below, when the command ran before the
pane attached; zmx patch 0013 now holds it until that attach, and the test keeps the pty drain.

- **Symptom.** `the pane's attach to an ended command kept running`; the stall report shows `waitpid` 0 and
  `p_stat` SRUN after about 3 s, an empty `zmx list` and host log.
- **Runs.** 41408692761, 41899293201, 42295772822, 42929932710, 43071053355 (job 130698798091, #965), plus three
  local full-suite runs under load. In the third (master `d3be266d`, 2026-11-11), the pty held zmx's
  `created` line and screen reset but not the payload's message. The stall report's `ps`, taken after the last
  `waitpid` poll and after the report drained the pty, found the attach client exiting (`?Es`) and its child a
  zombie. That snapshot does not show where the 3 s went. It is consistent with the mechanism below and does not
  confirm it independently.
- **Cause, demonstrated.** On exit `zmx attach` restores the terminal with `tcsetattr(TCSAFLUSH)`
  (`main.zig:1678` at `ZMX_REV`). On macOS that call blocks until the pty master reads the queued output. The test
  never read the pane's pty during its 3 s wait, so a client with output still queued could not exit.
- **Evidence.** A standalone reproduction (`zmx attach` to `sleep 0.3; exit 1`) stayed stuck 5.0 s with the
  master unread, 3 runs of 3, and exited 0.013 to 0.028 s after the master was drained. With the master read
  continuously it exited in 0.32 to 0.34 s.
- **Fix.** The test drains the pty on every poll of its wait loop and prints what it read in the stall report.

### `SessionHostServerTests.fastSideEffectingClientIsNotRunAgain` and `lostReplyAfterFastCommandDoesNotRunItsPayloadAgain`

- **Symptom.** `Caught error: ... The file "count" couldn't be opened because there is no such file`, both tests
  in one run.
- **Runs.** One local full-suite `swift test` under load (2026-12-05); both passed in five runs of the suite alone.
- **Cause, demonstrated.** The two tests are the only ones whose fixture runs the host on the real clock, and it
  gave `ensureTimeout` 0.3 s. When `/bin/sh` had not run its `printf` within 0.3 s, `awaitLeader` gave up and the
  0.05 s termination grace killed the child, so the side effect the test asserts never happened.
- **Evidence.** With `ensureTimeout` set to 0.001 s for the real clock, both tests failed with the same message
  every run.
- **Fix.** The real-clock fixture takes a 30 s ceiling; the fake-clock tests keep 0.3 s. A child that exits ends
  the wait, so both tests still finish in about a second.

### `ServerStreamsTests.anAskPastItsDeadlineIsNotOfferedAndAnAnswerPastItEndsIt`

- **Symptom.** `askOutcome(late.id)` is nil (`unknown ask`) where `.cancelled` was expected.
- **Runs.** Jobs 129979777312 and 130065434882 (macOS), 130144100011 (Linux, on a probe branch that logged
  registry activity).
- **Cause, demonstrated.** `AskRegistry.shared` keeps 32 finished results for the whole test process, oldest
  dropped first. Tests in other suites running in parallel retained enough results to evict this test's
  result before it read it.
- **Evidence.** The probe log shows the cancelled ask retained, evicted 4.4 s later after 56 other retains, and
  read 36 ms after that as `unknown ask`. 412485cf removed the largest burst (33 retains from one pick test) but
  23 other retains still fell in the same window.
- **Fix.** `AppStore` takes an `askRegistry` (default `.shared`), sessions retain into the registry their ask
  was opened with, `ServerActions` reads the store's registry, and the test harness gives each server its own.
  The app keeps `.shared`. Test: `aFinishedAskIsRetainedInTheStoresRegistryOnly`.

### `ServerStreamsTests.anExpiredAskIsNeverHandedToAConnectedPresenter`

- **Symptom.** `request == nil` fails: the presenter receives the expired ask as an `.askRequest` with an offer.
- **Runs.** Job 136089544313 (run 44676503256, Linux, PR #1063), in a start-of-run burst where tests took about 32 s.
- **Cause, demonstrated.** The test set the deadline from `Date()` while the harness freezes `streams.now` at
  `jobClock`. `openRemoteAsk` checks expiry on the real clock and refuses the ask, so `ServerActions.openAsk`
  holds it and arms the deadline. A lead report arriving after the open runs `offerPendingInteractions` on the
  frozen clock, which reads the deadline as ahead once the test started more than 1 s after the harness, and
  offers the ask before the 50 ms expiry task runs.
- **Evidence.** A 2 s sleep before the open plus an explicit `onLeadReport` call after it fails at the same
  assertion locally; either alone passes.
- **Fix.** The deadline is `harness.jobClock` minus 1 s, expired on both clocks.

### `ServerStreamsTests.aProgramOpenedOfflineIsOfferedWithATokenThatAClaimMustCarry`

- **Symptom.** The slot owner is nil and the claim is refused (`job not claimable`).
- **Runs.** Job 130225880817.
- **Cause, inferred.** An offered overlay job has a 30 s launch window measured on the real clock
  (`OverlayJobs.launchWindow`); its expiry ends the job, removes the slot and refuses a claim, which matches both
  failed expectations. The test ran in the start-of-run burst when every main-actor suite queues and took 60.9 s
  in all. `presenterGeneration` 1 rules out a lost presenter. Not every caller that can end a job was checked, and
  the run did not record the job's final state, so expiry is consistent with the failure, not shown to cause it.
  The fix removes that exposure either way.
- **Fix.** `ServerActions.init` takes the `OverlayJobs`; the harness freezes its clock at construction and
  exposes that instant as `jobClock`. `offeredPagesAndJobsReadBackTheirWindows` now expects the deadline to equal
  `jobClock` plus the launch window, with no wall-clock bound.

### `ServerStreamsTests.aPageWithdrawnFromAStallingViewerIsOwnedByTheViewerItIsOfferedTo`

- **Symptom.** After `withdrawRemotePage` the waiting presenter never gets `.pageRequest` (`ServerStreamsTests.swift`
  `offered != nil`) and never owns the slot; the test fails after about 200 s on its two 60 s waits.
- **Runs.** Job 135162949010 (run 44406458047, macOS, PR #1051). Not reproduced locally in 20 isolated runs, under
  `LIBDISPATCH_COOPERATIVE_POOL_STRICT=1`, or with the main actor blocked 25 or 95 s around the withdraw.
- **Cause, inferred.** The markdown page was opened with a claim deadline of `Date()` plus
  `AppStore.pageClaimWindow` (30 s), and claims and `ServerStreams.schedulePageClaimExpiry` used `Date()` too;
  only re-offers read `streams.now`. Nobody claims the page in this test, so a start-of-run queue of more
  than 30 s between the open and the withdraw lets the sweep remove it, and the withdraw then returns at its
  first guard with nothing to re-offer. Suite tests with two awaits finished at about 82 s in that run. Blocking
  the main actor cannot reproduce it, because the expiry Task needs the main actor too; the slot's state at the
  withdraw was not logged, so expiry is consistent with the failure, not shown to cause it.
- **Fix.** `ServerStreams` opens, claims and expires a page on its `now()`; the harness sets `streams.now` to
  `jobClock`, as it does for overlay jobs. Both stalling-viewer tests connect the presenter before the stalling
  leader opens its work, and the withdraw test requires an owner before withdrawing. Test:
  `anUnclaimedPagesDeadlineFollowsTheServersClock`, red on the old clocks.

### `ServerLifecycleTests.aShellThatExitsClosesItsSession`

- **Symptom.** `eventually { session == nil }` false after 8 s.
- **Runs.** Job 130060166304.
- **Cause, two candidates.** (a) A `zmx list` cut short under load marked the live session ended for good; this is
  a product bug, fixed in dd3ff080 after that job's base. (b) The real shell exit, the 1 s observer tick and a
  contended main actor did not fit in 8 s. The log cannot tell them apart.
- **Fix.** The wait is 60 s, and `#expect(!session.ended)` makes a repeat of (a) name itself.

### `ServerActionsInfoTests.anInfoLineWithHideAfterExpiresOnTheServer`

- **Symptom.** `(session.info → SessionInfo(source: "soon", ...)) == nil` at line 39, after 49 s on Linux and
  58 s on macOS, in the same run on both.
- **Runs.** Jobs 132567710924 (Unit tests) and 132567710941 (Linux core tests), PR #999's first run of the test.
- **Cause, inferred from CI timing, not reproduced locally.** The main actor was saturated by parallel suites for
  about 50 s: the synchronous `anInfoLineIsSetAndCleared` took 56 s and 66 s, and the failure fired 2 ms before
  `aRefreshedLineReplacesTheEarlierExpiry` passed. The test polled `session.info` against a 30 s wall-clock
  deadline, so it could resume after the stall, find the deadline gone and fail before the 0.05 s expiry task,
  also waiting for the main actor, cleared the line.
- **Fix.** The test awaits the armed expiry task itself (`infoAutoHide[id]?.task.value`) instead of the clock.

### `ServerActionsHeldQuestionsTests.theSweepRunsOnlyWhileAQuestionIsHeld`

- **Symptom.** `await eventually { harness.actions.heldSweep == nil }` failed at line 123 after 96.6 s on macOS. In a
  local run of the full Linux suite the second question opened against a listing 16.4 s old and was refused
  `not presented`, so `heldSweep` stayed nil.
- **Runs.** Job 146494372973 (Unit tests, run 47779352059), PR #1179's first run of the test.
- **Cause.** The main-actor saturation of the entry above. On macOS, inferred from CI timing: the test polled for the
  2 s sweep loop to end against a 30 s wall-clock deadline. On Linux, demonstrated by a diagnostic print: the wait
  also aged the daemon listing past `ServerActions.listingLife`.
- **Fix.** The test awaits each sweep task (`heldSweep.value`) and refreshes the listing before the second question.
  The Mac twin, `ControlServerAskTests.testTheHoldSweepRunsOnlyWhileAQuestionIsHeld`, awaits `heldQuestionSweep`.
  The phone tests' other 30 s polls (`theQuestionHooksSequenceAlertsAPaneNoMacShowsOnce`, `PhonePushTests`'
  `Settled`, `Gate` and in-flight loop) count attempts, as in the next entry.

### `ServerActionsHeldQuestionsTests.theQuestionHooksSequenceAlertsAPaneNoMacShowsOnce`

- **Symptom.** `(sent.count → 1) == (alerts → 0)` at line 226 for the case clients 1, viewed true, after 55.4 s,
  in a local run of the full Linux suite; tests in the same batch also took 55 s.
- **Runs.** None on CI; PR #1179's local Linux parity run.
- **Cause, inferred from timing.** A view report counts for `PresentationHub.viewLife`, 15 s, and the server's hub read
  the wall clock. The push checked the pane after the stalled main actor let the report expire, so it found no viewer.
- **Fix.** The server's hub reads `ServerStreams.now`, which the harness freezes to `jobClock`.

### `RemoteCatalogActionsTests.anUndoIDLeavesByItselfWhenItsGraceEnds`

- **Symptom.** `(actions.undoIDs → ["u1"]).isEmpty → false` at line 180 after 60 s, macOS only.
- **Runs.** Job 132573096708, PR #999.
- **Cause, inferred from CI timing, not reproduced locally.** The same main-actor saturation as the entry above
  outran a 30 s wall-clock poll before the 0.05 s grace task in `noteUndo` removed the id.
- **Fix.** The poll is bounded by 3000 attempts of 10 ms instead of a deadline, so a long stall spends wall time
  but not attempts; `noteUndo` keeps no task handle to await.

### `RemoteCatalogClientTests.aRefusedSubscribeKeepsTheOpenClaimForTheSnapshotAfterTheRetry`

- **Symptom.** `store.session(withID: row.id)?.initialCommand == "attach d1 claim"` at line 358 after 84 s, Windows
  `app (x64)` only, on branches that add core tests (#317, #323).
- **Runs.** Jobs 145016604161 (run 47325820709) and 145018587494 (run 47326413358).
- **Cause, consistent with the evidence, not reproduced as a failure.** The test waited for the reconnect with 50
  `Task.yield`. The reconnect goes through the backoff sleep, the version probe and the new link, which wait for
  worker threads a loaded suite keeps busy, while main-actor yields return at once. When the yields ran out first,
  `links.last` was still the closed first link: the snapshot went there before the retry's probe made the origin a
  Mac, so the row was inserted without its claim. The second link appeared during `deliver`, so the count check passed.
- **Evidence.** In the Windows build container the case took 0.02 s alone and 98 s of a 99 s full `agtermCore` run,
  where it still passed.
- **Fix.** Every reconnect wait in the file polls up to 3000 attempts of 10 ms, and the case requires the second
  link before it delivers to it.
- **Seen again after the fix.** Job 148176868960 (run 48263226953, #528, which changes no core code): the same
  expectation, now at line 365, after 101.8 s of a 116 s run; the same core code passed on 2d37a985. Open: the
  30 s of polling may not cover a suite that stalls the reconnect's worker threads that long.
### `AppStoreProgressTests.aQueuedPercentPublishesWithoutAnotherReport`

- **Symptom.** `(f.store.shownProgress(of: f.session)?.progress.percent → nil) == 60` at line 78 after 124.6 s,
  macOS only; suites in the same run took over 100 s. Nil rather than 42 means the report was gone, not unpublished.
- **Runs.** Job 144909996049, the master push of PR #1164's merge, the test's first macOS CI run.
- **Cause, inferred from CI timing, not reproduced locally.** The test reported through the real clock, and a report
  expires 15 s after it arrives. A main actor stalled past that let the 0.1 s tick run after the deadline, and
  `ProgressBook.tick` expires a report before it publishes a queued percent.
- **Fix.** `AppStore.progressNow` is the clock the progress tick reads; the test freezes it and advances it to
  0.2 s, so the real ticker still fires but the deadline is never reached.

### `SshConnectionPoolTests` cases waiting in `held()` on Linux

- **Symptom.** `Expectation failed: await held()` in `callersArrivingDuringAStartShareIt`,
  `closingDuringACheckStartsNothing`, `aConnectionThatFinishesStartingAfterCloseIsEndedAtOnce` and
  `aPooledStreamOpensOnceItsConnectionAnswersAndKeepsWhatWasSentMeanwhile`, all 29 s after they started.
- **Runs.** Job 131405859872 (run 43281980528).
- **Cause, demonstrated.** `held()` gave the stub runner 5 s of wall-clock time to park. Every Linux run starts with
  a scheduling stall in which trivial `@MainActor` tests report 22 to 33 s, passing runs included, so the deadline
  could expire before the stub runner parked.
- **Evidence.** Reproduced in `swift:6.3.2-noble` pinned to 4 CPUs (aarch64, CI is x86_64), unprivileged, full
  suite with zmx. A trivial `ControlEventRingTests` case was reported started at +1.7 s, entered its body at
  +20.5 s and ran in microseconds. A nonisolated probe reached the main actor in 0.7 s, but its continuation
  after `MainActor.run` resumed 14.2 s later. Inside the stall a main-actor 5 ms `Task.sleep` woke after 16.7 s
  and a `Task.yield` after 5.5 s; afterwards both took milliseconds. The CPUs were saturated until about 14 s.
  A backtrace at 12 s showed concurrency worker threads held by synchronous test waits: six in
  `HudHelperTests.Run.waitForExit` (`Thread.sleep`) and one in `OverlayRunJobTests.FakeOrigin.frames`
  (`DispatchSemaphore.wait`). Skipping those two suites shortened the stall without removing it; one run per
  configuration was too noisy to size their share. The stall's full cause is not established: neither the worker
  count nor the number of queued tasks was measured.
- **Fix.** `held()` gives up after 1000 `Task.yield` retries instead of a deadline, so a stall slows it but cannot
  expire it. The startup stall itself remains.
- **Pool waits removed.** `HudHelperTests` and `OverlayRunJobTests` now wait with `Task.sleep` instead of parking
  worker threads. Three full runs each, same container, 4 pinned CPUs: trivial `ControlEventRingTests` cases
  reported 17.0, 14.5 and 15.6 s before and 13.1, 14.7 and 13.7 s after; the suite took 44.2, 43.8 and 44.3 s
  before and 41.7, 41.1 and 44.0 s after. About 2 s of the stall, within the noise of three runs; the rest has
  another cause.

### `ServerStreamsTests.twoViewsAreServedAtOnceAndBridgeRequestsRunOnTheServer`

- **Symptom.** `no bridge replies: nil, Optional(...reply...)`: the first view's `session.rename` got no reply while
  the second view's answered.
- **Runs.** Job 131486876585 (run 43305271745), where every test in the process finished at about 62 s.
- **Cause, demonstrated.** `LogClient` read each frame with a 10 s `SO_RCVTIMEO`, and a bridge reply needs a main
  actor hop that thousands of parallel tests share on the runner. Holding the main actor 11 s during the rename
  reproduces the message locally.
- **Fix.** `LogClient` waits 60 s, as `Viewer` and `eventually` do; the same 11 s hold then passes.

### `ServerStreamsTests.aSessionClosedForGoodEndsItsViewersWithEndedThenEndOfStream`

- **Symptom.** `snapshot != nil` fails inside `connect`, then `ended == .ended`, and `missed` is
  `undecodable frame` where `end of stream` was expected: the viewer read a whole line that
  `PresentationCodec.decode` rejected while waiting for the snapshot. No wait timed out; the test took 14 s.
- **Runs.** Job 156981666905 (run 50860709862, Linux, PR #1319); the rerun of the same head passed, and so did
  the same patch on two earlier bases.
- **Cause unresolved.** `ControlStreamOwner` writes each line whole from one thread and shuts the stream on a
  failed or timed-out write, so the server cannot interleave its own lines. The three `control stream:` log
  lines in that job come from `ControlStreamFramingTests`, not this stream. The viewer discarded the bad line.
- **Change.** `Viewer.readFrames` records the decode error, the line's length and first 160 bytes, how many
  frames decoded before it and whether `hello` was among them, and `connect` prints `missed` when the
  snapshot never arrives, so a recurrence names the line.

### `ServerControlSocketTests`: every case reads its reply one step late

- **Symptom.** All four cases fail together: `reply.contains(...)` sees `""` and the next read gets that reply
  (`echo == "echo:frame"` fails with the ok line), at the same instant 68 to 80 s into the run.
- **Runs.** Jobs 133141445740 and 133146669623 (run 43820229578, PR #1016), on both attempts.
- **Cause, demonstrated.** `ServerControlSocket.runBlocking` answered through a `Task` at the default priority,
  and the pool runs same-priority jobs in arrival order. With coverage on, CI runs every test target in one
  process, so the reply queued behind the startup backlog of test bodies on 3 threads and outlived the client's
  60 s read. A probe queuing 3000 2 ms jobs got its reply when the last finished, 6.0 s under a one-thread pool
  (`LIBDISPATCH_COOPERATIVE_POOL_STRICT=1`), and in 0.00 s with the jobs at background priority or the reply at
  `.high`. Passing runs of other PRs had the socket suite end 49 to 73 s in, so the margin predates the PR.
- **Fix.** `runBlocking` starts its task at `.high`, in agterm-server and in the app's `ControlServer`, each
  pinned by a test that sends a request behind 600 queued same-priority jobs. `ControlAcceptLoopTests` also
  parked `loop.next()` on the pool through `Task.detached`, which deadlocked the one-thread run; it runs on a
  plain thread now.

### `ServerActionsRestartTests`: restarts answer "could not be verified in time"

- **Symptom.** Six restart cases that wait for the new shell fail together on the macOS and Linux core jobs:
  `reply.result?.restart` is nil and the error says the replacement could not be verified in time. Each ran 29
  to 64 s against the fixture's 5 s reply window.
- **Runs.** Jobs 135529448616 and 135529448536 (run 44515214921, PR #1057), on the first push.
- **Cause, inferred from timing.** Suites with nothing to wait on took 51 to 57 s in the same run, the start-of-run
  burst in the entries above. The reply window (5 s) and the follow window (10 s) count from the launch, and the
  watch that confirms the shell is a main-actor task, so a stall between the launch and its first lookup can
  outlast either. Blocking the main actor 6 s there gives the same error locally with those windows and passes with the
  fix. No actor-hop timestamps were recorded on CI.
- **Fix.** The harness waits are ceilings, 120 s for the reply and 180 s for the follow, and the restart tests'
  `eventually` waits 120 s. Every case that expects a timeout or a window end sets its own short windows. The
  parked-session case takes a 600 s undo grace, so the 3 s default cannot finalize it mid-burst.

### `ServerActionsRestartTests`: a stopped job is killed instead of resumed

- **Symptom.** `aJobLeftStoppedByTheHangupIsResumedSoTheRestartNeedsNoKill` fails on the Linux core job: the reply
  says the old program is still running, and the signals are `[SIGHUP, SIGKILL]` where `[SIGHUP, SIGCONT]` was
  expected. The test ran 43 s.
- **Runs.** Job 144148140599 (run 47076219703, PR #1160), on the first push.
- **Cause, inferred from timing.** The resume pass runs on a global utility queue, and the harness gives the
  restart's program wait 200 ms before it escalates to SIGKILL. The recorded signals show the escalation came
  before SIGCONT; the queue delay itself was not measured. Delaying the pass 1 s gives the same failure locally.
- **Fix.** The test sets its own 120 s program wait and lets the fake's SIGCONT and SIGKILL end the job, so a
  missing resume still fails at that ceiling. The other resume waits added with it are 120 s ceilings on the server
  and 60 s in the hosted Perl test.

### Linux core tests: apt cannot reach the Ubuntu archive

- **Symptom.** The `Install jq, zsh, fish and tcsh` step exits 100 after `Could not connect to archive.ubuntu.com:80
  ... connection timed out` and `E: Unable to locate package jq`, before any test runs.
- **Runs.** Job 135549398259 and its rerun 135557548754 (run 44521018331, PR #1057).
- **Cause, demonstrated.** The archive was down: `archive.ubuntu.com` timed out from a Mac outside GitHub's network
  at the same time, and answered again about 25 minutes after the first failure.
- **Fix.** None in the repository. Rerun the failed job once the archive answers.
- **Variant, a mirror mid-sync.** Job 139842358038 (run 45800532014, PR #1113): `security.ubuntu.com` served a
  `noble-security/main` `Packages.gz` whose size did not match its Release file, apt printed
  `File has unexpected size ... Mirror sync in progress?` and the step exited 100. Rerun 139844200541 passed.
- **Variant, a superseded package.** Job 153762797785 (run 49894122460, PR #1257): `security.ubuntu.com` answered
  `404 Not Found` for the `python3.12` 3.12.3-1ubuntu0.19 debs the fresh index named, and the step exited 100.
  Rerun 153764071283 passed.

### Linux test process killed by SIGPIPE

- **Symptom.** The Linux core tests job ends with signal 13 about 6 s after `swift test` starts, before any test
  reports a result.
- **Runs.** Job 130311162034 (run 42955991894).
- **Cause, unresolved.** The writer was not identified. Shipped code writes sockets without raising SIGPIPE; the
  unguarded writes were in test stubs. `StubServer` wrote its reply even after the client hung up.
- **Fix.** `StubServer` and `ScriptedStubServer` write through `UnixSocket.write` (`MSG_NOSIGNAL` on Linux), and
  `StubServer` sends no reply to a request cut off before its newline. If it recurs, a SIGPIPE handler that
  prints a backtrace names the writer.

### Linux watchdog hang in `OverlayRunJobTests.aCancelFromTheAppEndsTheProgramCanceled`

- **Symptom.** `scripts/watchdog.sh` kills the Linux core tests after 600 s.
- **Runs.** Job 129507459681 (run 42718862438, before #949 merged).
- **Cause, demonstrated.** The overlay job helper waited for its program's process group with `kill(-pid, 0)`. A
  zombie of that group under the container's PID 1 (`tail -f /dev/null`, which never reaps) kept the call
  succeeding forever.
- **Fix.** Already on master in #949 (b8a96b1b): `OverlayRunJob.onlyZombies` treats a group of zombies as ended.

### Hang in `HudHelperTests.exitsWhenTheOwningProcessIsGone`

- **Symptom.** `swift test` stops printing after the Swift Testing summary; the test helper sits at 0% CPU in
  `-[NSConcreteTask waitUntilExit]`, in `mach_msg`, and the owner `sh` it waits on is already reaped.
- **Runs.** A local full run on 2026-11-17; not yet seen on CI, where the watchdog would kill it at 600 s.
- **Cause, demonstrated.** The test launched the owner, crossed an `await`, then called `waitUntilExit`, which
  waits on the current thread's run loop. A task can resume on another cooperative thread, and that run loop
  never hears of the exit. A probe hung within 650 hopped runs; launching and waiting on one thread ran 2400 times
  without a hang.
- **Fix.** The test polls `isRunning` with `Task.sleep`; `Process` reaps on its own queue, so
  `kill -0` sees the owner gone. 2400 hopped probe runs passed. Every other `waitUntilExit` in the tests runs and
  waits on one thread with no `await` between.

### `HudHelperTests` "hud.sh ignored SIGTERM" on Linux

- **Symptom.** `keepsPaintingWhenTheOwnerFieldIsNotAPid(owner: "")` recorded `hud.sh ignored SIGTERM` from
  `Run.stop()`, whose process listing showed the helper as a zombie (`Z`, `[sh] <defunct>`).
- **Runs.** Job 133868067831 (run 44032643699, master `d79b72a0`); the identical tree passed on its PR.
- **Cause, inferred.** `stop()` gave the helper 2 s of wall-clock time to be reaped. The run had the Linux startup
  stall from the `SshConnectionPoolTests` entry: 6396 of 6464 passing tests reported over 20 s. The zombie shows
  the helper had exited by the time of the listing, not that it exited within the 2 s.
- **Fix.** Every wait in `HudHelperTests` counts 20 ms `Task.sleep` polls instead of a deadline, so a stall slows a
  wait without expiring it, as `held()` does.

### `AppDelegateCaptureTests.testExitCaptureReadsALiveListingSlowerThanAHundredMilliseconds`

- **Symptom.** `XCTAssertEqual failed: ("0") is not equal to ("1")` at 0.408 s: the 120 ms stub listing
  missed `ZmxClient.captureInvocationTimeout` (0.4 s) and no command was captured.
- **Runs.** One local `make test-app` on 2026-11-17, load average about 21 at the time.
- **Cause, not established.** Ten isolated runs passed in 0.19-0.28 s, and ten more passed under 20 busy-loop
  processes (load average 113), so CPU contention alone did not reproduce it.
- **Fix.** The test went with the listing: the quit capture no longer runs `zmx list` (#1042).

### macOS watchdog hang with no test started

- **Symptom.** The watchdog fires while the log's last line is a compile step.
- **Runs.** Job 126194053249 (run 41715375849).
- **Cause, demonstrated.** The watchdog wrapped the compile too, which used up its 600 s.
- **Fix.** Already on master in 01993f65: CI builds the tests in a step of its own before the watched
  `swift test --enable-code-coverage`, which reuses that build.

### Unit tests log ends without naming a failing test

- **Symptom.** A red `Unit tests` job whose log, read through `gh run view --log` or `--log-failed`, stops
  mid-run with no failure line and no summary.
- **Cause, demonstrated.** Two parameterized ask cases printed a 65 KB argument line, and `gh run view` stops at
  it: for job 129484718181 it returns 16334 lines and no `✘`, while the raw job log
  (`gh api repos/umputun/agterm/actions/jobs/<id>/logs --allow-escape-sequences`) has 24189 lines with the
  failures and the summary. Read the raw job log first.
- **Fix.** Already on master in 4ebd6e52 (#966), which shortened those lines.

### `PasteCommandsTests.theInstalledCommandStagesUnderTheXDGCacheFolderAndPrintsTheReply` on Linux

- **Symptom.** `Expectation failed: (reply.paths → nil).first → nil` at the `#require` on the reply's paths, with
  no other issue: the spawned `agtermctl paste receive` exited inside the 30 s bound and printed an error reply.
- **Runs.** Job 148073892048 (run 48236808799, aeac7e6b on master), 1 of 30 consecutive master runs.
- **Cause, not found.** The test discarded the reply's error text. In CI's `swift:6.3.2-noble` image, as an
  unprivileged user with CI's packages, the suite alone passed 20 of 20 runs and the whole package 15 of 15.
  Source inspection found no Linux test that changes the umask, rlimits, working directory or environment of
  the test process, or that touches the fixture.
- **Change.** The test writes the child's stdout and stderr to fixture files. When a decoded reply has no
  staged path, the assertion reports the exit status, the reply's error and stderr.

### Pre-merge runs of the `linux-remote-server` branch (#949)

- **Runs.** Jobs 129484718181, 129507459737, 129526370375 and 129569809198 (runs 42712267063, 42718862438,
  42724427691, 42737362694), four pushes within three hours on 2026-11-09, all in `AgtermServerTests`, the
  module that PR added.
- **`ServerStreamsTests` page and presenter tests** (the last three jobs). 27 to 46 issues per run, across
  `everyPageKindOpensInEveryLinkMode`, `aPageClosedOnThePresenterAfterItsChannelEndedIsEnded` and their
  neighbours, with `page not claimable` and `end of stream`; the runs took 111 to 116 s.
  Cause unresolved. [Inference] A page claim expiring on the real clock (`AppStore.pageClaimWindow`,
  enforced by `ServerStreams.schedulePageClaimExpiry`) would produce these messages, and so would a defect the
  branch fixed before the merge. That real-clock gap is closed: the harness's frozen clock now covers page
  claims (see `aPageWithdrawnFromAStallingViewerIsOwnedByTheViewerItIsOfferedTo` above).
  Both before #1051 and during runner stalls, run 43831232607 (#1016) failed `everyPageKindOpensInEveryLinkMode`
  (`.overlay50`, `.overlay`, `.browser`: close answered `no overlay` after the page request arrived) and
  `textCommandsReachThePresenterAndAnswerWithItsResult` (the text node gone, the viewer received no page command),
  and run 43866829158 (#1021) failed `everyPageKindOpensInEveryLinkMode` (`.overlay75`, `no overlay`),
  `aClickReplacesAHiddenClickedPageOnlyOnceTheNewFileChecksOut` (slot job nil) and
  `aHeldMarkdownPageOffersItsGrantOnlyToAPresenterThatFollowsLinks` (`page not claimable`) after 117.8 s.
  [Inference] An unclaimed page expiring on the real clock fits both; the page offer time was not measured.
- **`ServerLifecycleTests.aFishPaneLoadsTheShellIntegration`** (job 129484718181), at
  `ServerLifecycleTests.swift:191`: after 15 s the screen ends at the typed command with no output and no new
  prompt, so fish had not finished the command. One occurrence; cause unresolved. The test is unchanged since
  #949. Start here if it recurs.
- **Linux job 130225880873** (run 42929932710, branch `subagent-status-owner`) failed to compile
  `ClaudeStatusHookTests.swift` (`posix_openpt` not in scope). The branch fixed it before #959 merged; its final
  run 42940587374 passed the Linux job.

## App-hosted tests (`agtermTests`)

### `TextPageRenderingTests.testANearCapFileRendersInBoundedTime`

- **Symptom.** `XCTAssertLessThan failed: ("11.543139667 seconds") is not less than ("10.0 seconds") - big.diff`.
  Locally: `("41.428951125000005 seconds") is not less than ("30.0 seconds") - colored.log`.
- **Runs.** 42883406544; one of three initial local full `make test-app` runs, 2026-11-17.
- **Cause, unresolved at stage level.** The timer covers writing and opening the file, escaping, WebContent
  startup, rendering and polling. Three traced local full runs did not reproduce the stall: colored.log matched in
  1.66-1.79 s, and its script took under 0.5 s from reading the source to ready (ANSI parse about 70 ms, the DOM for
  399456 runs built in about 270 ms). The JavaScript call that returned the expected length took about 1.4 s.
  `waitForScript` checks its deadline after a nonmatching evaluation returns; the separate elapsed-time assertion
  catches a match that arrives after 30 s.
- **Fix.** The per-file bound and the page wait are 30 s, a coarse end-to-end ceiling for a pathological slowdown
  rather than a latency target.

### `ControlServerRemotePageTests.testATextActionOnAPageThatIsNotTextAnswersTheLocalRefusalAndAdvancesNoSequence`

- **Symptom.** `XCTAssertEqual failed: ("5") is not equal to ("1")` on the state frame count.
- **Runs.** 43224720127 (PR #978); 43230065480 failed the first fix, `the page load fails not reached within 10.0s`.
- **Cause, demonstrated.** The page was a URL on the restricted port 9. Its own load reports (loading, loading,
  failed `Not allowed to use restricted network port`, all at sequence 5) arrived after the baseline count;
  reproduced locally with the frames printed. The refused text actions sent none. Waiting for the failed load
  did not hold on the runner, where that load never reported `failed` within 10 s.
- **Fix.** The test shows an HTML file page through the fixture's channel, which needs no network, and waits for
  a report with the hide's sequence and `loaded` before it takes the baseline.

### `ControlServerRemotePageTests.testTextCommandsOnAReplicaAnswerAsLocallyAndReachTheOrigin`

- **Symptom.** `XCTAssertEqual failed: ("nil") is not equal to ("Optional("1 of 1")")`, then `the origin is told`
  times out.
- **Runs.** Local only, once in about 70 class runs.
- **Cause, demonstrated.** `text.js` posted a diff page's first changes report, and a seeded search's first
  report, before `ready`. A caller waiting for `textChanges` could step between the two messages while
  `TextPageBridge` still held its document pending, which answers `page not loaded`. A script polling `tree`
  for `text.changes` had the same window.
- **Fix.** The page holds the counts it reports during setup and sends them after `ready`.
  `TextPageRenderingTests` pins the message order for a diff with changes, one without, and a seeded search.

### `ControlServerPasteTransferTests.testARunnerFailureInsertsNothingAndSaysWhy` and `testAPaneCoveredDuringTheCopyInsertsNothing`

- **Symptom.** `XCTAssertEqual failed: ("Optional("Last login: Mon Nov 23 17:22:29 on ttys001")") is not equal to
  ("Optional("")")`.
- **Runs.** 45225768061 (PR #1097, job 137871811443), the first test; 49252321075 (master), the second, which also failed in a local `make test-app` on agterm-win windows-port (#573).
- **Cause, demonstrated.** The pane runs `/bin/cat` through `login`, which prints `Last login` on a runner with
  no `~/.hushlogin`. The test took its screen baseline before that line arrived and compared it after the paste.
  Reproduced locally with a pane command that prints a line late while the stub runner holds the copy.
- **Fix.** The baseline waits until `cat` prints a marker back, which it can only do after `login` wrote its
  banner and exec'd it.

### `CustomCommandRunnerTests.testRepeatingSequenceTailRepeatsUntilEscOrTimeout`

- **Symptom.** `XCTAssertFalse failed - the window times out after release`, then
  `XCTAssertEqual failed: ("true") is not equal to ("false")` on `sidebarVisible`.
- **Runs.** Local only, one full `make test-app` on 2026-11-27 at load average 22; the test took 1.33 s against
  0.77 s alone, and passed alone and in its class.
- **Cause, demonstrated.** The test spun the run loop 0.7 s for the 0.5 s repeat timer, so a main thread held
  more than 200 ms left the window open. RunningBoard kept the host at `timer:Tier0`, so App Nap was not it.
  A main-queue block sleeping 0.7 s from 0.1 s after the release failed the old wait every time.
- **Fix.** The release asserts the timer's `fireDate` lies 0.5 s after a window bracketing the keyUp, then the test
  waits up to 5 s for `leaderTimer` to clear. The other fixed waits on the leader and repeat timers in that file
  take the same form.

### `HtmlOverlayFileDropTests.testAReplyAnsweredLaterResolvesWithoutUserActivation`

- **Symptom.** `XCTAssertEqual failed: ("Optional("")") is not equal to ("Optional("W")")` at the title check
  while the reply is held.
- **Runs.** Local only, one full `make test-app` on 2026-12-02; alone it failed on run 23 of 40.
- **Cause, demonstrated.** The probe declares `<title>W</title>` just before the inline script that sends the
  request, and the request can reach the held dispatcher before WebKit publishes the page title.
- **Fix.** The test waits for `W` before releasing the reply; it then passed 80 of 80 alone.

### `HtmlOverlayFileDropTests.testAPageShownForAnotherMacCopiesThroughItsOrigin`

- **Symptom.** `XCTAssertTrue failed` on `performDragOperation`, then `delivered not reached within 10.0s` and
  `XCTAssertEqual failed: ("[]") is not equal to ("[true]")`.
- **Runs.** CI run 51331512061 (PR #1343) on 2026-12-23; its author also reproduced it locally on master.
- **Cause, demonstrated.** A page from another host refuses drops until its first load finishes (9da17127), but the
  test waited only for the page's file listener, which arms at `DOMContentLoaded`, before the load finishes.
  A page whose image arrived 1 s late failed the old wait and passed the new one.
- **Fix.** The test waits for the listener and for `awaitsFirstContent` to clear (#1357); it then passed 100 of 100
  alone.

### `PickFocusGuardTests.testSearchClosePreservesLiveSidebarRenameAfterPendingTimeout`

- **Symptom.** `XCTAssertFalse failed` on `renamePending` right after the rename starts.
- **Runs.** Local only, one full `make test-app` on 2026-12-03; it passed alone.
- **Cause, demonstrated.** The test spun the run loop 0.7 s for the 0.6 s rename-pending timer, so a main thread held
  more than 100 ms left the flag set. A main-queue block sleeping 0.3 s from 0.5 s after the rename failed the old
  wait.
- **Fix.** The test waits up to 5 s for `renamePending` to clear; with the same block it passed.

### `OpenCodeEnvironmentProbeTests.testTimeoutBoundsInteractiveShellStartup`

- **Symptom.** `XCTAssertLessThan failed: ("4.208599925041199") is not less than ("2.0")`.
- **Runs.** Local only, one full `make test-app` on 2026-12-03; the rerun passed, and the probe stages took under
  0.4 s in 65 timed runs: 30 alone, 30 under load and 5 after the WebKit classes that precede it.
- **Cause, demonstrated in part.** The test read `Date()` on the main actor around the probe, so any main-thread
  pause counted against the probe's bound. The failing run's log has no main-thread line for about 4 s, then a burst
  of `Could not signal service com.apple.WebKit.WebContent` lines; that a pause there caused the 4.2 s is an
  inference, and what paused the hosted app is unknown.
- **Fix.** The three probe timeout tests (both in this class and `ClaudeVersionProbeTests.testTimeoutKillsAHungCommand`)
  measure inside a detached task with `ContinuousClock`, keeping the 2 s bound.

### `NativeTextPageTests.testPagingATableHidesNoRowUnderItsHeader`

- **Symptom.** `XCTAssertEqual failed: ("98") is not equal to ("102")` on the last line, the top line after the
  table switches to raw text.
- **Runs.** Job 158922960426 (2026-12-23, PR #1375); probe run 51458822668, 1 of 60 repeats of the test alone and
  1 of 3 full hosted runs, both with the same numbers.
- **Cause, demonstrated.** The test scrolled to `rowTop(40)` before AppKit had laid row 40 out, and AppKit only
  estimates the position of such a row. In both probe failures 17 characters were laid out and the row read 206;
  in every passing run 1,173 were, and it read 812. The page then sat on estimated positions, so `topLine`
  changed as they were corrected. The app settles a row before it reads its position, so it does not do this.
- **Evidence.** Discarding the layout just before the read reproduces it on a developer Mac: the row reads 206
  and the test fails with 103 against 106. With the fix it passes in the same state.
- **Fix.** The test calls `settle(40)` before reading the row, as the app does.

### `WindowAccessorTests`: the two quit drain tests fail together

- **Symptom.** `XCTAssertEqual failed: ("1") is not equal to ("0")` in
  `testAQuitDrainsRetiredSurfacesWhenItsLastWindowCloses`, then `("0") is not equal to ("1")` in
  `testAWindowClosedBeforeQuitLeavesTheDrainToTermination`, after `quit left 1 retired surfaces whose threads had
  not exited`.
- **Runs.** 51211159998, attempt 1 (2026-12-23, PR #1327, issue #1344), the only one in 46 hosted runs checked.
- **Cause, demonstrated in part.** One surface outlived the 1 s quit drain, and the second test counted it in its
  baseline. Holding the first test's child stopped for 1.5 s reproduces both failures. Why the surface was late is
  not known: the run's log archive shows its `login` gone 1 s before the drain gave up, so a slow child is ruled
  out. The renderer waiting for a frame the runner's virtual GPU had not finished is an inference.
- **Fix.** Each test checks its own surface instead of the shared count. One still retired after the drain must
  have used the whole budget, and a second drain bounded at 30 s has to free it.

### Earlier hosted failures, already fixed on master

- `HtmlOverlayViewTests` line 48 read the page title before it arrived; fixed in #949.
- `testTheBarFitsANarrowPageFollowingAndPaused` overflowed when the runner showed a scroll bar; fixed in b7884db7.
- `testAWrappedFollowingLogStaysAtItsEndWhenItNarrows` waited for a width a 17 px runner scroll bar never allows;
  fixed in the #934 squash.
- `testTheFileButtonLeavesTheSearchControlsOnANarrowPage` waited for `clientWidth` 1200 and read 1183 under the same
  scroll bar; it waits for `window.innerWidth` since #997.

A WebContent crash appears in passing hosted runs as well as failing ones and was not linked to any failure
above. That it follows the drag and paste tests releasing their named pasteboards is an inference.

## Release build job: surface teardown smoke

### `spam-8` stalls on `session new` (case retired)

- **Symptom.** `scripts/test-surface-teardown.py`, eight title producers: one `agtermctl session new`, `tree` or
  `session close` gets no reply, usually with two to seven producers running.
- **Runs.** 40747601941, 41121304109, 41408692761, 41424943333, 41481808137, 41525711638, 41899293201,
  41719380918, 41905113022, 42292892846, 42302198754, 42471836035, 42663853160, 42750078737, 42763210167,
  42906633733, 42881904041, 42883406544, 43075160902; probe run 43089788763 (teardown shard 3).
- **Cause, unresolved.** Every capture shows the runner saturated: the app at 170 to 183% CPU and the producers
  near 100% on 3 vCPUs. In the probe, the third `session new` (two producers running) took 3 to 18 s in 7 of 8
  runs; in the other it got no answer within 125 s, after the second took 16.7 s, at `vm.loadavg` 218 with even
  `ps` timing out after 10 s. At that capture `ps` showed the app's main thread at 0.2% CPU, which does not show
  where the earlier seconds went; which code consumed them is not established.
  Stack captures (`sample`, `spindump`) failed or came back unsymbolicated in every run.
- **Ruled out.** libghostty's read thread releases the terminal lock before its blocking app-mailbox push, so the
  stall is not that deadlock. `TitleAdmission` already drops a title identical to one still queued.
- **Fix: none; the case is retired.** The script runs one busy producer and eight idle surfaces and fails only on
  a call unanswered for 60 s. The other two cases stayed under 0.61 s in every probe run. The two teardown defects
  spam-8 guarded, the original deadlock on a full app mailbox and the quadratic drain of the deferred backlog
  fixed in #844, stay covered by the teardown patch's Zig tests. `setup.sh` now runs them after every libghostty
  build and before staging (85 tests), among them a producer blocked on the full app mailbox and teardown while
  another surface keeps producing; that last test now waits until its producer has filled the mailbox. Those
  tests do not cover what failed here: most stalls hit `session new` or `tree` before any close.
  The stall stays open in `docs/backlog/control-calls-stall-under-title-flood-on-ci.md`.

## Windows app job: integration cases

### `pick-ask` answers `cancelled` on arm64

- **Symptom.** `FAIL pick-ask: Enter on three gave {"result":"cancelled"}`, one failure among 46 cases on the
  `app (arm64)` runner.
- **Cause.** Not found. It is consistent with the Enter reaching the picker after it lost focus, but that is
  not demonstrated.
- **Evidence.** Run 46165957171 (PR #163, which does not touch pickers) failed it once; the rerun of the same
  commit passed, x64 passed, and three local runs on an x64 desktop passed.
- **Fix.** None yet. Rerun the job; record a repeat here with its run id.

### `sidebar-resize`: the drag from the 160 pt minimum does not move the divider

- **Symptom.** `FAIL sidebar-resize: real drag from 160 pt to 300 pt left sidebar width 160 pt; expected 300 pt`, on
  `app (x64)`; the case's first three drags passed.
- **Cause.** Not found. It is consistent with the press missing the divider's hit-test zone right after the clamp,
  but that is not demonstrated.
- **Evidence.** Run 46393220043 (PR #185, `fa6bfa9b`) failed it once; `app (arm64)` passed the same commit and
  `windows-port` passes it. Run 46747614561 (PR #240, `362c0ceb`) repeated it, again on `app (x64)` alone.
- **Fix.** Worked around, cause still unknown (#208): the case now drags to the minimum last, so no grab starts
  from the clamped width, and the restart check expects the clamped 160 pt. A repeat on another drag reopens this.

### `wsl-phone-held` (Windows gate): "a question on a pane nobody shows was never held"

- **Symptom.** `wsl-server-gate.ps1` fails after the full gate, then passes alone (PR #674, windows-port `adcf28f1`).
- **Cause, reproduced on the gate VM.** The gate's distribution keeps every session earlier cases left on its server,
  this case's own included. Once the case detaches its session the server window shows one of those, so agterm-win is a
  viewer in use, and the server rightly holds nothing; every ask answered `not presented` while the case's pane had
  `clients=0`. A loop of the gate script on one distribution failed on its second run.
- **Fix.** The case closes the server's sessions before it starts; 8 of 8 runs passed on the distribution that failed.

### `HostSessionsTests.anAnswerTravelsOnStandardInputAndItsCommandNamesOnlyThePane`: "Unexpected end of file"

- **Symptom.** `Caught error: .dataCorrupted(... "The given data was not valid JSON." ... "Unexpected end of file")` at
  the line decoding `server.seen.stdin`.
- **Runs.** A local `make test-ios`, 2026-12-17; not yet seen on CI.
- **Cause, from the code.** The test's `TestSSHServer` answered with `.exit`, which writes its reply and closes the
  channel at once, so the client's answer on stdin could still be in flight when the server recorded nothing more.
- **Fix.** The test answers with `.exitAfterInput`, which replies only after the client closes its input.

### `WindowContentViewTitlebarTests.testTitlebarShowsMirroredContextWithoutALocalValue`

- **Symptom.** `XCTAssertGreaterThan failed: ("0") is not greater than ("20")` at the context pixel check.
- **Runs.** Job in run 48011867758, the master push of #1182 (24c96ae4); the next master push passed.
- **Cause, reproduced locally.** The render shows every title-bar element at 640 pt, and in compact mode the
  Back/Forward pill left the session context only an ellipsis, so the shown and hidden renders differed by 0 to 3
  pixels from run to run. Run alone it failed on the first iteration; the bare chevrons it replaced left about 20.
- **Fix.** The compact pill halves are 20 pt wide, and the test hides Back/Forward in both renders it compares.

### `PageSessionTests.aHostRestartKeepsThePageAndLoadsAgainWhatFailedMeanwhile`

- **Symptom.** `Failing tests:` names it with no expectation text; under the fix's script the step prints
  `Expectation failed: await eventually { session.pages.covering?.overlay.loadState == .loaded }` after 10.04 s.
- **Runs.** Job in run 49341843185, the master push of #1217 (668990f8); the next master push passed. Probe run
  49350075485 on the fix branch failed its first iteration with the message above.
- **Cause, demonstrated.** The test's first web view load on a `macos-26` runner took 2.3 s to 16.5 s over 19 probe
  iterations in probe run 49352228999, 4 of them past `eventually`'s default 10 s; with a 60 s cap all 19 passed. The
  load after the host drops once took 8.3 s. On a 20-core Mac the whole test takes about 7 s.
- **Fix.** The four waits that cover a web view load take 30 s. `scripts/test-ios.sh` runs the tests without `-quiet`
  and keeps Swift Testing's issue lines, so a failure names its expectation.

## Cloudflare Pages preview

### `Cloudflare Pages` check: "Build failed" at 0 seconds

- **Symptom.** The `Cloudflare Pages` check on a PR goes red with `Build failed`, its start and end time the same
  second, while the GitHub Actions jobs are unaffected.
- **Runs.** Preview deployment 31d3cf8d (PR #1166, head 0479f3af).
- **Cause, reported by Cloudflare.** The preview build timed out during initialization. The build log, read with
  `cf pages deployments history logs get <deployment-id> --project-name agterm`, holds the one line
  `Failed: build failed to initialize in time`. The deployment id is the last segment of the check's dashboard URL.
- **Fix.** None in the repository. `cf pages deployments retry <deployment-id> --project-name agterm` passed
  (deployment 68fdcb69) and turned the check green.

### `server-panes`: the timed HUD never showed

- **Log:** `server-panes` fails with `the timed HUD never showed`; every other step of the case passed.
- **Consistent cause, not demonstrated:** the step opens a HUD with `--hide-after 3` on the local agterm-server and
  polls for the panel for 10 s; when the server's presentation reaches the window late on a busy runner, the HUD can
  expire before the panel is drawn. Seen once, on `app (x64)` for PR #474 at 9ce94cc2 (run 47902739375); the rerun of
  that job passed, and the PR does not touch server windows.
- **Fix:** none yet; rerun the failed job. A longer `--hide-after` in the step would remove the race.

### `server-sidebar-churn`: the churned workspaces stayed in the tree

- **Log:** `round 2: the churned workspaces stayed in the tree`; agterm-win's log has `the catalog stream from local-server
  ended: the remote command exited 0`, then every remote command fails `connect(...agterm-<id>.sock) failed`, and
  `agterm-server.log` holds only its `serving` line.
- **Cause (#511):** agterm-server deleted itself with a session. `ProcessSweep.childJob` chose a Windows pane's
  foreground job by parent pid alone, and the server's parent, `agterm-server.exe install`, exits seconds after starting
  it. A session shell that got that recycled pid at its prompt made the server and its zmx its job, and deleting the
  session terminated them: no dump, no log line. About 1 run in 6 on the local VM, 3% on hosted CI.
- **Fix:** PR #690: a child must have started after its parent (`ProcessSweepTests`). The churn cases were removed with it.

### `server-*` preparation: `install-server: could not move agterm-server into …`

- **Log:** a local-server case fails in 2–3 s with `preparation: agterm-server install exited 1: stopping the running
  agterm-server` and `could not move agterm-server into …\.local\lib\agterm-server: … Code=513 … Win32Error(code: 32)`,
  a sharing violation moving `agterm-server.new\agterm-server.exe` into a fresh home. Seen on `server-detach` (PR #678,
  run 49505830992) and `server-default-folder` (PR #688, run 49524912503); the rerun passed.
- **Likely cause, not proven:** the exe was unpacked by `Expand-Archive` a moment before, and another process (an antivirus scan of the new
  file) still held it, so the installer's move was refused once.
- **Fix:** PR #688: `WindowsInstaller.put` retries a refused write for about 3 s, as `writeAtomically` does (#592).

### `docker-server-panes`, `docker-attach-remote`: a restart "could not be verified in time"

- **Log:** `session restart on the server row replied {"error":"the old shell ended (pid N) and the replacement was
  requested but could not be verified in time","ok":false}`. In `docker-server-panes` it failed in every run from
  2026-12-28: 5 of 5 on Azure (base cc207070c and B2), and on win11 on B2. The app's log shows the respawned pane's
  attach asked 2 s after the restart, `native: started … in 9540 ms` in the same second as the refusal, and the pane
  reporting `lead role leader` 1 s later. The other attaches of that run took 96–700 ms. First filed as a flake seen
  once in `docker-attach-remote` (win11, r115, fix/050-remote-defects 97da69d9f, 2026-12-27), where the refusal came
  11 s after the restart and the new pane led 5 s after that.
- **Cause, a deadlock, reproduced on h2 without Windows:** a server window sends every restart with `--attach-pending`,
  so agterm-server holds the new program until a terminal attaches and replies only once that program has run, within
  its 10 s follow window. On Windows the respawned pane's attach waited for the window's login turn (`LoginPause`, #864),
  which the restart's own command holds until that reply. Each waited for the other until the 10 s ran out; then the
  attach went through and the pane worked, under a refusal. The turn applies to a remote whose program logs in: ssh, and
  the case's `docker-tty.exe`, which `RemoteLogin` does not know. WSL and plain docker remotes take no turn. Against
  agterm-server 0.50 (941428ab0) and 0.49.3 alike, in a container with `agtermctl` and a pty viewer: a plain restart
  took 0.2 s and was confirmed (7 of 7 runs); with `--attach-pending` and a viewer that attaches only after the reply
  it took 10.1 s and was refused (10 of 10). The server is unchanged, and no other command's reply waits for an attach.
  `docker-attach-remote`'s attached row does not go through `LoginPause`, so its single failure is not shown to be
  this.
- **Fix:** fix/050-restart-login-turn: while a restart of a server pane waits for its reply, that pane's attach skips the
  login turn (`RestartLogins`); a pause after the agent's refusal or a cancelled question still holds it.

### `page-accept-files`: the page never got the pasted image or files

- **Log:** `page-accept-files` (or `server-panes`) fails with `the page never got the pasted image` or `... pasted files`
  after 28–49 s; the page is open and empty in `page-accept-<round>.png`.
- **Cause:** the case clicked the page and pressed Ctrl+V once, and under load the keys landed before WebView2 had focus.
  Seen on `integration (x64)` for PR #671 (run 49386397337) and on the Azure VM gate in 2 of 7 runs of `windows-port`
  build 49463721438.
- **Fix:** #686: `Paste-IntoPage` presses Ctrl+V up to three times, and `PageFileDrop` logs each wait and gesture.

### `text-page-shot`: a fresh search picked match 2, not 3

- **Log:** `text-page-shot` fails after 16 s with `a fresh search picked match 2, not 3, the first whose line is wholly
  below the bar with line 40 centred as text.js centres it`; the log line before it reads `default search picked 2 of 22`
  instead of `3 of 22`.
- **Seen:** once, `integration (x64)` for `release/v0.50` e5e1a0026 (run 52810249634, attempt 1; attempt 2 passed with
  302 of 302).
- **Cause, consistent with the code, not demonstrated:** the page opens at `--line 40` and centres it. RichEdit's layout can
  then snap the view to a line boundary, about 11 px, until `keepHeld` in `NativeText.cpp` puts the line back. A search in
  that moment reads the view's top one line higher, and match 2 counts as in view.
- **Fix:** none yet. The case should wait until the view's top line stops changing before it searches. For a user the only
  effect is that the search starts one match earlier.

## Still open

Causes not found, left as backlog items with their capture steps:

- `docs/backlog/hosted-tests-hang-in-ci-until-job-timeout.md`
- `docs/backlog/fish-seam-payload-test-times-out-under-load.md`
- `docs/backlog/session-host-sometimes-creates-an-app-rooted-daemon.md`
- `docs/backlog/overlay-job-cancel-tests-fail-during-ci-stall.md`
- `docs/backlog/control-calls-stall-under-title-flood-on-ci.md`, the `spam-8` stall, which the retired case no
  longer exercises

## CI speed changes in the same PR

- The app build's helper phase (`project.yml`) compiles `agtermctl` and `agterm-session-host` after the app,
  serially: 211 s of the hosted job's 418 s build step and 147 s of the Release job's 364 s in one measured run.
  `scripts/with-helper-prebuild.sh` starts them before the app compile in both jobs. The phase still runs and stays
  authoritative. A signalled `swift build` leaves its compiler jobs running, so the script removes them on any
  exit other than a completed prebuild.
- The plain fish login shell step runs `test-without-building` instead of `xcodebuild test`, which rebuilt the
  app for one test.

## Core tests on Windows (`windows.yml`, agterm-win)

### `RecentClosedTests.defaultLimitKeepsTwentyNewestItems`

- **Log:** `loaded.last?.title → "session 4"` where `"session 5"` is expected, and earlier in the same run
  `agterm: save recent closed failed: Error Domain=NSCocoaErrorDomain Code=512` naming an `agterm-recent-*` temp folder.
- **Demonstrated cause:** one of the 25 `record` calls lost its write: Foundation's `.atomic` write on Windows
  failed once, `RecentClosedStore.save` logged it, and that item was never stored. Seen once, on `app (x64)` in PR #178.
- **Demonstrated cause (#590):** Windows refuses an atomic replace of a file that was itself replaced a moment ago
  (`Win32Error` 5 or 32) until the old handle closes. On winx64 every full core run logged such failed saves, also
  with TEMP in a Defender-excluded folder, so antivirus is not required for it.
- **Fix:** PR #592: every atomic write in core and its fixtures goes through `writeAtomically`, which retries that
  refusal on Windows. After it, the only `Win32Error` lines left are the tests that block a save on purpose.
- **Also seen as:** `softClosingAPageRootRecordsItsWholeGroup` failing `#require(g.recentClosed.load().first)`. The same
  run logged `save recent closed failed: ... Code=513` with `Win32Error(code: 32)`, a sharing violation, on the
  fixture's `recent-closed.json` (job 148299453662, PR #528).
- **Also seen as:** in the next run of PR #528 (job 148313622594), `aHardCloseReturnsTheEntryItRecorded` read another entry
  first, and `CodexInstallationTests.missingDefaultRootSkipsCodexWithoutCreatingIt` failed writing its fixture `.bashrc`
  with the same `Code=513`/`Win32Error(code: 32)`. Two runs in a row hit it, each time in different tests.
- **Also seen as:** three PR #589 runs in a row (jobs 150546272516, 150553537967, 150575028775), each in a different
  agent hooks test, once on the test's own fixture write.

### `AgentHooksFilesTests`: a reinstall fails with `Code=516`

- **Log:** `Caught error: ... Code=516 "A file with the same name already exists."` with `Win32Error(code: 183)` naming the
  fixture's `agent-hooks-*/.config/agterm/agent-status`, after about 13 s.
- **Runs:** `unreadVersionKeepsAnInterruptHookAnEarlierInstallAdded` on `windows-port` at eb88fb9d (job 154514237238);
  `copilotHomeOverridesTheDefaultRootWithoutFallback` (job 152146883125).
- **Demonstrated cause:** `copyScripts` removed the old scripts folder with `try?`; when Windows still held a just-written
  script open the removal failed silently, and the copy over the folder left behind failed.
  A user reinstalling the hooks could hit the same.
- **Fix:** `removeTree` retries the removal briefly and reports a folder it cannot replace.
- **Not covered:** `installWritesScriptsConfigsAndBakedTool` reading a bundled script with `Win32Error(code: 6)`
  (job 154131848185, `release/v0.47`) is the invalid-handle read of `aHeaderLineOverTheCapIsRefusedBeforeItIsParsed` below.

### `PasteBundleTests.theReaderRefusesWhatItCannotPlaceSafely(raw:failure:)`

- **Log:** for the `"agterm-paste 1\n"` argument, `expected error "nothing to paste"` but
  `Error Domain=NSCocoaErrorDomain Code=512` with `NSPOSIXErrorDomain Code=9 "Bad file descriptor"` naming the
  fixture's `paste-*/raw-*` temp file; the other 11 arguments pass.
- **Demonstrated cause:** the fixture's read of the raw bundle file it had just written failed with `EBADF`, so the
  reader never saw the input. Seen once, on `app (x64)` job 144238414259 (run 47102115873, PR #304); the rerun passed.
- **Consistent with the evidence, not demonstrated:** the same Windows temp-file contention as
  `RecentClosedTests` above.
- **Fix:** none yet; rerun the failed job.

### `PasteBundleTests.aHeaderLineOverTheCapIsRefusedBeforeItIsParsed()`

- **Log:** `expected error "paste entry header too long"` but `Error Domain=NSCocoaErrorDomain Code=256` with
  `org.swift.Foundation.WindowsError Code=6` (invalid handle), after 11.6 s.
- **Seen once,** on `app (x64)` job 148147982871 (run 48259057439, PR #548), whose diff does not touch agtermCore.
- **Consistent with the evidence, not demonstrated:** the fixture's temp-file read lost its handle, the same contention as
  `theReaderRefusesWhatItCannotPlaceSafely` above.
- **Fix:** none yet; rerun the failed job.

### `PasteStagingTests.stagingRemovesPastesOlderThanTheRetention()`

- **Log:** `Caught error: cannot create C:/Users/runneradmin/AppData/Local/Temp/paste-*/paste/*/0/old.png: Bad file descriptor`
  at `PasteStagingTests.swift:91`, after 15.9 s.
- **Seen once,** on `app (x64)` job 152924217267 (run 49648425977, PR #707), whose diff does not touch agtermCore; the
  rerun passed.
- **Consistent with the evidence, not demonstrated:** the fixture's temp-file write hit the same contention as
  `theReaderRefusesWhatItCannotPlaceSafely` above.
- **Fix:** none yet; rerun the failed job.

### `app (x64)` cancelled at the 60-minute limit during `swift build`

- **Log:** `swift build --build-tests` prints `[Pre-planning 1 / 337]` and nothing more for 54 minutes, then compiles in about
  two minutes; the job hits its 60-minute limit in the next `swift build` and ends with `The operation was canceled.`
- **Runs:** job 141748974503 (run 46389760835, PR #207); `app (arm64)` passed the same commit in 16 minutes.
- **Cause, not found.** SwiftPM's planning stalled before compiling anything, so the diff was never built; the runner
  log records no activity during the stall.
- **Fix:** none; rerun the failed job.

### `AppStoreCompanionMembershipTests.aSoftCloseRemovesTheMember…` and `aBatchUndoPublishesOnlyTheFinalGrouping`

- **Log:** `Expectation failed: store.undoPendingClose()`, then the frame list missing the undo's members; every
  suite in the run reports about 82 s.
- **Demonstrated cause:** both soft-closed with the real 3 s `pendingCloseGraceInterval` and undid after
  `await nextMainTurn()`; on a saturated runner the grace ran out first, finalized the close, and the undo had
  nothing left. Seen once, on `app (arm64)` for `windows-port` at 8a047654 (run 46258575862); the same job on the
  PR's own head passed.
- **Fix:** they soft-close with `grace: 60`, as `AppStoreCloseReselectionTests` does, and finalize explicitly.

### `PhonePushTests.aHoldAlertsTheEnrolledPhonesOnceWithTheQuestion`

- **Log:** `(170...180).contains(alert.expiresIn) → false`; every suite in the run reports about 100 s.
- **Demonstrated cause:** the question's 180 s deadline is set before the hold, and `expiresIn` is read from the wall
  clock when the alert is sent; on a saturated runner more than 10 s passed between them. Seen once, on `app (x64)`
  job 147413551971 (run 48047809172, PR #490).
- **Fix:** the lower bound is the time left on the deadline once the alert has settled.
