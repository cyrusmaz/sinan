#!/usr/bin/env python3
"""Deterministic protocol scenario; it does not measure a native runtime."""

from __future__ import annotations

from dataclasses import dataclass, field


SCHEDULE = (
    ("build-a",),
    ("review-a-state", "review-a-test"),
    ("build-b",),
    ("review-b-state", "review-b-test"),
)


@dataclass
class Runtime:
    # Child slots: the primary's slot has already been deducted.
    capacity: int = 2
    total_thread_limit: int | None = None
    records: dict[str, str] = field(default_factory=dict)
    preserved: dict[str, str] = field(default_factory=dict)
    launched: list[str] = field(default_factory=list)

    def can_admit(self, group: tuple[str, ...]) -> bool:
        active = sum(state == "running" for state in self.records.values())
        return active + len(group) <= self.capacity and (
            self.total_thread_limit is None
            or len(self.records) + len(group) <= self.total_thread_limit
        )

    def spawn(self, identity: str) -> bool:
        if not self.can_admit((identity,)):
            return False
        if identity in self.launched:
            raise AssertionError(f"identity reused: {identity}")
        self.records[identity] = "running"
        self.launched.append(identity)
        return True

    def complete_and_preserve(self, identity: str) -> None:
        self.records[identity] = "completed"
        self.preserved[identity] = f"result:{identity}; provenance:model+effort"

    def verify_preserved(self, identity: str) -> None:
        expected = f"result:{identity}; provenance:model+effort"
        if self.preserved.get(identity) != expected:
            raise AssertionError(f"completed result or provenance lost: {identity}")


def successful() -> str:
    # No cleanup control or free-slot counter; completed records remain listed.
    runtime = Runtime()
    for group in SCHEDULE:
        if not runtime.can_admit(group):
            raise AssertionError("completed records blocked a fresh dispatch")
        for identity in group:
            if not runtime.spawn(identity):
                raise AssertionError(f"unexpected refusal: {identity}")
        if len(group) == runtime.capacity and runtime.can_admit(("extra",)):
            raise AssertionError("active concurrency limit was ignored")
        for identity in group:
            runtime.complete_and_preserve(identity)
    for identity in runtime.launched:
        runtime.verify_preserved(identity)
    if set(runtime.records.values()) != {"completed"}:
        raise AssertionError("completed records were not retained")
    return (
        f"PASS retained: capacity={runtime.capacity}; "
        f"launched={len(runtime.launched)}; distinct={len(set(runtime.launched))}; "
        f"preserved={len(runtime.preserved)}; retained={len(runtime.records)}"
    )


def explicit_total_limit() -> str:
    runtime = Runtime(total_thread_limit=1)
    if not runtime.spawn("build-a"):
        raise AssertionError("builder did not launch")
    runtime.complete_and_preserve("build-a")
    if runtime.can_admit(("review-a-state",)):
        raise AssertionError("explicit total-thread limit was ignored")
    runtime.verify_preserved("build-a")
    return "BLOCK explicit total-thread limit: limit=1; retained=1; preserved=1"


def refused_after_observation() -> str:
    runtime = Runtime()
    if not runtime.spawn("build-a"):
        raise AssertionError("builder did not launch")
    runtime.complete_and_preserve("build-a")
    if not runtime.can_admit(("review-a-state",)):
        raise AssertionError("completed builder blocked the review")
    runtime.records.update({"unrelated-a": "running", "unrelated-b": "running"})
    diagnostic = "agent thread limit reached"
    if runtime.spawn("review-a-state"):
        raise AssertionError("fixture no longer refuses the review")
    runtime.verify_preserved("build-a")
    if "review-a-state" in runtime.launched:
        raise AssertionError("refused angle was recorded as launched")
    return (
        "REFUSED native agent capacity unavailable: branch=intact; "
        f"diagnostic={diagnostic}; preserved={len(runtime.preserved)}; "
        "missing=review-a-state:not-run"
    )


if __name__ == "__main__":
    print(successful())
    print(explicit_total_limit())
    print(refused_after_observation())
