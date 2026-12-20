# Copyright 2026 Oculus Desktop
# SPDX-License-Identifier: GPL-3.0-or-later
"""What parental controls (malcontent) ask of Android for one account. No Waydroid imports: unit tested by itself."""
import re
from dataclasses import dataclass

# Entries of malcontent's app list that name an Android app
PREFIX = "android/"
# And of the ones a parent has agreed may be installed
APPROVED = "android-install/"
_PACKAGE = re.compile(r"[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z][A-Za-z0-9_]*)+\Z")


def valid_package(name):
    return isinstance(name, str) and len(name) <= 255 and _PACKAGE.match(name) is not None


@dataclass(frozen=True)
class Policy:
    blocked: frozenset = frozenset()
    installs_blocked: bool = False
    approved: frozenset = frozenset()

    @property
    def restricted(self):
        return self.installs_blocked or bool(self.blocked)

    def allows_launch(self, package):
        return package not in self.blocked

    @classmethod
    def from_filter(cls, is_allowlist, entries, allows_user_installation):
        # An allow list isn't something Screen Time sets; it names no Android apps to block
        def named(prefix):
            if is_allowlist:
                return frozenset()
            return frozenset(e[len(prefix):] for e in entries
                             if e.startswith(prefix) and valid_package(e[len(prefix):]))
        return cls(named(PREFIX), not allows_user_installation, named(APPROVED))

    def pending(self, installed, done):
        """Approved packages still to be installed, for which Android has to accept installs."""
        if not self.installs_blocked:
            return frozenset()
        return self.approved - frozenset(installed) - frozenset(done)


def intruders(policy, before, installed):
    """What arrived while installs were open for something else."""
    return frozenset(installed) - frozenset(before) - policy.approved


def changes(policy, suspended, window=False):
    """The device manager calls that bring Android to the policy, given the packages suspended earlier. `window`:
    an approved install is waited for."""
    calls = [("block-installs" if policy.installs_blocked and not window else "allow-installs", None)]
    calls += [("unsuspend", p) for p in sorted(set(suspended) - policy.blocked)]
    calls += [("suspend", p) for p in sorted(policy.blocked)]
    return calls
