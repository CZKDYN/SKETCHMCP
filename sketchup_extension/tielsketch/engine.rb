# frozen_string_literal: true

module TielSketch
  class Engine < ModelInspector
    include Contract
    include Primitives
    include Measurements
    include Resources
    include Transforms

    def initialize(model, params)
      super(model, params) {}
      @aliases = {}
      @created = []
      @modified = []
      @detail = params.fetch('detail', false)
      @touched = []
      @survivors = []
    end

    def resolve(ref, edit: !@reading, child: false, unlock: false)
      items = if ref.start_with?('$')
                @aliases[ref]
              else
                begin
                  actual = @m.instance_path_from_pid_path(ref)
                  actual.to_a if actual && actual.valid?
                rescue ArgumentError, TypeError, RangeError
                  nil
                end
              end
      check(items && !items.empty? && items.all? { |i| i.valid? && i.model == @m } &&
            (ref.start_with?('$') || path(items) == ref), 'ENTITY_NOT_FOUND')
      if edit
        items.each_with_index do |e, i|
          leaf = i == items.length - 1
          check(!e.respond_to?(:locked?) || !e.locked? || (unlock && leaf), 'LOCKED')
          next if leaf && !child
          check(container?(e), 'EDIT_CONTEXT')
          check(e.definition.instances.length == 1, 'SHARED')
        end
      end
      items
    end

    def target(**options) = resolve(@a.fetch('target'), **options)
    def children(items) = items.empty? ? @m.entities : items.last.definition.entities
    def axes(t) = [X, Y, Z].map { |v| vector(v).transform(t).to_a.map(&:to_f) }
    def det(t) = basis!(axes(t))
    def ident = Geom::Transformation.new
    def world(items) = items.reduce(ident) { |t, e| container?(e) ? t * e.transformation : t }
    def at(pt) = Geom::Point3d.new(pt)
    def vector(v) = Geom::Vector3d.new(v)

    def frame(items)
      case @a.fetch('space', 'world')
      when 'world' then ident
      when 'active' then @m.edit_transform
      when 'parent' then world(items[0...-1])
      when 'local' then world(items)
      end
    end

    def placement(parent)
      z = unit(@a.fetch('normal', Z))
      x = unit(@a.fetch('x_axis', z[0].abs > 0.99 ? Y : X))
      check(dot(x, z).abs < 1e-8) if @a['x_axis']
      y = unit(cross(z, x))
      x = unit(cross(y, z))
      trans = Geom::Transformation.axes(coord(@a.fetch('origin', ZERO)), x, y, z)
      rotation = Geom::Transformation.rotation(ZERO, Z, angle(@a.fetch('rotation', 0)))
      origin = @a['space'] == 'local' ? world(parent) : frame(parent + [nil])
      world(parent).inverse * origin * trans * rotation
    end

    def register(items, created: false)
      e = items.last
      check(e && e.valid? && pid(e), 'ENTITY_NOT_FOUND')
      key = path(items)
      (created ? @created : @modified) << key
      @aliases['$' + @a['alias']] = items if @a['alias']
      @touched << items
      @survivors << items if created
      key
    end

    def run
      started = TielSketch.now
      results = @steps.map.with_index do |a, i|
        check(TielSketch.now - started < 2.5, 'LIMIT')
        @a, @action = a, a['action']
        outcome = case TABLE.fetch(@action)['tool']
                  when 'create_geometry' then primitive
                  when 'transform_geometry' then transform_action
                  when 'manage_entities', 'delete_entity' then manage
                  when 'manage_tags', 'manage_materials' then resource
                  when 'measure_geometry' then measurement
                  when 'inspect_properties' then properties
                  end
        check(outcome.is_a?(Hash), 'HOST_ERROR')
        { index: i, action: @action }.merge(outcome)
      end
      return results.first if @reading
      @touched.each do |items|
        next unless items.all?(&:valid?)
        det(world(items))
      end
      @survivors.each do |items|
        next unless items.all?(&:valid?)
        obj = items.last
        check(obj.definition.entities.length.positive?, 'INVALID_GEOMETRY') if container?(obj)
      end
      data = @batch ? { results: results, aliases: @aliases.transform_values { |items| path(items) if items.all?(&:valid?) } } : results.first
      data.merge(created_entities: @created.uniq, modified_entities: @modified.uniq)
    end
  end
end
