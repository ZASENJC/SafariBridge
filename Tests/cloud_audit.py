"""Exercise the redacted Safari observer with synthetic unified-log rows only."""
import json
from pathlib import Path
import runpy
import unittest

Audit = runpy.run_path(str(Path(__file__).resolve().parents[1] / "scripts/cloud-observe.py"))["Audit"]


class ObserverTests(unittest.TestCase):
    def setUp(self):
        self.audit = Audit()
        self.feed("*** Starting CloudKit bookmark sync for trigger: example")

    def feed(self, text, level="Default"):
        self.audit.feed(dict(timestamp="2025-04-04 11:43:23.000000+0800",
                             eventMessage=text, messageType=level,
                             processImagePath="/private/secret"))
    def stop(self):
        self.feed("*** CloudKit bookmark sync finished with result: Success")
        return self.audit.cycles[-1]

    def test_fetch_only_is_not_proof(self):
        self.feed("Operation of <WBSRetryableCKFetchRecordsOperation: group: Cloud Bookmark Sync> did finish successfully")
        self.feed("Operation of <WBSRetryableCKModifyRecordsOperation: operationID: x; group: Cloud Tab Data Saving> did finish successfully")
        self.feed("Add change with missing item https://sensitive.invalid", "Error")
        c = self.stop()
        self.assertEqual(c["result"], "success")
        self.assertEqual(c["writesSucceeded"], 0)
        self.assertEqual(c["errorEvents"], 1)
        self.assertNotIn("sensitive", json.dumps(c))

    def test_matching_writes_deduplicated_without_identifiers(self):
        for i in range(3):
            self.feed("Processing change of type add for record: secret" + str(i))
        self.feed("Saving record batch with 3 records")
        op = "<WBSRetryableCKModifyRecordsOperation: 0x888; operationID: abcdef; operation group: [GroupName:Cloud Bookmark Sync (User Did Update Database)]>"
        self.feed("Operation " + op + " is starting")
        self.feed("Operation of " + op + " did finish successfully")
        self.feed("Operation of " + op + " did finish successfully")
        self.feed("Finished operation <CKModifyRecordsOperation: container=com.apple.SafariShared.WBSCloudBookmarksStore, shortened-name=Cloud Bookmark Sync>")
        self.feed("Done saving all record changes")
        self.feed("Wrote 0 changes to disk (0 remain pending), server sync data hash SECRET")
        c = self.stop()
        self.assertEqual(c["writesStarted"], 1)
        self.assertEqual(c["writesSucceeded"], 1)
        self.assertEqual(c["successfulContainerWrites"], 1)
        self.assertEqual(c["batches"], [3])
        self.assertEqual(c["changes"], {"add": 3})
        self.assertEqual(c["pending"], 0)
        self.assertTrue(c["savedAll"])
        self.assertNotRegex(json.dumps(c).lower(), "abcdef|secret|private")

    def test_failed_writes_and_incomplete_cycle(self):
        op = "<WBSRetryableCKModifyRecordsOperation: operationID: abcdef; group: Cloud Bookmark Sync>"
        self.feed("Operation " + op + " is starting")
        self.feed("Operation of " + op + " failed with non-retryable error: secret", "Error")
        c = self.audit.cycles[-1]
        self.assertEqual(c["result"], "running")
        self.assertEqual(c["writesFailed"], 1)
        self.assertEqual(c["writesSucceeded"], 0)
        self.assertIsNone(c["pending"])
        self.assertNotIn("secret", json.dumps(c))

    def test_title_and_url_preparation_does_not_confirm_a_write(self):
        for kind, keys in [("Add", "Title, ParentAndPosition"), ("Modify", "URL, Title")]:
            self.feed("Preparing CloudBookmark record with name: PRIVATE for change of type "
                      + kind + " to save to the server with updated keys: <" + keys + ">")
        c = self.stop()
        self.assertEqual(c["prepared"], {"add": 1, "modify": 1})
        self.assertEqual(c["preparedTitleURLs"], {"modify": 1})
        self.assertEqual(c["writesSucceeded"], 0)
        self.assertNotIn("PRIVATE", json.dumps(c))


if __name__ == "__main__":
    unittest.main()
