#!/usr/bin/env python3
"""Read Safari's unified-log events. Persist only timing and counts, never raw records."""
import argparse
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import tempfile

PREDICATE = ('process == "SafariBookmarksSyncAgent" AND '
             '(category IN {"CloudBookmarks","Bookmarks","BookmarkSync"} OR '
             '(category == "OP" AND eventMessage CONTAINS[c] "WBSCloudBookmarksStore" '
             'AND eventMessage CONTAINS[c] "ModifyRecords"))')
class Audit:
    def __init__(self):
        self.cycles = []
        self.current = None
        self.operation_ids = set()
        self.completed = set()

    def feed(self, d):
        m = d.get("eventMessage", "")
        stamp = d.get("timestamp", "")[:19]
        if not re.fullmatch(r"\d{4}-\d\d-\d\d \d\d:\d\d:\d\d", stamp):
            return False
        if "*** Starting CloudKit bookmark sync" in m:
            self.current = c = dict(start=stamp, end=None, result="running", writesStarted=0,
                writesSucceeded=0, writesFailed=0, successfulContainerWrites=0,
                changes={}, prepared={}, preparedTitleURLs={}, batches=[], processed=[], errorEvents=0, faultEvents=0,
                savedAll=False, pending=None)
            self.cycles.append(c)
            self.operation_ids.clear()
            self.completed.clear()
            return True
        c = self.current
        if c is None:
            return False
        if "*** CloudKit bookmark sync finished" in m:
            c["end"] = stamp
            c["result"] = "success" if "result: Success" in m else "notConfirmed"
            self.current = None
            return True
        if d.get("messageType") in ("Error", "Fault"):
            c[d["messageType"].lower()+"Events"] += 1
        if "CKModifyRecordsOperation" in m and "Cloud Bookmark Sync" in m:
            if "WBSRetryableCKModifyRecordsOperation" in m and m.startswith("Operation"):
                op = re.search(r"operationID: ([\w-]+)", m)
                if op and "is starting" in m and op[1] not in self.operation_ids:
                    self.operation_ids.add(op[1])
                    c["writesStarted"] += 1
                if op and "did finish successfully" in m and op[1] in self.operation_ids and op[1] not in self.completed:
                    self.completed.add(op[1])
                    c["writesSucceeded"] += 1
                if "failed" in m:
                    c["writesFailed"] += 1
            elif "WBSCloudBookmarksStore" in m and m.startswith("Finished operation") and "error:" not in m.lower():
                c["successfulContainerWrites"] += 1
            return True
        change = re.search(r"Processing change of type (\w+) for record", m, re.I)
        if change:
            kind = change[1].lower()
            if kind not in ("add", "delete", "modify", "move", "update", "insert"):
                kind = "other"
            c["changes"][kind] = c["changes"].get(kind, 0) + 1
        # Safari may coalesce edits without a "Processing change" event. These
        # counters describe preparation only. Never count them as server receipts.
        prepared = re.match(r"Preparing CloudBookmark record with name: .+? for change of type "
                            r"(Add|Modify|Move) to save to the server with updated keys: <([^>]*)>", m, re.I)
        if prepared:
            kind = prepared[1].lower()
            c["prepared"][kind] = c["prepared"].get(kind, 0) + 1
            keys = {s.strip() for s in prepared[2].split(",")}
            if {"Title", "URL"} <= keys:
                c["preparedTitleURLs"][kind] = c["preparedTitleURLs"].get(kind, 0) + 1
        if "Done saving all record changes" in m:
            c["savedAll"] = True
            return True
        for pattern, field in ((r"Saving record batch with (\d+) records", "batches"),
                               (r"Number of processed changes (\d+)", "processed"),
                               (r"Wrote \d+ changes to disk \((\d+) remain pending\)", "pending")):
            found = re.search(pattern, m)
            if found:
                if field == "pending":
                    c[field] = int(found[1])
                else:
                    c[field].append(int(found[1]))
                return True
        return False

def store(file, cycles):
    file.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    if file.is_symlink() or file.parent.is_symlink():
        raise ValueError("refusing symlink")
    fd, tmp = tempfile.mkstemp(dir=file.parent)
    with os.fdopen(fd, "w", encoding="utf-8") as out:
        json.dump(dict(cycles=cycles),out,indent=2)
        out.write("\n")
    os.replace(tmp, file)

def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--start", help="local time YYYY-MM-DD HH:MM:SS, omit for live capture")
    parser.add_argument("--output",type=Path)
    parser.add_argument("--duration",type=int,default=1800)
    args = parser.parse_args()
    command = ["/usr/bin/log", "show" if args.start else "stream", "--style", "ndjson",
               "--predicate", PREDICATE]
    command += ["--info", "--start", args.start] if args.start else ["--level","info"]
    audit = Audit()
    if args.output and args.output.exists():
        parser.error("a report already exists at this path")
    proc = subprocess.Popen(command,stdout=subprocess.PIPE)
    def stop(signum,frame):
        proc.terminate()
    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)
    signal.signal(signal.SIGALRM, stop)
    signal.alarm(args.duration)
    try:
        for line in proc.stdout:
            try:
                event = json.loads(line)
            except ValueError:
                continue
            if audit.feed(event) and args.output:
                store(args.output, audit.cycles)
    finally:
        if proc.poll() is None:
            proc.terminate()
        code = proc.wait()
        if args.output:
            store(args.output, audit.cycles)
        print(json.dumps(dict(cycles=audit.cycles)))
    return 0 if code in (0,-15) else code

if __name__ == "__main__":
    sys.exit(main())
