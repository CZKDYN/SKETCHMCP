"""Small typed surface for explicit camera commands and transient inspection."""

from typing import Annotated, Literal

from pydantic import Field, model_validator

from .actions import ID, Bound, Real, Strict, Vector

RESOLUTIONS = {
    "thumbnail": (640, 360),
    "fast": (960, 540),
    "standard": (1280, 720),
    "high": (1920, 1080),
    "detailed": (2560, 1440),
    "presentation": (3840, 2160),
}
PRESETS = {
    "quick": ["isometric"],
    "standard": ["top", "front", "isometric"],
    "full": ["top", "front", "rear", "left", "right", "isometric"],
    "rooftop": ["top", "front_left", "rear_right"],
    "equipment": ["front", "right", "isometric", "detail"],
}
View = Literal[
    "current",
    "fit",
    "top",
    "bottom",
    "front",
    "rear",
    "left",
    "right",
    "isometric",
    "front_left",
    "front_right",
    "rear_left",
    "rear_right",
    "detail",
    "custom",
]
Path = Annotated[str, Field(pattern=r"^[1-9][0-9]{0,18}(\.[1-9][0-9]{0,18}){0,31}$")]
Dimension = Annotated[int, Field(ge=128, le=4096)]
Degree = Annotated[Real, Field(ge=1, le=120)]
Positive = Annotated[Real, Field(gt=0.1, le=1e9)]


class Scope(Bound):
    target: Literal["model", "selection", "entity", "entities", "region"] = "model"
    paths: list[Path] = Field(default_factory=list, max_length=24)
    region_mm: list[Vector] | None = Field(None, min_length=2, max_length=2)
    points_mm: list[Vector] = Field(default_factory=list, max_length=32)
    include_measurements: bool = True

    @model_validator(mode="after")
    def scope(self):
        if (
            self.target == "entity"
            and len(self.paths) != 1
            or self.target == "entities"
            and not self.paths
            or self.target not in {"entity", "entities"}
            and self.paths
            or len(self.paths) != len(set(self.paths))
            or (self.target == "region") != (self.region_mm is not None)
        ):
            raise ValueError("target and bounds disagree")
        if self.region_mm:
            a, b = self.region_mm
            if a == b or any(x > y for x, y in zip(a, b)):
                raise ValueError("inverted bounds")
        return self


class Camera(Scope):
    session_id: ID
    projection: Literal["parallel", "perspective"] | None = None
    margin_percent: Real = Field(10, ge=0, le=40)
    fov_deg: Degree | None = None
    height_mm: Positive | None = None
    eye_mm: Vector | None = None
    target_mm: Vector | None = None
    up: Vector | None = None

    def check_view(self, names):
        if "custom" in names and (
            self.eye_mm is None
            or self.up is None
            or self.target_mm is None
            or self.eye_mm == self.target_mm
        ):
            raise ValueError("custom camera requires eye, target and up")
        return self


class Control(Camera):
    action: Literal[
        "capture_camera_state",
        "restore_camera",
        "set_camera",
        "set_standard_view",
        "set_isometric_view",
        "set_projection",
        "zoom_extents",
        "zoom_selection",
        "focus_entity",
        "orbit_camera",
        "pan_camera",
        "set_camera_distance",
    ]
    view: View | None = None
    snapshot_id: ID | None = None
    distance_mm: Positive | None = None
    offset_mm: Vector | None = None
    horizontal_deg: Real = Field(0, ge=-360, le=360)
    vertical_deg: Real = Field(0, ge=-89, le=89)

    @model_validator(mode="after")
    def options(self):
        required = {
            "restore_camera": self.snapshot_id,
            "set_projection": self.projection,
            "pan_camera": self.offset_mm,
            "set_camera_distance": self.distance_mm,
            "set_standard_view": self.view
            in ("front", "rear", "left", "right", "top", "bottom"),
            "set_isometric_view": self.view
            in ("front_left", "front_right", "rear_left", "rear_right", "isometric"),
            "focus_entity": self.target in ("entity", "entities"),
        }
        if not required.get(self.action, True):
            raise ValueError("missing controls")
        if self.action == "set_camera":
            self.check_view(["custom"])
        return self


class Capture(Camera):
    resolution: Literal[tuple(RESOLUTIONS)] = "fast"
    width: Dimension | None = None
    height: Dimension | None = None
    format: Literal["PNG", "JPEG"] = "PNG"
    quality: int = Field(92, ge=1, le=100)
    antialias: bool | None = None
    transparent: bool = False
    profile: Literal["draft", "inspection", "presentation"] = "inspection"
    preserve_camera: bool = True
    require_framed: bool = False
    delivery: Literal["IMAGE", "FILE", "BOTH", "METADATA"] = "IMAGE"
    max_image_bytes: int = Field(4_194_304, ge=16384, le=16_777_216)
    filename: str = Field("viewport", pattern="^[a-zA-Z][a-zA-Z0-9_-]{0,30}$")
    album: Literal["captures", "reports"] = "captures"
    operation_id: ID | None = None

    @model_validator(mode="after")
    def options(self):
        if (
            (self.width is None) != (self.height is None)
            or self.transparent
            and self.format != "PNG"
        ):
            raise ValueError("invalid raster options")
        w, h = (self.width, self.height) if self.width else RESOLUTIONS[self.resolution]
        if w * h > 8_847_360:
            raise ValueError("too large")
        if isinstance(self, Viewport):
            self.check_view([self.view])
        else:
            views = self.views or PRESETS[self.preset]
            self.check_view(views)
            if (
                len(views) * w * h > 16_588_800
                or len(views) != len(set(views))
                or self.contact_sheet
                and len(views) not in (2, 3, 4, 6)
            ):
                raise ValueError("reduce or revise views")
        return self


class Viewport(Capture):
    view: View = "current"


class Inspection(Capture):
    views: list[View] | None = Field(None, min_length=1, max_length=6)
    preset: Literal[tuple(PRESETS)] = "standard"
    contact_sheet: bool = False


class Check(Strict):
    property: Literal[
        "entity_count",
        "component_count",
        "model_bounds_mm",
        "dimensions_mm",
        "position_mm",
        "orientation_x",
        "material",
        "visible",
        "spacing_mm",
        "alignment_mm",
        "clearance_mm",
        "solid",
        "tag",
        "color",
    ]
    path: Path | None = None
    other: Path | None = None
    axis: Literal["x", "y", "z"] = "x"
    expected: Real | str | bool | list[Real] = Field(
        description="Vectors use XYZ. Bounds use min XYZ then max XYZ. Color uses #RRGGBB. Use empty string for no direct material."
    )
    tolerance: Real = Field(0.1, ge=0, le=1e6)

    @model_validator(mode="after")
    def types_and_scope(self):
        if self.property in ("entity_count", "component_count", "model_bounds_mm"):
            if (self.path and self.property == "model_bounds_mm") or self.other:
                raise ValueError("invalid count scope")
        elif not self.path:
            raise ValueError("supply a path")
        if (self.property in ("spacing_mm", "alignment_mm", "clearance_mm")) != (
            self.other is not None
        ):
            raise ValueError("check paired paths")
        if self.property in (
            "dimensions_mm",
            "position_mm",
            "orientation_x",
            "model_bounds_mm",
        ):
            if not isinstance(self.expected, list) or len(self.expected) != (
                6 if self.property == "model_bounds_mm" else 3
            ):
                raise ValueError("vector shape")
        elif self.property in ("material", "tag", "color"):
            if not isinstance(self.expected, str):
                raise ValueError("text required")
        elif self.property in ("solid", "visible"):
            if type(self.expected) is not bool:
                raise ValueError("boolean required")
        elif type(self.expected) not in (int, float):
            raise ValueError("number required")
        return self


class Verification(Bound):
    checks: list[Check] = Field(min_length=1, max_length=48)


VISUAL = {
    "get_camera_state": (
        Scope,
        "Read camera, device and logical viewport, target bounds and projected points. No capture.",
    ),
    "control_camera": (
        Control,
        "Explicitly change the live view or snapshot/restore it. Requires the native camera grant. No scene updates.",
    ),
    "capture_viewport": (
        Viewport,
        "Return a native SketchUp viewport image. Use view=fit for framed previews. Current preserves camera. Target entity by full paths.",
    ),
    "inspect_visual": (
        Inspection,
        "Collect up to six native views, projected bounds, optional measurements and a labeled contact sheet. Restores camera by default.",
    ),
    "verify_model_state": (
        Verification,
        "Verify occurrence geometry, origin, X direction, spacing, tag, material, visibility and bounds. Count roots or direct children.",
    ),
}
