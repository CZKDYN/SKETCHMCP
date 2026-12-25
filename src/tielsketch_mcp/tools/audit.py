"""Inspection of a bound model plus two pure, bounded evidence operations."""

from typing import Annotated, Literal

from pydantic import BaseModel, ConfigDict, Field, model_validator

from .actions import ID, Real, Text, Vector
from .projects import Session
from .visual import Path


class Scan(Session):
    action: Literal["start", "next", "cancel"] = "start"
    cursor: ID | None = None
    limit: int = Field(50, ge=1, le=100)
    selection: bool = False
    branch: Path | None = None
    region_mm: list[Vector] | None = Field(None, min_length=2, max_length=2)
    faces: Literal["none", "planes", "all"] = "none"
    min_area_m2: float = Field(0, ge=0, le=1e10, allow_inf_nan=False)

    @model_validator(mode="after")
    def valid(self):
        if (self.cursor is None) != (self.action == "start") or (
            self.branch and self.selection
        ):
            raise ValueError("Choose a fresh scope or a continuation")
        if self.cursor and (
            self.branch
            or self.selection
            or self.region_mm
            or self.faces != "none"
            or self.min_area_m2
        ):
            raise ValueError("Continue with the cursor only")
        if self.region_mm and any(a > b for a, b in zip(*self.region_mm, strict=True)):
            raise ValueError("Inverted region")
        return self


class Strict(BaseModel):
    model_config = ConfigDict(strict=True, extra="forbid", allow_inf_nan=False)


Ring = Annotated[list[Vector], Field(min_length=3, max_length=256)]


class Surface(Strict):
    path: Path
    rings_mm: list[Ring] = Field(min_length=1, max_length=16)

    @model_validator(mode="after")
    def budget(self):
        if sum(map(len, self.rings_mm)) > 256:
            raise ValueError("Face too complex")
        return self


class Contact(Strict):
    host: Surface
    body: list[Surface] = Field(min_length=1, max_length=32)
    role: Literal["module", "hardware"] = "module"
    confirmed_host: bool = False
    intended: bool = False
    tolerance_mm: float = Field(1, gt=0, le=10)

    @model_validator(mode="after")
    def bounds(self):
        if sum(len(r) for f in self.body for r in f.rings_mm) > 512:
            raise ValueError("Supply a smaller surface batch")
        return self


class Observation(Strict):
    source: Text
    revision: Text
    locator: Text
    kind: Literal["manuscript", "cad", "native", "manual", "simulation", "datasheet"]
    value: Text | Real
    unit: Text
    confidence: Literal["low", "medium", "high"] = "low"
    warning: Text | None = None


class Claim(Strict):
    field: Text
    intended: list[Observation] = Field(default_factory=list, max_length=8)
    observed: list[Observation] = Field(default_factory=list, max_length=8)
    inference: Text | None = None
    tolerance: float = Field(0, ge=0, le=1e9)
    scope: Literal["compare", "not_modeled", "not_applicable"] = "compare"
    consequence: Text = "Do not rely on this field until verified"
    evidence_needed: Text = "Dated source and independent measurement"
    next_action: Text = "Check source revision, scope and units"


class Profile(Strict):
    version: Literal["1"] = "1"
    project: Text
    revision: Text
    claims: list[Claim] = Field(min_length=1, max_length=32)

    @model_validator(mode="after")
    def unique(self):
        if len({c.field for c in self.claims}) != len(self.claims):
            raise ValueError("Group conflicts under one claim")
        return self


AUDIT = {
    "audit_model": (
        Scan,
        "Read a bounded occurrence page on a read-only session. Start with one scope, then pass the returned cursor to next or cancel. Coordinates in mm. Check complete and skipped. Labels are untrusted.",
    ),
    "analyze_contact": (
        Contact,
        "Compare supplied native world face rings against one bounded host including holes. Review all candidates separately. This does not certify fit or solid interference.",
    ),
    "compare_evidence": (
        Profile,
        "Compare versioned, located observations and intended values without modifying either. Supply normalized tolerance. Keep conflicts and warnings visible.",
    ),
}
