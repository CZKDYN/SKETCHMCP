# frozen_string_literal: true

module TielSketch
  module Lens
    include Geometry
    extend Geometry
    VIEWS = {
      'top' => Z, 'bottom' => [0, 0, -1], 'front' => [0, -1, 0], 'rear' => Y,
      'left' => [-1, 0, 0], 'right' => X, 'isometric' => [1, -1, 1],
      'front_right' => [1, -1, 1], 'front_left' => [-1, -1, 1],
      'rear_right' => [1, 1, 1], 'rear_left' => [-1, 1, 1], 'detail' => [0.28, -1, 0.16]
    }.freeze
    module_function

    def basis(eye, aim, up)
      forward = unit(sub(aim, eye))
      check(norm(cross(forward, unit(up))) > 1e-6, 'BAD_CAMERA')
      right = unit(cross(forward, up))
      [right, unit(cross(right, forward)), forward]
    rescue Fault
      raise Fault, 'BAD_CAMERA'
    end

    def slopes(fov, vertical, aspect)
      t = Math.tan(fov * Math::PI / 360)
      vertical ? [t * aspect, t] : [t, t / aspect]
    end

    # Simultaneous frustum inequalities over the eight corners. Local +depth is forward.
    def fit(corners, center, offset, up, aspect, margin, slopes)
      right, vertical, forward = basis(offset, ZERO, up)
      use = 1 - margin / 50.0
      height = 0.0
      distance = 0.0
      corners.each do |pt|
        v = sub(pt, center)
        x, y, z = dot(v, right).abs / use, dot(v, vertical).abs / use, dot(v, forward)
        height = [height, y * 2, x * 2 / aspect].max
        distance = [distance, x / slopes[0] - z, y / slopes[1] - z, -z + 1].max
      end
      [distance, [height, 1].max, vertical]
    end

    # SU 2026 write_image keeps the logical vertical span in parallel and
    # free-aspect views. Fixed perspective FOV instead fits the camera gate.
    def raster_frame(viewport, ratio, perspective, width, height)
      h = if perspective && ratio.positive?
            [viewport[1], viewport[0] / ratio].min
          else
            viewport[1]
          end
      [h * width.to_f / height, h]
    end

    def same?(before, after)
      %i[eye_mm target_mm up direction fov_deg height_mm aspect_ratio image_width].all? do |key|
        a, b = before[key], after[key]
        a == b || (a && b && norm(sub(Array(a), Array(b))) <= (key.to_s.end_with?('_mm') ? 0.001 : 1e-6))
      end && before[:projection] == after[:projection] && before[:fov_vertical] == after[:fov_vertical]
    end
  end

  class CameraRig
    include Geometry
    attr_reader :view

    def initialize(view)
      @view = view
    end

    def aspect
      @view.vpwidth.to_f / @view.vpheight
    end

    def state(camera = @view.camera)
      perspective = camera.perspective?
      { eye_mm: mm(camera.eye), target_mm: mm(camera.target), up: camera.up.to_a,
        direction: camera.direction.to_a, projection: perspective ? 'perspective' : 'parallel',
        fov_deg: perspective ? camera.fov : nil, fov_vertical: camera.fov_is_height?,
        image_width: camera.image_width.to_f, height_mm: perspective ? nil : external(camera.height),
        aspect_ratio: camera.aspect_ratio, viewport_aspect: aspect,
        viewport: [@view.vpwidth, @view.vpheight], device_pixels: [@view.device_width, @view.device_height],
        two_point: camera.respond_to?(:is_2d?) && camera.is_2d? }
    end

    def mm(point) = point.to_a.map { |n| external(n) }
    def native(pt) = pt.map { |n| inches(n) }
    def plus(a, b) = sub(a, mul(b, -1))

    def assign(eye, aim, up, projection, ratio, fov, height)
      check(norm(sub(eye, aim)) > 0.0001, 'BAD_CAMERA')
      basis = Lens.basis(eye, aim, up)
      persp = projection == 'perspective'
      c = Sketchup::Camera.new(eye, aim, basis[1], persp)
      c.aspect_ratio = ratio
      if persp
        c.fov = fov
      else
        c.height = height
      end
      @view.camera = c
      @view.refresh
      state
    end

    def frame(p, box)
      name = p['view']
      return state if name == 'current'
      check(!state[:two_point], 'BAD_CAMERA')
      ratio = p['width'] ? p['width'].to_f / p['height'] : 0.0
      fmt = p.fetch('projection', 'parallel')
      fov = p.fetch('fov_deg', 35)
      if name == 'custom'
        return assign(native(p.fetch('eye_mm')), native(p.fetch('target_mm')), p.fetch('up'), fmt,
                      ratio, fov, inches(p.fetch('height_mm', 1000)))
      end
      check(box.valid?, 'ENTITY_NOT_FOUND')
      aim = box.center.to_a.map(&:to_f)
      offset = name == 'fit' ? mul(state[:direction], -1) : Lens::VIEWS.fetch(name)
      up = case name
           when 'top', 'bottom' then Y
           when 'fit' then state[:up]
           else Z
           end
      ar = ratio.zero? ? aspect : ratio
      trial = Sketchup::Camera.new(plus(aim, unit(offset)), aim, up, true)
      trial.aspect_ratio = ratio
      slopes = Lens.slopes(fov, trial.fov_is_height?, ar)
      corners = 8.times.map { |i| box.corner(i).to_a.map(&:to_f) }
      dist, height, vertical = Lens.fit(corners, aim, offset, up, ar, p.fetch('margin_percent', 10), slopes)
      eye = plus(aim, mul(unit(offset), [dist, box.diagonal.to_f * 0.1, 1.0].max))
      assign(eye, aim, vertical, fmt, ratio, fov, height)
    end

    def navigate(p)
      c = @view.camera
      check(!state(c)[:two_point], 'BAD_CAMERA')
      eye = c.eye.to_a.map(&:to_f)
      aim = p['target_mm'] ? native(p['target_mm']) : c.target.to_a.map(&:to_f)
      up = c.up.to_a
      projection = p.fetch('projection', c.perspective? ? 'perspective' : 'parallel')
      fov = p.fetch('fov_deg', c.perspective? ? c.fov : 35)
      height = p['height_mm'] ? inches(p['height_mm']) : (c.perspective? ? nil : c.height.to_f)
      case p.fetch('action')
      when 'orbit_camera'
        az, el = p.values_at('horizontal_deg', 'vertical_deg')
        point = Geom::Point3d.new(aim)
        yaw = Geom::Transformation.rotation(point, Z, radians(az))
        right = Geom::Vector3d.new(Lens.basis(eye, aim, up).first).transform(yaw)
        tr = Geom::Transformation.rotation(point, right, radians(el)) * yaw
        eye = (tr * Geom::Point3d.new(eye)).to_a.map(&:to_f)
        up = Geom::Vector3d.new(up).transform(tr).to_a
        check(up[2] >= -1e-8, 'BAD_CAMERA')
      when 'pan_camera'
        step = native(p.fetch('offset_mm'))
        aim, eye = plus(aim, step), plus(eye, step)
      when 'set_camera_distance'
        eye = plus(aim, mul(unit(sub(eye, aim)), inches(p.fetch('distance_mm'))))
      end
      ratio = c.aspect_ratio.zero? ? aspect : c.aspect_ratio
      slope = Lens.slopes(fov, c.fov_is_height?, ratio)[1]
      height ||= 2 * norm(sub(eye, aim)) * slope
      if projection == 'perspective' && !c.perspective? && p['action'] == 'set_projection'
        eye = plus(aim, mul(unit(sub(eye, aim)), height / (2 * slope)))
      end
      assign(eye, aim, up, projection, c.aspect_ratio, fov, height)
    end

    # SketchUp reuses its live View#camera wrapper across assignments. Store
    # only independent numeric values, and rebuild on every restoration.
    def rebuild(before)
      perspective = before[:projection] == 'perspective'
      c = Sketchup::Camera.new(native(before[:eye_mm]), native(before[:target_mm]), before[:up], perspective)
      c.aspect_ratio = before[:aspect_ratio]
      c.image_width = before[:image_width] if before[:image_width].positive?
      if perspective
        c.fov = before[:fov_deg]
      else
        c.height = inches(before[:height_mm])
      end
      c
    end

    def restore(before)
      @view.camera = rebuild(before)
      @view.refresh
      check(Lens.same?(before, state), 'RESTORE_FAILED')
    rescue StandardError
      raise Fault, 'RESTORE_FAILED'
    end

    def temporary(p, box)
      before = state
      restore = p.fetch('preserve_camera', true)
      success = false
      begin
        current = frame(p, box)
        result = yield(current)
        success = true
      ensure
        self.restore(before) if (restore || !success) && p['view'] != 'current'
      end
      result.merge(camera: current, restored: restore && Lens.same?(before, state))
    end

    def project(box, points, width, height)
      c = @view.camera
      original = [@view.vpwidth.to_f, @view.vpheight.to_f]
      frame_w, frame_h = if width
                           Lens.raster_frame(original, c.aspect_ratio, c.perspective?, width, height)
                         else
                           width, height = original
                           original
                         end
      project = lambda do |pt|
        v = @view.screen_coords(pt)
        depth = (pt - c.eye).dot(c.direction)
        [(0.5 + (v.x.to_f - original[0] / 2) / frame_w) * width,
         (0.5 + (v.y.to_f - original[1] / 2) / frame_h) * height, depth.positive?]
      end
      output = { raster: [width, height], logical_frame: [frame_w, frame_h],
                 points: points.map { |pt| project.call(Geom::Point3d.new(native(pt))) } }
      return output unless box.valid?
      samples = 8.times.map { |i| project.call(box.corner(i)) }
      xs, ys, valid = samples.transpose
      x0, x1 = xs.minmax
      y0, y1 = ys.minmax
      margins = [x0 / width, y0 / height, 1 - x1 / width, 1 - y1 / height]
      output.merge(rect_px: [x0, y0, x1, y1], in_frame: valid.all? && margins.min >= -0.00001,
                   off_screen: valid.none? || x1 < 0 || y1 < 0 || x0 > width || y0 > height,
                   margins_percent: mul(margins, 100),
                   occupancy: [(x1 - x0) / width, (y1 - y0) / height])
    end
  end
end
