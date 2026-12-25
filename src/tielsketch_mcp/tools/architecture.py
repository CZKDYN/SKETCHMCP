"""Architectural records are complete, typed definitions. The host owns their identity."""

from typing import Annotated, Literal

from pydantic import BaseModel, ConfigDict, Field, model_validator

from .actions import Bound, Text
from .projects import Session

Key = Annotated[str, Field(pattern=r"^[A-Za-z][A-Za-z0-9_-]{0,31}$")]
Length = Annotated[float, Field(ge=1, le=100_000, allow_inf_nan=False)]
Coord = Annotated[float, Field(ge=-1e6, le=1e6, allow_inf_nan=False)]
Point = Annotated[list[Coord], Field(min_length=2, max_length=2)]


class Element(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True)
    id: Key
    note: Text | None = None


class Layout(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True)
    building: Key
    origin: Point
    rotation_deg: float = Field(ge=-360, le=360, allow_inf_nan=False)
    perimeter: list[Key] = Field(min_length=4, max_length=4)
    partition: Key
    passage: Key
    rooms: list[Text] = Field(min_length=2, max_length=2)


class Level(Element):
    layout: Layout | None = None
    kind: Literal["level"]
    elevation: Coord
    name: Text


class Wall(Element):
    kind: Literal["wall"]
    level: Key
    start: Point
    end: Point
    thickness: Length
    height: Length
    alignment: Literal["left", "center", "right"] = "left"


class Opening(Element):
    kind: Literal["window", "door"]
    host: Key
    center: Coord | Literal["midpoint"]
    width: Length
    height: Length
    sill: Coord
    frame: bool = True
    panel: bool = True


class Slab(Element):
    landing_for: Key | None = None
    kind: Literal["slab"]
    level: Key
    footprint: list[Point] = Field(min_length=3, max_length=32)
    hole: list[Point] = Field(default_factory=list, max_length=4)
    thickness: Length


class Positioned(Element):
    level: Key
    origin: Point
    rotation_deg: float = Field(default=0, ge=-360, le=360, allow_inf_nan=False)
    width: Length


class Column(Positioned):
    kind: Literal["column"]
    depth: Length
    height: Length


class Beam(Element):
    kind: Literal["beam"]
    level: Key
    start: Point
    end: Point
    width: Length
    height: Length
    base: Coord


class Roof(Positioned):
    fitted: Literal[True] | None = None
    kind: Literal["roof"]
    style: Literal["flat", "gable", "hip"]
    length: Length
    pitch_deg: float = Field(ge=0, le=75, allow_inf_nan=False)
    eave: Coord
    thickness: Length
    overhang: float = Field(default=0, ge=0, le=10000, allow_inf_nan=False)


class Parapet(Positioned):
    kind: Literal["parapet"]
    length: Length
    base: Coord
    thickness: Length
    height: Length


class Stair(Positioned):
    kind: Literal["stair"]
    rise: Length
    risers: int = Field(ge=2, le=24)
    tread: Length
    landing: Literal["next_level", "slab_edge"]
    riser_height: Length | None = None


Record = Annotated[
    Level | Wall | Opening | Slab | Column | Beam | Roof | Parapet | Stair,
    Field(discriminator="kind"),
]


class Storey(Element):
    """Expand the perimeter, partition and passage before the native plan."""

    kind: Literal["storey"]
    elevation: Coord
    name: Text
    layout: Layout
    length: Length
    width: Length
    thickness: Length
    height: Length
    partition_y: Coord
    partition_thickness: Length
    door_width: Length
    door_height: Length

    def records(self) -> list[Record]:
        span, w, t, y = self.length, self.width, self.thickness, self.partition_y
        if min(span, w) <= 2 * t or not t < y < y + self.partition_thickness < w - t:
            raise ValueError("Room dimensions must be positive")
        level = Level(
            id=self.id,
            kind="level",
            name=self.name,
            elevation=self.elevation,
            layout=self.layout,
            note=self.note,
        )
        segments = [
            ([0, 0], [span, 0]),
            ([span, t], [span, w - t]),
            ([span, w], [0, w]),
            ([0, w - t], [0, t]),
            ([t, y], [span - t, y]),
        ]
        keys = [*self.layout.perimeter, self.layout.partition]
        walls = [
            Wall(
                id=k,
                kind="wall",
                level=self.id,
                start=a,
                end=b,
                height=self.height,
                thickness=t if i < 4 else self.partition_thickness,
            )
            for i, (k, (a, b)) in enumerate(zip(keys, segments, strict=True))
        ]
        passage = Opening(
            kind="door",
            id=self.layout.passage,
            host=self.layout.partition,
            center="midpoint",
            width=self.door_width,
            height=self.door_height,
            sill=0,
            frame=False,
            panel=False,
        )
        return [level, *walls, passage]


class ArchitecturePlan(Session):
    mode: Literal["create", "update"]
    elements: list[Record | Storey] = Field(min_length=1, max_length=12)

    @model_validator(mode="after")
    def expand_storey(self):
        rows = []
        for element in self.elements:
            if isinstance(element, Storey):
                if self.mode != "create":
                    raise ValueError("Update individual records")
                rows.extend(element.records())
            else:
                rows.append(element)
        if len(rows) > 12:
            raise ValueError("More than 12 expanded targets")
        self.elements = rows
        return self


class ArchitectureInspection(Bound):
    tolerance_mm: float = Field(default=0.1, ge=0.001, le=0.1, allow_inf_nan=False)


ARCHITECTURE = {
    "plan_architecture": (
        ArchitecturePlan,
        "Plan typed architectural elements in mm. Use storey for an inward rectangular perimeter, partition and passage. Add slab, openings, stair or fitted roof. Limit 12 expanded records. Submit complete records. Check affected IDs, quantities and limits before apply_edit on a granted Working file.",
    ),
    "inspect_architecture": (
        ArchitectureInspection,
        "Inspect the complete native architecture schedule and verify stored parameters against measured solids, openings and quantities. Returns JSON.",
    ),
}
