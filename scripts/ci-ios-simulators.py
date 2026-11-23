#!/usr/bin/env python3
"""iOS Simulator helpers for the CircleCI macOS job (.circleci/config.yml).

  select OUTDIR STATEDIR VERSION...
      Records `xcrun simctl list runtimes` (text and JSON) in OUTDIR and picks an iPhone
      simulator on each requested iOS runtime (for example 17.5 and 18.5), writing its id to
      STATEDIR/ios-<VERSION>. The package's minimum is iOS 17. It reuses an available device
      or creates one; it never downloads a runtime. It fails if any requested runtime is
      missing from the image, so a missing runtime is never reported as a pass.

  summary XCRESULT LOG MIN_PASSED
      Reads the test counts of an `xcodebuild test` result bundle (falling back to the
      log's "Executed N tests" line) and fails unless at least MIN_PASSED tests passed and
      none failed or were skipped.
"""
import json
import os
import re
import subprocess
import sys

DEPLOYMENT_TARGET = "17.0"


def run(*args):
    return subprocess.run(args, check=True, capture_output=True, text=True).stdout


def version_tuple(text):
    return tuple(int(p) for p in text.split(".")[:2])


def pick_device(runtime, devices, state_path):
    ident = runtime["identifier"]
    phones = [d for d in devices.get(ident, [])
              if d.get("isAvailable", True) and d["name"].startswith("iPhone")]
    if phones:
        device = phones[0]
        udid, name, how = device["udid"], device["name"], "existing"
    else:
        types = [t for t in runtime.get("supportedDeviceTypes", [])
                 if t.get("productFamily") == "iPhone" or t["name"].startswith("iPhone")]
        if not types:
            print(f"iOS {runtime['version']}: no iPhone device type on this runtime")
            return None
        name = f"Mozia CI {types[0]['name']} ({runtime['version']})"
        udid = run("xcrun", "simctl", "create", name, types[0]["identifier"], ident).strip()
        how = "created"
    with open(state_path, "w") as f:
        f.write(udid + "\n")
    print(f"iOS {runtime['version']}: {name} on {runtime['name']} ({runtime['buildversion']}), {how}, id {udid}")
    return udid


def select(outdir, statedir, wanted):
    os.makedirs(outdir, exist_ok=True)
    os.makedirs(statedir, exist_ok=True)
    text = run("xcrun", "simctl", "list", "runtimes")
    raw = run("xcrun", "simctl", "list", "runtimes", "--json")
    with open(os.path.join(outdir, "simctl-runtimes.txt"), "w") as f:
        f.write(text)
    with open(os.path.join(outdir, "simctl-runtimes.json"), "w") as f:
        f.write(raw)
    print(text)
    ios = sorted((r for r in json.loads(raw)["runtimes"]
                  if r.get("platform") == "iOS" and r.get("isAvailable")),
                 key=lambda r: version_tuple(r["version"]))
    devices = json.loads(run("xcrun", "simctl", "list", "devices", "available", "--json"))["devices"]

    for name in os.listdir(statedir):
        if name.startswith("ios-"):
            os.remove(os.path.join(statedir, name))
    lines = [f"package iOS deployment target: {DEPLOYMENT_TARGET}",
             "available iOS simulator runtimes: "
             + (", ".join(f"{r['version']} ({r['buildversion']})" for r in ios) or "none"),
             "required: " + ", ".join(f"iOS {v}" for v in wanted)]
    status = 0
    for version in wanted:
        runtime = next((r for r in ios if r["version"] == version), None)
        if runtime is None:
            lines.append(f"MISSING: iOS {version} runtime is not on this image (FAIL, not tested)")
            status = 1
        elif pick_device(runtime, devices, os.path.join(statedir, f"ios-{version}")) is None:
            lines.append(f"MISSING: no iPhone simulator for iOS {version} (FAIL, not tested)")
            status = 1
        else:
            lines.append(f"ok: iOS {version} ({runtime['buildversion']}) selected")
    verdict = "\n".join(lines) + "\n"
    with open(os.path.join(outdir, "ios-runtime-verdict.txt"), "w") as f:
        f.write(verdict)
    print(verdict)
    return status


def summary(xcresult, log, min_passed):
    counts, source = None, None
    try:
        out = run("xcrun", "xcresulttool", "get", "test-results", "summary", "--path", xcresult)
        s = json.loads(out)
        counts = {k: int(s.get(k, 0)) for k in
                  ("totalTestCount", "passedTests", "failedTests", "skippedTests", "expectedFailures")}
        source = "xcresulttool test-results summary"
    except (subprocess.CalledProcessError, FileNotFoundError, ValueError) as err:
        print(f"xcresulttool unavailable ({err}); falling back to the log")
    if counts is None:
        with open(log, errors="replace") as f:
            executed = re.findall(
                r"Executed (\d+) tests?, with (?:(\d+) tests? skipped and )?(\d+) failures?", f.read())
        if not executed:
            print("no 'Executed N tests' line in the log")
            return 1
        total, skipped, failed = (int(x or 0) for x in executed[-1])
        counts = {"totalTestCount": total, "passedTests": total - skipped - failed,
                  "failedTests": failed, "skippedTests": skipped, "expectedFailures": 0}
        source = "xcodebuild log"
    print(f"{source}: " + " ".join(f"{k}={v}" for k, v in counts.items()))
    ok = (counts["passedTests"] >= min_passed and counts["failedTests"] == 0
          and counts["skippedTests"] == 0)
    if not ok:
        print(f"expected >= {min_passed} passed, 0 failed, 0 skipped")
    return 0 if ok else 1


if __name__ == "__main__":
    if len(sys.argv) >= 5 and sys.argv[1] == "select":
        sys.exit(select(sys.argv[2], sys.argv[3], sys.argv[4:]))
    if len(sys.argv) == 5 and sys.argv[1] == "summary":
        sys.exit(summary(sys.argv[2], sys.argv[3], int(sys.argv[4])))
    sys.exit(__doc__)
