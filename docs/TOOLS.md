# Tool directory

These descriptions come from the Python registry. Access depends on the active session and the permissions granted in SketchUp. Keep real models read-only.

| Tool | Purpose |
|---|---|
| `ping` | Check the authenticated extension and measure round trip in milliseconds. |
| `get_connection_status` | Probe availability, session permission and last communication. |
| `get_sketchup_version` | Read the live SketchUp build, Ruby version and platform. |
| `get_server_info` | Read local server, Python, SDK and wire versions even when offline. |
| `get_capabilities` | List implemented tools and the commands available in the attached extension. |
| `get_active_model` | Read the current model's identity, title, local path, save status and edit context. |
| `get_model_info` | Read model summary, root counts, units, editing context and bounds in mm. |
| `get_model_units` | Read display units and precision without changing preferences. |
| `get_model_statistics` | Count root geometry, unique definitions and expanded occurrences separately. |
| `get_selected_entities` | Page through the active selection with occurrence IDs and bounds in mm. |
| `get_entity_info` | Inspect one exact occurrence in the specified active model by PID path. |
| `get_groups` | List root groups with names, paths, visibility and bounds in mm. |
| `get_components` | List root component instances and definition names in the active model. |
| `get_materials` | List material colors, opacity and texture presence. |
| `get_tags` | List tags with visibility and immediate folder information. |
| `get_scenes` | Inspect saved scenes, descriptions and cameras without activating a scene. |
| `get_camera_info` | Read the current camera in mm with field of view in degrees when applicable. |
| `get_model_bounds` | Read the model bounding box, center and extents in millimeters. |
| `get_model_hierarchy` | Page through group/component occurrences depth-first with bounded nesting. |
| `get_diagnostics` | Read runtime, redacted connection health and recent command timings. |
| `create_geometry` | Create isolated native primitives or Push/Pull a face. Placement by origin, normal and rotation. create_point(placement?) create_line(start end placement?) create_polyline(points closed? placement?) create_arc(radius angle start_angle? segments? placement?) create_circle(radius? diameter? segments? face? placement?) create_rectangle(width depth placement?) create_polygon(points? radius? segments? placement?) create_face(points placement?) create_box(width depth height placement?) create_cylinder(radius? diameter? height segments? placement?) create_cone(radius top_radius? height segments? placement?) create_sphere(radius segments? placement?) create_prism(points height placement?) create_extrusion(points distance placement?) create_sweep(profile points placement?) create_pipe(diameter thickness length segments? placement?) create_hollow_box(width height thickness length placement?) push_pull_face(target distance expected_mm? tolerance_mm?) |
| `transform_geometry` | Move, rotate, scale, resize, mirror, copy or array occurrences. Counts include source. move_entity(target space? expected_mm? tolerance_mm? offset? position?) rotate_entity(target space? expected_mm? tolerance_mm? axis angle pivot?) scale_entity(target space? expected_mm? tolerance_mm? factors pivot?) resize_entity(target dimensions pivot? tolerance_mm?) copy_entity(target space? independent? name? offset? angle? axis? pivot?) mirror_entity(target space? expected_mm? tolerance_mm? normal pivot?) align_entities(targets axis_index edge) distribute_entities(targets axis_index distribution gap? length?) create_linear_array(target space? independent? name? quantity direction spacing) create_rectangular_array(target space? independent? name? rows columns row_spacing column_spacing row_axis? column_axis?) create_radial_array(target space? independent? name? quantity center axis radius angle? orient?) transform_entities(targets offset? angle? axis? factors? pivot? space?) |
| `manage_entities` | Groups, component instances, visibility, selection and TielSketch attributes. create_group(origin? normal? x_axis? rotation? parent? space? name? material? tag? attributes?) create_component(name origin? normal? x_axis? rotation? parent? space? material? tag? attributes?) group_entities(targets name?) ungroup_entities(target) rename_entity(target name) create_component_instance(target offset? name? space?) convert_group_to_component(target name) make_unique(target) lock_entity(target) unlock_entity(target) hide_entity(target) show_entity(target) select_entities(targets) clear_selection() set_entity_attributes(target attributes) update_entity_attributes(target attributes) |
| `manage_materials` | Create or explicitly edit material definitions, or assign by occurrence or face side. create_material(name color opacity?) apply_material(target material side?) change_material_color(material color) set_material_opacity(material opacity) remove_material_assignment(target side?) |
| `manage_tags` | Create or organize tags and folders. Assign to containers only. create_tag(name folder?) assign_tag(target tag) rename_tag(tag name) set_tag_visibility(tag visible) create_tag_folder(name) organize_entities(targets tag) |
| `inspect_properties` | Inspect occurrence metadata, material inheritance and material or tag usage. get_entity_attributes(target) get_entity_material(target) list_material_usage(material) get_tag_entities(tag) |
| `measure_geometry` | Measure native geometry in world mm, m² and m³. Collision tests use bounds only. measure_face_area(target) measure_surface_area(target) measure_volume(target) measure_perimeter(target) measure_height(target) measure_slope(target) get_face_normal(target) get_face_vertices(target) get_entity_center(target) get_world_coordinates(target) get_entity_dimensions(target) get_bounding_box(target) check_solid(target) validate_geometry(target) verify_dimensions(target expected_mm tolerance_mm?) check_intersections(target other) check_clearance(target other clearance_mm?) measure_distance(start end space? target?) measure_angle(vector_a vector_b space? target?) |
| `delete_entity` | Delete one selected root container after separate one-use native authorization. delete_entity(target) |
| `execute_modeling_batch` | One atomic edit. Use alias=base then target=$base. Use the individual tool signatures. |
| `save_test_model` | Finish a locally started disposable run at a new private SKP path. Ends editing. |
| `get_operation_status` | Check a prior operation ID before reconciling any lost edit reply. |
| `get_camera_state` | Read camera, device and logical viewport, target bounds and projected points. No capture. |
| `control_camera` | Explicitly change the live view or snapshot/restore it. Requires the native camera grant. No scene updates. |
| `capture_viewport` | Return a native SketchUp viewport image. Use view=fit for framed previews. Current preserves camera. Target entity by full paths. |
| `inspect_visual` | Collect up to six native views, projected bounds, optional measurements and a labeled contact sheet. Restores camera by default. |
| `verify_model_state` | Verify occurrence geometry, origin, X direction, spacing, tag, material, visibility and bounds. Count roots or direct children. |
| `find_occurrences` | Search full occurrences by selection, paths, name, definition, tag, paint and world region. Inspect constraints and fingerprint before planning. |
| `plan_edit` | Preview one bound occurrence change using its current fingerprint. Specify protected paths. No geometry change. |
| `apply_edit` | Apply an unexpired plan to the authorized working file once. Verify revision status and never replay. |
| `manage_project` | Enroll the active SKP, open only verified versions, list, compare, restore, checkpoint or recover. Never closes dirty models. |
| `plan_architecture` | Plan typed architectural elements in mm. Use storey for an inward rectangular perimeter, partition and passage. Add slab, openings, stair or fitted roof. Limit 12 expanded records. Submit complete records. Check affected IDs, quantities and limits before apply_edit on a granted Working file. |
| `inspect_architecture` | Inspect the complete native architecture schedule and verify stored parameters against measured solids, openings and quantities. Returns JSON. |
| `audit_model` | Read a bounded occurrence page on a read-only session. Start with one scope, then pass the returned cursor to next or cancel. Coordinates in mm. Check complete and skipped. Labels are untrusted. |
| `analyze_contact` | Compare supplied native world face rings against one bounded host including holes. Review all candidates separately. This does not certify fit or solid interference. |
| `compare_evidence` | Compare versioned, located observations and intended values without modifying either. Supply normalized tolerance. Keep conflicts and warnings visible. |
| `plan_electrical_layout` | Conceptual layout on one measured planar host. Local millimetres. Check supplied exclusions, repeated PV, lights, equipment and orthogonal conduit runs. No edits. Review warnings and fingerprint. |
| `prepare_electrical_layout` | Recheck a reviewed layout fingerprint and exact live face loops, session and visibility. Return bounded create-only batch steps for separate review. No edits or grants. |
