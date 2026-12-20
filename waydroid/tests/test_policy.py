# SPDX-License-Identifier: GPL-3.0-or-later
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from oculus_policy import Policy, changes, intruders, valid_package  # noqa: E402


class PolicyTest(unittest.TestCase):
    def test_no_restrictions(self):
        policy = Policy.from_filter(False, [], True)
        self.assertFalse(policy.restricted)
        self.assertTrue(policy.allows_launch("org.lineageos.jelly"))

    def test_only_android_entries_block(self):
        policy = Policy.from_filter(False, ["/usr/bin/x", "app/org.x.Y/x86_64/stable", "android/org.x.game"], True)
        self.assertEqual(policy.blocked, {"org.x.game"})
        self.assertFalse(policy.allows_launch("org.x.game"))
        self.assertTrue(policy.restricted)

    def test_an_allow_list_blocks_nothing(self):
        self.assertFalse(Policy.from_filter(True, ["android/org.x.game"], True).blocked)

    def test_bad_names_are_dropped(self):
        for name in ["", "jelly", "org.x.y; reboot", "-r.x", "org..x", "org.x\n"]:
            self.assertFalse(valid_package(name), repr(name))
        self.assertFalse(Policy.from_filter(False, ["android/--user.0"], True).blocked)

    def test_installs_follow_user_installation(self):
        self.assertTrue(Policy.from_filter(False, [], False).installs_blocked)

    def test_changes_undo_what_was_lifted(self):
        policy = Policy(frozenset({"b.b"}), True)
        self.assertEqual(changes(policy, ["a.a", "b.b"]),
                         [("block-installs", None), ("unsuspend", "a.a"), ("suspend", "b.b")])

    def test_approved_installs(self):
        policy = Policy.from_filter(False, ["android-install/org.a.one", "android/org.x.game"], False)
        self.assertEqual(policy.approved, {"org.a.one"})
        self.assertEqual(policy.blocked, {"org.x.game"})
        self.assertEqual(policy.pending(["x.y"], []), {"org.a.one"})
        self.assertFalse(policy.pending(["org.a.one"], []))
        # Once it has been there, removing it doesn't open installs again
        self.assertFalse(policy.pending([], ["org.a.one"]))
        self.assertEqual(changes(policy, [], window=True)[0], ("allow-installs", None))
        self.assertEqual(intruders(policy, ["x.y"], ["x.y", "org.a.one", "org.evil"]), {"org.evil"})

    def test_nothing_is_waited_for_without_the_restriction(self):
        self.assertFalse(Policy.from_filter(False, ["android-install/org.a.one"], True).pending([], []))


if __name__ == "__main__":
    unittest.main()
