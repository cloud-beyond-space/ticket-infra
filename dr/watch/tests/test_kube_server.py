import os
import unittest

from drwatch import azure, cli, kube, server


def node(name, ready, labels=None):
    return {"metadata": {"name": name, "labels": labels or {}},
            "status": {"conditions": [{"type": "Ready", "status": "True" if ready else "False"}]}}


def pod(name, phase="Running", ready_at=None, node_name="n1", labels=None):
    conditions = [{"type": "Ready", "status": "True" if ready_at else "False", "lastTransitionTime": ready_at}]
    return {"metadata": {"name": name, "labels": labels or {"app": "backend"}, "creationTimestamp": "2026-12-18T05:14:48Z"},
            "spec": {"nodeName": node_name}, "status": {"phase": phase, "conditions": conditions}}


class KubeRows(unittest.TestCase):
    def test_node_rows_read_zone_and_pool_mode(self):
        rows = kube.node_rows([node("a", True, {"topology.kubernetes.io/zone": "ap-northeast-2a"}),
                               node("s", False, {"kubernetes.azure.com/mode": "system"})])
        self.assertEqual(rows[0], {"name": "a", "ready": True, "zone": "ap-northeast-2a", "mode": ""})
        self.assertEqual((rows[1]["ready"], rows[1]["mode"]), (False, "system"))

    def test_pod_rows_keep_created_and_ready_time(self):
        rows = kube.pod_rows([pod("backend-1", ready_at="2026-12-18T05:15:29Z"), pod("frontend-1", phase="Pending")])
        self.assertEqual(rows[0]["ready_at"], "2026-12-18T05:15:29Z")
        self.assertTrue(rows[0]["ready"])
        self.assertEqual((rows[1]["ready"], rows[1]["ready_at"], rows[1]["phase"]), (False, None, "Pending"))
        self.assertEqual(rows[0]["created"], "2026-12-18T05:14:48Z")

    def test_pod_rows_skip_finished_pods_and_unscheduled_has_no_node(self):
        waiting = pod("backend-2", phase="Pending")
        del waiting["spec"]["nodeName"]
        rows = kube.pod_rows([pod("job-1", phase="Succeeded"), pod("old", phase="Failed"), waiting])
        self.assertEqual([r["name"] for r in rows], ["backend-2"])
        self.assertEqual(rows[0]["node"], "")


class NotFound(unittest.TestCase):
    def test_long_not_found_error_is_still_read_as_missing(self):
        text = ("(ResourceNotFound) The Resource 'Microsoft.DBforMySQL/flexibleServers/" + "x" * 120 +
                "' under resource group 'rg' was not found.\nCode: ResourceNotFound\nMessage: The Resource '" + "x" * 200 + "' was not found.")
        self.assertTrue(azure._missing(cli.CmdError(cli.short_error(text))))


class StaticPath(unittest.TestCase):
    def test_classic_serves_old_screen(self):
        self.assertEqual(server.static_path("/classic/"), os.path.join(server.WEB, "index.html"))
        self.assertEqual(server.static_path("/classic/app.js"), os.path.join(server.WEB, "app.js"))

    def test_outside_folder_and_missing_are_refused(self):
        self.assertIsNone(server.static_path("/classic/../config.json"))
        self.assertIsNone(server.static_path("/../config.json"))
        self.assertIsNone(server.static_path("/classic/none.js"))


if __name__ == "__main__":
    unittest.main()
