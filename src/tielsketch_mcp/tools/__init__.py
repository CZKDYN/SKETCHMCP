"""One strict schema for each member of the public tool registry."""

from typing import Annotated

from pydantic import BaseModel, ConfigDict, Field

from .actions import MODELING
from .architecture import ARCHITECTURE
from .audit import AUDIT
from .electrical import ELECTRICAL
from .projects import PROJECTS
from .visual import VISUAL

ID = Annotated[str, Field(pattern="^[0-9a-f]{32}$")]


class Empty(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True)


class Target(Empty):
    instance_id: ID | None = Field(
        None, description="Explicit SketchUp instance from discovery."
    )


class Model(Target):
    model_id: ID | None = Field(
        None, description="Guard against switching the active model."
    )
    revision: int | None = Field(
        None, ge=0, description="Expected model revision from a previous read."
    )


class Page(Model):
    offset: int = Field(
        0, ge=0, le=100000, description="Zero-based offset within this collection."
    )
    limit: int = Field(25, ge=1, le=100, description="Maximum returned items.")


class Hierarchy(Page):
    depth: int = Field(
        3, ge=1, le=8, description="Maximum nesting levels, including root instances."
    )


class Entity(Model):
    model_id: ID
    persistent_id: str = Field(
        pattern=r"^[1-9][0-9]{0,18}$", description="Leaf PID as a decimal string."
    )
    instance_path: str = Field(
        pattern=r"^[1-9][0-9]{0,18}(\.[1-9][0-9]{0,18}){0,31}$",
        description="Root-to-leaf SketchUp persistent ID path, including the leaf.",
    )


TOOLS = {
    "ping": (
        Target,
        "Check the authenticated extension and measure round trip in milliseconds.",
    ),
    "get_connection_status": (
        Target,
        "Probe availability, session permission and last communication.",
    ),
    "get_sketchup_version": (
        Target,
        "Read the live SketchUp build, Ruby version and platform.",
    ),
    "get_server_info": (
        Empty,
        "Read local server, Python, SDK and wire versions even when offline.",
    ),
    "get_capabilities": (
        Target,
        "List implemented tools and the commands available in the attached extension.",
    ),
    "get_active_model": (
        Target,
        "Read the current model's identity, title, local path, save status and edit context.",
    ),
    "get_model_info": (
        Model,
        "Read model summary, root counts, units, editing context and bounds in mm.",
    ),
    "get_model_units": (
        Model,
        "Read display units and precision without changing preferences.",
    ),
    "get_model_statistics": (
        Model,
        "Count root geometry, unique definitions and expanded occurrences separately.",
    ),
    "get_selected_entities": (
        Page,
        "Page through the active selection with occurrence IDs and bounds in mm.",
    ),
    "get_entity_info": (
        Entity,
        "Inspect one exact occurrence in the specified active model by PID path.",
    ),
    "get_groups": (
        Page,
        "List root groups with names, paths, visibility and bounds in mm.",
    ),
    "get_components": (
        Page,
        "List root component instances and definition names in the active model.",
    ),
    "get_materials": (Page, "List material colors, opacity and texture presence."),
    "get_tags": (Page, "List tags with visibility and immediate folder information."),
    "get_scenes": (
        Page,
        "Inspect saved scenes, descriptions and cameras without activating a scene.",
    ),
    "get_camera_info": (
        Model,
        "Read the current camera in mm with field of view in degrees when applicable.",
    ),
    "get_model_bounds": (
        Model,
        "Read the model bounding box, center and extents in millimeters.",
    ),
    "get_model_hierarchy": (
        Hierarchy,
        "Page through group/component occurrences depth-first with bounded nesting.",
    ),
    "get_diagnostics": (
        Target,
        "Read runtime, redacted connection health and recent command timings.",
    ),
}
LEGACY = tuple(TOOLS)
TOOLS.update(MODELING)
TOOLS.update(VISUAL)
TOOLS.update(PROJECTS)

TOOLS.update(ARCHITECTURE)
TOOLS.update(AUDIT)
TOOLS.update(ELECTRICAL)
