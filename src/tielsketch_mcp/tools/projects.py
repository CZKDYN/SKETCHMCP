"""Model-bound project actions. Never accept an operating-system file path."""

from typing import Literal

from pydantic import Field, model_validator

from .actions import ID, Bound, Edit, Step, Text, Vector
from .visual import Path


class Candidates(Bound):
    selection: bool = False
    paths: list[Path] = Field(default_factory=list, max_length=25)
    name: Text | None = None
    tag: Text | None = None
    definition: Text | None = None
    material: Text | None = None
    region_mm: list[Vector] | None = Field(None, min_length=2, max_length=2)
    offset: int = Field(0, ge=0, le=100_000)
    limit: int = Field(10, ge=1, le=25)

    @model_validator(mode="after")
    def valid(self):
        if self.selection and self.paths:
            raise ValueError("Choose selection or explicit paths")
        if self.region_mm and any(a > b for a, b in zip(*self.region_mm, strict=True)):
            raise ValueError("Inverted region")
        return self


class Session(Bound):
    session_id: ID


class Plan(Session):
    operation: Step
    fingerprint: str = Field(pattern="^[a-f0-9]{64}$")
    protect: list[Path] = Field(default_factory=list, max_length=12)
    anchor: Literal["origin", "center"] = "origin"
    scope: Literal["occurrence", "all_instances"] = "occurrence"


class Apply(Edit):
    plan_id: ID


class Project(Session):
    action: Literal[
        "status",
        "enroll",
        "open_working",
        "open_revision",
        "open_backup",
        "list",
        "compare",
        "restore",
        "backup",
        "checkpoint",
        "recover",
        "sync_working",
        "storage",
        "configure",
    ]
    number: int | None = Field(None, ge=0, le=99999999)
    other: int | None = Field(None, ge=0, le=99999999)
    backup_id: ID | None = None
    operation_id: ID | None = None
    snapshot: bool = False
    interval_minutes: int | None = Field(None, ge=0, le=1440)
    offset: int = Field(0, ge=0, le=100000)
    limit: int = Field(10, ge=1, le=25)

    @model_validator(mode="after")
    def check(self):
        if self.action in ("open_revision", "compare") and self.number is None:
            raise ValueError("number required")
        if self.action == "compare" and self.other is None:
            raise ValueError("other required")
        if self.action == "restore" and (
            (self.number is None) == (self.backup_id is None)
        ):
            raise ValueError("choose revision or backup")
        if self.action == "open_backup" and not self.backup_id:
            raise ValueError("backup_id required")
        if self.action == "recover" and not self.operation_id:
            raise ValueError("operation_id required")
        if self.action == "configure" and self.interval_minutes is None:
            raise ValueError("interval required")
        return self


PROJECTS = {
    "find_occurrences": (
        Candidates,
        "Search full occurrences by selection, paths, name, definition, tag, paint and world region. Inspect constraints and fingerprint before planning.",
    ),
    "plan_edit": (
        Plan,
        "Preview one bound occurrence change using its current fingerprint. Specify protected paths. No geometry change.",
    ),
    "apply_edit": (
        Apply,
        "Apply an unexpired plan to the authorized working file once. Verify revision status and never replay.",
    ),
    "manage_project": (
        Project,
        "Enroll the active SKP, open only verified versions, list, compare, restore, checkpoint or recover. Never closes dirty models.",
    ),
}
