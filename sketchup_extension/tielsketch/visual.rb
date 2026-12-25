# frozen_string_literal: true

module TielSketch
  # Exists only for the authenticated client that received native approval.
  class VisualGrant
    attr_reader :session, :snapshots
    def initialize(session, model)
      @session, @model, @path = session, model, model.path
      @snapshots = {}
    end

    def valid?(session, model)
      session == @session && model.equal?(@model) && model.path == @path
    end
  end

  class Visual < Engine
    include Verification
    COMMANDS = %w[get_camera_state capture_viewport control_camera verify_model_state].freeze
    SCOPE = %w[model_id revision target paths region_mm points_mm include_measurements].freeze
    CAMERA = %w[session_id view projection fov_deg margin_percent height_mm eye_mm target_mm up].freeze
    EXPORT = %w[capture_id width height quality format transparent antialias preserve_camera require_framed].freeze
    CONTROL = %w[action snapshot_id distance_mm offset_mm horizontal_deg vertical_deg].freeze
    ACTIONS = %w[capture_camera_state restore_camera set_camera set_standard_view set_isometric_view
                 set_projection zoom_extents zoom_selection focus_entity orbit_camera pan_camera
                 set_camera_distance].freeze

    def initialize(model, params, grant)
      super(model, params.to_h)
      @reading = true
      @a = {}
      @grant = grant
      @rig = CameraRig.new(model.active_view)
    end

    def validate_visual(command)
      p = @params
      keys = SCOPE
      if command == 'control_camera'
        keys += CAMERA + CONTROL
        check(ACTIONS.include?(p['action']), 'INVALID_ARGUMENT')
      elsif command == 'capture_viewport'
        keys += CAMERA + EXPORT
        Capture.validate(p)
      end
      check((p.keys - keys).empty?, 'INVALID_ARGUMENT')
      check(%w[model entity entities region selection].include?(p['target']), 'INVALID_ARGUMENT')
      check(p['paths'].is_a?(Array) && p['paths'].size <= 24 &&
            p['paths'].all? { |s| s.is_a?(String) && Dispatcher::PATH.match?(s) }, 'INVALID_ARGUMENT')
      check(p['points_mm'].is_a?(Array) && p['points_mm'].size <= 32, 'INVALID_ARGUMENT')
      if p['target'] == 'region'
        check(p['region_mm'].is_a?(Array) && p['region_mm'].size == 2, 'INVALID_ARGUMENT')
      else
        check(!p.key?('region_mm'), 'INVALID_ARGUMENT')
      end
      coords = p['points_mm'] + p.fetch('region_mm', []) + p.values_at('eye_mm', 'target_mm', 'up', 'offset_mm').compact
      check(coords.all? { |v| valid_field('origin', v) && v.all? { |x| x.abs <= 1e9 } }, 'BAD_CAMERA')
      { 'horizontal_deg' => -360..360, 'vertical_deg' => -89..89, 'margin_percent' => 0..40,
        'height_mm' => 0.1..1e9, 'distance_mm' => 0.1..1e9, 'fov_deg' => 1..120 }.each do |key, range|
        check(range.cover?(number(p[key])), 'BAD_CAMERA') if p.key?(key)
      end
      check(%w[perspective parallel].include?(p.fetch('projection', 'parallel')), 'BAD_CAMERA')
      %w[include_measurements preserve_camera require_framed].each do |key|
        check([true, false].include?(p[key]), 'INVALID_ARGUMENT') if p.key?(key)
      end
      if p['view'] || command == 'capture_viewport'
        check((Lens::VIEWS.keys + %w[current custom fit]).include?(p['view']), 'BAD_CAMERA')
      end
    end

    def visible_item?(e)
      return false if e.hidden? || !e.layer.visible?
      folder = e.layer.folder
      while folder
        return false unless folder.visible?
        folder = folder.folder
      end
      true
    end

    def addresses
      case @params['target']
      when 'model', 'region' then []
      when 'selection'
        check(@m.selection.length.between?(1, 24), 'ENTITY_NOT_FOUND')
        @m.selection.map { |e| [e] }
      else
        check(!@params['paths'].empty?, 'ENTITY_NOT_FOUND')
        @params['paths'].map { |key| resolve(key, edit: false) }
      end
    end

    def target_info
      check(!@m.active_path, 'EDIT_CONTEXT')
      box = Geom::BoundingBox.new
      items = addresses
      warnings = []
      measures = []
      if @params['target'] == 'model'
        @m.entities.each do |e|
          visit
          box.add(e.bounds) if visible_item?(e) && e.bounds.valid?
        end
      elsif @params['target'] == 'region'
        pts = @params['region_mm']
        check(pts.first.zip(pts.last).all? { |a, b| a <= b } && pts.first != pts.last, 'INVALID_ARGUMENT')
        pts.each { |pt| box.add(at(coord(pt))) }
      else
        items.each do |list|
          warnings << 'HIDDEN_TARGET' unless list.all? { |e| visible_item?(e) }
          data = describe(list)
          b = data[:world]
          check(!b[:empty], 'ENTITY_NOT_FOUND')
          box.add(at(coord(b[:min])))
          box.add(at(coord(b[:max])))
          measures << data.merge(path: path(list)) if @params['include_measurements']
        end
      end
      info = { target: @params['target'], paths: items.map { |list| path(list) },
               bounds: bounds(box), warnings: warnings.uniq, empty_model: @m.entities.length.zero? }
      info[:measurements] = measures unless measures.empty?
      [box, info]
    end

    def control
      p = @params
      action = p.fetch('action')
      before = @rig.state
      check(!before[:two_point], 'BAD_CAMERA')
      if action == 'capture_camera_state'
        key = SecureRandom.hex(16)
        @grant.snapshots.shift if @grant.snapshots.size >= 12
        @grant.snapshots[key] = before
        return { snapshot_id: key, camera: before }
      end
      if action == 'restore_camera'
        entry = @grant.snapshots[p['snapshot_id']]
        check(entry, 'SNAPSHOT_MISSING')
        @rig.restore(entry)
        return { restored: true, camera: @rig.state }
      end
      begin
        if %w[set_projection orbit_camera pan_camera set_camera_distance].include?(action)
          camera = @rig.navigate(p)
          info = {}
        else
          case action
          when 'set_camera' then p['view'] = 'custom'
          when 'set_standard_view' then check(%w[top bottom front rear left right].include?(p['view']), 'BAD_CAMERA')
          when 'set_isometric_view' then check(%w[front_left front_right rear_left rear_right isometric].include?(p['view']), 'BAD_CAMERA')
          when 'zoom_selection', 'zoom_extents', 'focus_entity'
            p['target'] = 'selection' if action == 'zoom_selection'
            p['target'] = 'model' if action == 'zoom_extents'
            p['view'] = 'fit'
            p['projection'] ||= before[:projection]
          end
          box, info = target_info
          camera = @rig.frame(p, box)
        end
        info.merge(camera: camera, previous: before, action: action)
      rescue StandardError
        @rig.restore(before)
        raise
      end
    end

    def execute_visual(command)
      return verification if command == 'verify_model_state'
      validate_visual(command)
      return control if command == 'control_camera'
      p = @params
      box, info = target_info
      if command == 'get_camera_state'
        state = @rig.state
        return info.merge(camera: state, screen: @rig.project(box, p['points_mm'], nil, nil))
      end
      @rig.temporary(p, box) do
        screen = @rig.project(box, p['points_mm'], p['width'], p['height'])
        check(screen[:in_frame], 'OUT_OF_FRAME') if p['require_framed']
        check(@m.equal?(Sketchup.active_model) && @grant.valid?(p['session_id'], @m), 'STALE_MODEL')
        info.merge(Capture.export(@rig.view, p)).merge(view: p['view'], screen: screen)
      end
    rescue KeyError, TypeError, IndexError
      raise Fault, 'INVALID_ARGUMENT'
    end
  end
end
