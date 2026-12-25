"""Bounded plane-relative electrical proposals. No new write grammar."""

from typing import Annotated, Literal

from pydantic import Field, model_validator

from .actions import Vector
from .audit import Strict, Surface
from .projects import Session

Key = Annotated[str, Field(pattern=r"^[A-Za-z][A-Za-z0-9_-]{0,23}$")]
Distance = Annotated[float, Field(ge=0, le=1e6)]
Size = Annotated[float, Field(ge=1, le=1e6)]
Point = Annotated[
    list[Annotated[float, Field(ge=-1e6, le=1e6)]], Field(min_length=2, max_length=2)
]
Count = Annotated[int, Field(ge=1, le=80)]


class Exclusion(Strict):
    id: Key
    kind: Literal["access", "obstacle", "shade", "equipment", "other"]
    outline_mm: list[Point] = Field(min_length=3, max_length=64)
    clearance_mm: Distance


class Pattern(Strict):
    id: Key
    kind: Literal["module", "light", "equipment"]
    corner_mm: Point
    width_mm: Size
    depth_mm: Size
    height_mm: Size
    lift_mm: Distance
    rotation_deg: float = Field(default=0.0, ge=-360, le=360)
    rows: Count = 1
    columns: Count = 1
    column_gap_mm: Distance | None = None
    row_gap_mm: Distance | None = None

    @model_validator(mode="after")
    def has_pitch(self):
        if (self.rows > 1 and self.row_gap_mm is None) or (
            self.columns > 1 and self.column_gap_mm is None
        ):
            raise ValueError("Supply pitch gaps for repeated items")
        return self


class Port(Strict):
    id: Key
    item: str = Field(
        pattern=r"^[A-Za-z][A-Za-z0-9_-]{0,23}\.[1-9][0-9]?\.[1-9][0-9]?$"
    )
    side: Literal["left", "right", "top", "bottom"]
    offset_mm: Distance


class Route(Strict):
    id: Key
    start_port: Key
    end_port: Key
    via_mm: list[Point] = Field(default_factory=list, max_length=10)
    elevation_mm: Distance
    diameter_mm: Size
    bend_radius_mm: Size
    clearance_mm: Distance


class Layout(Strict):
    host: Surface
    origin_mm: Vector
    x_axis: Vector
    north_xy: Point | None = None
    host_confirmed: bool = False
    obstacles_reviewed: bool = False
    setback_mm: Distance | None = None
    min_gap_mm: Distance | None = None
    min_light_spacing_mm: Distance | None = None
    exclusions: list[Exclusion] = Field(default_factory=list, max_length=16)
    patterns: list[Pattern] = Field(min_length=1, max_length=20)
    ports: list[Port] = Field(default_factory=list, max_length=32)
    routes: list[Route] = Field(default_factory=list, max_length=8)

    @model_validator(mode="after")
    def budget(self):
        if sum(x.rows * x.columns for x in self.patterns) > 80:
            raise ValueError("At most 80 placed items")
        for entries in (self.patterns, self.exclusions, self.ports, self.routes):
            if len({x.id.casefold() for x in entries}) != len(entries):
                raise ValueError("Repeated identifier")
        return self


class Prepare(Session):
    layout: Layout
    fingerprint: str = Field(pattern="^[a-f0-9]{64}$")


ELECTRICAL = {
    "plan_electrical_layout": (
        Layout,
        "Conceptual layout on one measured planar host. Local millimetres. Check supplied exclusions, repeated PV, lights, equipment and orthogonal conduit runs. No edits. Review warnings and fingerprint.",
    ),
    "prepare_electrical_layout": (
        Prepare,
        "Recheck a reviewed layout fingerprint and exact live face loops, session and visibility. Return bounded create-only batch steps for separate review. No edits or grants.",
    ),
}
