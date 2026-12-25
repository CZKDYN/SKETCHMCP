"""One action grammar drives discovery, validation, Ruby's allowlist and docs.

A trailing ? marks an optional key. The wire uses ordinary JSON numbers.
"""

import math
from typing import Annotated, Literal

from pydantic import BaseModel, ConfigDict, Field, create_model, model_validator

ID = Annotated[str, Field(pattern="^[0-9a-f]{32}$")]
Text = Annotated[str, Field(min_length=1, max_length=128, pattern=r"^[^\x00-\x1f]+$")]
Ref = Annotated[
    str,
    Field(pattern=r"^(?:[1-9]\d{0,18}(?:\.[1-9]\d{0,18}){0,31}|\$[a-zA-Z]\w{0,31})$"),
]
Real = Annotated[float, Field(ge=-1e12, le=1e12, allow_inf_nan=False)]
Positive = Annotated[Real, Field(gt=0)]
Vector = Annotated[list[Real], Field(min_length=3, max_length=3)]
Points = Annotated[list[Vector], Field(min_length=2, max_length=128)]
Count = Annotated[int, Field(ge=1, le=100)]
Attrs = Annotated[dict[Text, Text | Real | bool], Field(min_length=1, max_length=32)]

TYPES = {
    "name material tag folder": Text,
    "target parent other": Ref,
    "targets": Annotated[list[Ref], Field(min_length=1, max_length=100)],
    "unit": Literal["mm", "cm", "m", "in", "ft"],
    "angle_unit": Literal["deg", "rad"],
    "space": Literal["world", "parent", "local", "active"],
    "axis_index": Literal["x", "y", "z"],
    "edge": Literal["min", "max", "center"],
    "side": Literal["front", "back", "both"],
    "origin normal x_axis start end offset pivot axis direction row_axis column_axis center position vector_a vector_b": Vector,
    "points profile": Points,
    "width depth height radius diameter length thickness spacing row_spacing column_spacing": Positive,
    "top_radius gap tolerance_mm clearance_mm": Annotated[Real, Field(ge=0)],
    "angle rotation start_angle distance": Real,
    "expected_mm": Vector,
    "factors": Positive | Vector,
    "dimensions": Vector,
    "segments": Annotated[int, Field(ge=3, le=192)],
    "rows columns quantity": Count,
    "closed face orient independent visible detail": bool,
    "alias": Annotated[str, Field(pattern=r"^[a-zA-Z][a-zA-Z0-9_]{0,31}$")],
    "attributes": Attrs,
    "color": Annotated[str, Field(pattern="^#[a-fA-F0-9]{6}$")]
    | Annotated[
        list[Annotated[int, Field(ge=0, le=255)]], Field(min_length=3, max_length=3)
    ],
    "opacity": Annotated[Real, Field(ge=0, le=1)],
    "distribution": Literal["centers", "equal_gaps", "gap", "overall"],
}
FIELDS = {key: tp for keys, tp in TYPES.items() for key in keys.split()}
PLACE = "origin? normal? x_axis? rotation? parent? space? name? material? tag? attributes? expected_mm? tolerance_mm?"
MOVE = "target space? expected_mm? tolerance_mm?"
COPY = "target space? independent? name?"
ACTIONS = {}


def family(tool: str, spec: dict[str, str]) -> None:
    for action, keys in spec.items():
        ACTIONS[action] = {"tool": tool, "fields": keys.split()}


family(
    "create_geometry",
    {
        "create_point": "",
        "create_line": "start end",
        "create_polyline": "points closed?",
        "create_arc": "radius angle start_angle? segments?",
        "create_circle": "radius? diameter? segments? face?",
        "create_rectangle": "width depth",
        "create_polygon": "points? radius? segments?",
        "create_face": "points",
        "create_box": "width depth height",
        "create_cylinder": "radius? diameter? height segments?",
        "create_cone": "radius top_radius? height segments?",
        "create_sphere": "radius segments?",
        "create_prism": "points height",
        "create_extrusion": "points distance",
        "create_sweep": "profile points",
        "create_pipe": "diameter thickness length segments?",
        "create_hollow_box": "width height thickness length",
    },
)
for entry in ACTIONS.values():
    entry["fields"].extend(PLACE.split())
family(
    "create_geometry", {"push_pull_face": "target distance expected_mm? tolerance_mm?"}
)
family(
    "transform_geometry",
    {
        "move_entity": MOVE + " offset? position?",
        "rotate_entity": MOVE + " axis angle pivot?",
        "scale_entity": MOVE + " factors pivot?",
        "resize_entity": "target dimensions pivot? tolerance_mm?",
        "copy_entity": COPY + " offset? angle? axis? pivot?",
        "mirror_entity": MOVE + " normal pivot?",
        "align_entities": "targets axis_index edge",
        "distribute_entities": "targets axis_index distribution gap? length?",
        "create_linear_array": COPY + " quantity direction spacing",
        "create_rectangular_array": COPY
        + " rows columns row_spacing column_spacing row_axis? column_axis?",
        "create_radial_array": COPY + " quantity center axis radius angle? orient?",
        "transform_entities": "targets offset? angle? axis? factors? pivot? space?",
    },
)
family(
    "manage_entities",
    {
        "create_group": PLACE.split(" expected_mm")[0],
        "create_component": "name "
        + PLACE.split(" expected_mm")[0].replace("name? ", ""),
        "group_entities": "targets name?",
        "ungroup_entities": "target",
        "rename_entity": "target name",
        "create_component_instance": "target offset? name? space?",
        "convert_group_to_component": "target name",
        "make_unique": "target",
        "lock_entity": "target",
        "unlock_entity": "target",
        "hide_entity": "target",
        "show_entity": "target",
        "select_entities": "targets",
        "clear_selection": "",
        "set_entity_attributes": "target attributes",
        "update_entity_attributes": "target attributes",
    },
)
family(
    "manage_materials",
    {
        "create_material": "name color opacity?",
        "apply_material": "target material side?",
        "change_material_color": "material color",
        "set_material_opacity": "material opacity",
        "remove_material_assignment": "target side?",
    },
)
family(
    "manage_tags",
    {
        "create_tag": "name folder?",
        "assign_tag": "target tag",
        "rename_tag": "tag name",
        "set_tag_visibility": "tag visible",
        "create_tag_folder": "name",
        "organize_entities": "targets tag",
    },
)
family(
    "inspect_properties",
    {
        "get_entity_attributes": "target",
        "get_entity_material": "target",
        "list_material_usage": "material",
        "get_tag_entities": "tag",
    },
)
family(
    "measure_geometry",
    {
        **dict.fromkeys(
            [
                "measure_face_area",
                "measure_surface_area",
                "measure_volume",
                "measure_perimeter",
                "measure_height",
                "measure_slope",
                "get_face_normal",
                "get_face_vertices",
                "get_entity_center",
                "get_world_coordinates",
                "get_entity_dimensions",
                "get_bounding_box",
                "check_solid",
                "validate_geometry",
            ],
            "target",
        ),
        "verify_dimensions": "target expected_mm tolerance_mm?",
        "check_intersections": "target other",
        "check_clearance": "target other clearance_mm?",
        "measure_distance": "start end space? target?",
        "measure_angle": "vector_a vector_b space? target?",
    },
)
family("delete_entity", {"delete_entity": "target"})
READS = {"inspect_properties", "measure_geometry", "get_operation_status"}
SINGLE = {"delete_entity", "select_entities", "clear_selection"}
BATCH = [
    a for a, spec in ACTIONS.items() if a not in SINGLE and spec["tool"] not in READS
]
DESCRIPTIONS = {
    "create_geometry": "Create isolated native primitives or Push/Pull a face. Placement by origin, normal and rotation.",
    "transform_geometry": "Move, rotate, scale, resize, mirror, copy or array occurrences. Counts include source.",
    "manage_entities": "Groups, component instances, visibility, selection and TielSketch attributes.",
    "manage_materials": "Create or explicitly edit material definitions, or assign by occurrence or face side.",
    "manage_tags": "Create or organize tags and folders. Assign to containers only.",
    "inspect_properties": "Inspect occurrence metadata, material inheritance and material or tag usage.",
    "measure_geometry": "Measure native geometry in world mm, m² and m³. Collision tests use bounds only.",
    "delete_entity": "Delete one selected root container after separate one-use native authorization.",
}


class Bound(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True)
    instance_id: ID
    model_id: ID
    revision: int = Field(ge=0)


class Edit(Bound):
    session_id: ID
    operation_id: ID = Field(
        description="New UUID hex without hyphens. Never retry a lost edit."
    )


class Status(Bound):
    operation_id: ID


def validate_action(self):
    args = self.model_dump(exclude_none=True)
    action = args["action"]
    spec = ACTIONS[action]["fields"]
    keys = (
        self.model_fields_set
        - set(Edit.model_fields)
        - {"action", "detail", "alias", "angle_unit", "unit"}
    )
    if not keys <= {k.rstrip("?") for k in spec} or any(
        k not in args for k in spec if not k.endswith("?")
    ):
        raise ValueError("wrong fields")
    if action in ("create_cylinder", "create_circle", "create_polygon", "move_entity"):
        pair = {
            "move_entity": ("offset", "position"),
            "create_polygon": ("points", "radius"),
        }.get(action, ("radius", "diameter"))
        if sum(k in args for k in pair) != 1:
            raise ValueError("choose one")
    for k in (
        "normal",
        "x_axis",
        "direction",
        "row_axis",
        "column_axis",
        "axis",
        "vector_a",
        "vector_b",
    ):
        if k in args and math.hypot(*args[k]) < 1e-12:
            raise ValueError("zero vector")
    if isinstance(args.get("factors"), list) and min(args["factors"]) <= 0:
        raise ValueError("use mirror explicitly")
    if "points" in args and len(set(map(tuple, args["points"]))) != len(args["points"]):
        raise ValueError("duplicate points")
    return self


def schema(tool, actions, base):
    keys = {s.rstrip("?") for a in actions for s in ACTIONS[a]["fields"]}
    keys.update(("unit", "angle_unit"))
    if tool != "Step":
        keys.add("detail")
    else:
        keys.add("alias")
    fields = {k: (FIELDS[k], None) for k in sorted(keys)}
    return create_model(
        tool,
        __base__=base,
        __validators__={"check_fields": model_validator(mode="after")(validate_action)},
        action=(
            Literal[tuple(actions)],
            "delete_entity" if tool == "delete_entity" else ...,
        ),
        **fields,
    )


class Strict(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True)


Step = schema("Step", BATCH, Strict)


class Batch(Edit):
    atomic: Literal[True] = True
    detail: bool = False
    operations: list[Step] = Field(min_length=1, max_length=100)


def signature(action):
    return (
        action
        + "("
        + " ".join(ACTIONS[action]["fields"]).replace(PLACE, "placement?")
        + ")"
    )


MODELING = {}
for tool, doc in DESCRIPTIONS.items():
    actions = [a for a, d in ACTIONS.items() if d["tool"] == tool]
    MODELING[tool] = (
        schema(tool, actions, Bound if tool in READS else Edit),
        doc + " " + " ".join(map(signature, actions)),
    )
MODELING.update(
    execute_modeling_batch=(
        Batch,
        "One atomic edit. Use alias=base then target=$base. Use the individual tool signatures.",
    ),
    save_test_model=(
        Edit,
        "Finish a locally started disposable run at a new private SKP path. Ends editing.",
    ),
    get_operation_status=(
        Status,
        "Check a prior operation ID before reconciling any lost edit reply.",
    ),
)
WRITES = set(MODELING) - READS
