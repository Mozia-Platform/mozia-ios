#!/usr/bin/env python3
"""Checks a `swift test --filter MoziaLiveTests` log from the CircleCI macOS job.

  ci-live-check.py LOG realtime
      Core runs with Reverb: every live test passed except test10_RealtimeUnavailable, which
      is skipped by design (it needs a server without a broadcast transport). The realtime
      tests (test07 delivery, test08 reconnect across a Reverb restart) must have passed.
  ci-live-check.py LOG unavailable
      Core runs with BROADCAST_CONNECTION=null and MOZIA_LIVE_EXPECT_REALTIME_UNAVAILABLE=1:
      test10_RealtimeUnavailable passed (503 REALTIME_UNAVAILABLE), every other test skipped.

Fails on any failure, on an unexpected skip, or when no live test ran at all.
"""
import re
import sys

CASE = re.compile(r"Test Case '-\[MoziaLiveTests\.(\w+) (\w+)\]' (passed|failed|skipped)")
UNAVAILABLE = "test10_RealtimeUnavailable"
REALTIME = ("test07_RealtimeSubscribeReceiveUnsubscribe", "test08_RealtimeReconnectAfterReverbRestart")
MIN_REALTIME_PASSED = 11


def main(log, mode):
    with open(log, errors="replace") as f:
        text = f.read()
    results = {}
    for cls, name, outcome in CASE.findall(text):
        results[f"{cls}.{name}"] = (name, outcome)
    passed = sorted(n for n, o in results.values() if o == "passed")
    failed = sorted(n for n, o in results.values() if o == "failed")
    skipped = sorted(n for n, o in results.values() if o == "skipped")
    executed = re.findall(r"Executed (\d+) tests?, with (?:(\d+) tests? skipped and )?(\d+) failures?", text)
    print(f"mode={mode} cases={len(results)} passed={len(passed)} failed={len(failed)} skipped={len(skipped)}")
    if executed:
        print("xctest: Executed {} tests, {} skipped, {} failures".format(
            executed[-1][0], executed[-1][1] or 0, executed[-1][2]))
    for label, names in (("passed", passed), ("failed", failed), ("skipped", skipped)):
        if names:
            print(f"  {label}: {', '.join(names)}")

    problems = []
    if not results:
        problems.append("no live test case ran")
    if failed:
        problems.append(f"{len(failed)} failed")
    if mode == "realtime":
        if skipped != [UNAVAILABLE]:
            problems.append(f"expected exactly [{UNAVAILABLE}] skipped, got {skipped}")
        if len(passed) < MIN_REALTIME_PASSED:
            problems.append(f"expected >= {MIN_REALTIME_PASSED} passed")
        for name in REALTIME:
            if name not in passed:
                problems.append(f"{name} did not pass")
    elif mode == "unavailable":
        if passed != [UNAVAILABLE]:
            problems.append(f"expected exactly [{UNAVAILABLE}] passed, got {passed}")
    else:
        problems.append(f"unknown mode {mode}")
    if problems:
        print("FAIL: " + "; ".join(problems))
        return 1
    print("ok")
    return 0


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    sys.exit(main(sys.argv[1], sys.argv[2]))
