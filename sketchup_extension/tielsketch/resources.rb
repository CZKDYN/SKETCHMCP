# frozen_string_literal: true

module TielSketch
  DICT = 'TielSketch'.freeze

  module Resources
    include Geometry

    def read_attributes(entity)
      d = entity.attribute_dictionary(DICT)
      out = {}
      d&.each_pair { |k, v| out[k] = v }
      out
    end

    def attributes(entity, replace: false)
      values = @a['attributes']
      return unless values
      if replace
        (read_attributes(entity).keys - values.keys).each { |k| entity.delete_attribute(DICT, k) }
      end
      values.each { |key, value| entity.set_attribute(DICT, key, value) }
    end

    def existing(collection, name)
      item = collection[name]
      check(item && item.valid? && item.name == name, 'ENTITY_NOT_FOUND')
      item
    end

    def decorate(item)
      item.name = @a['name'] if @a['name']
      item.layer = @a['tag'] ? existing(@m.layers, @a['tag']) : @m.layers[0]
      item.material = existing(@m.materials, @a['material']) if @a['material']
      attributes(item)
    end

    def component(group)
      name = @a.fetch('name')
      check(!@m.definitions[name], 'NAME_CONFLICT')
      instance = group.to_component
      instance.definition.name = name
      instance.name = name
      check(instance.definition.name == name, 'NAME_CONFLICT')
      instance
    end

    def new_container
      parent = @a['parent'] ? resolve(@a['parent'], child: true) : []
      tr = placement(parent)
      det(tr)
      home = children(parent)
      marker = home.first if !parent.empty? && home.length == 1
      group = home.add_group
      if marker.is_a?(Sketchup::ConstructionPoint) && marker.get_attribute(DICT, 'empty_anchor') == true
        marker.erase!
      end
      group.transformation = tr
      group = component(group) if @action == 'create_component'
      decorate(group)
      parent + [group]
    end

    def manage
      case @action
      when 'create_component_instance' then return transform_action
      when 'create_group', 'create_component'
        items = new_container
        # SketchUp prunes empty definitions at commit. Keep a private origin until populated.
        marker = children(items).add_cpoint(ZERO)
        marker.set_attribute(DICT, 'empty_anchor', true)
        marker.hidden = true
        return { instance_path: register(items, created: true) }
      when 'group_entities'
        list = targets
        parent = list.first[0...-1]
        check(list.all? { |x| x[0...-1] == parent }, 'EDIT_CONTEXT')
        group = children(parent).add_group(list.map(&:last))
        decorate(group)
        items = parent + [group]
        return { instance_path: register(items, created: true), measurements: describe(items) }
      when 'select_entities', 'clear_selection'
        selection = @action == 'clear_selection' ? [] : @a['targets'].map do |key|
          items = resolve(key, edit: false)
          check(items.length == 1, 'EDIT_CONTEXT')
          items.first
        end
        @m.selection.clear
        @m.selection.add(selection) unless selection.empty?
        return { selected: @m.selection.length }
      end
      items = container_target(target(unlock: @action == 'unlock_entity'))
      obj = items.last
      case @action
      when 'delete_entity'
        id = path(items)
        obj.erase!
        check(!obj.valid?)
        return { deleted: id }
      when 'ungroup_entities'
        check(obj.is_a?(Sketchup::Group) && obj.definition.entities.all? { |e| container?(e) && !e.locked? },
              'EDIT_CONTEXT')
        count = obj.definition.entities.length
        result = obj.explode
        check(result.is_a?(Array))
        result = result.select { |e| e.valid? && container?(e) }
        check(count.positive? && result.size == count)
        return { ungrouped: result.map { |e| register(items[0...-1] + [e]) } }
      when 'rename_entity' then obj.name = @a['name']
      when 'convert_group_to_component'
        check(obj.is_a?(Sketchup::Group), 'EDIT_CONTEXT')
        items = items[0...-1] + [component(obj)]
      when 'make_unique'
        obj.make_unique if obj.definition.instances.length > 1
        check(obj.definition.instances.length == 1, 'SHARED')
      when 'lock_entity', 'unlock_entity' then obj.locked = @action == 'lock_entity'
      when 'hide_entity', 'show_entity' then obj.hidden = @action == 'hide_entity'
      when 'set_entity_attributes', 'update_entity_attributes'
        attributes(obj, replace: @action == 'set_entity_attributes')
      end
      obj = items.last
      { instance_path: register(items), name: text(obj.name), definition: text(obj.definition.name),
        instances: obj.definition.instances.length, locked: obj.locked?, hidden: obj.hidden? }
    end

    def color
      value = @a['color']
      rgb = value.is_a?(String) ? value[1..].scan(/../).map(&:hex) : value
      Sketchup::Color.new(*rgb)
    end

    def resource
      name = @a['name']
      case @action
      when 'create_material'
        check(!@m.materials[name], 'NAME_CONFLICT')
        mat = @m.materials.add(name)
        mat.color = color
        mat.alpha = @a.fetch('opacity', 1.0)
      when 'change_material_color', 'set_material_opacity'
        mat = existing(@m.materials, @a['material'])
        if @action == 'change_material_color'
          mat.color = color
        else
          mat.alpha = @a['opacity']
        end
      when 'apply_material', 'remove_material_assignment'
        items = target
        e = items.last
        side = @a.fetch('side', 'front')
        check(e.is_a?(Sketchup::Face) || (container?(e) && side == 'front'), 'EDIT_CONTEXT')
        mat = @a['material'] && existing(@m.materials, @a['material'])
        e.material = mat unless side == 'back'
        e.back_material = mat unless side == 'front'
        return { instance_path: register(items), side: side, material: mat&.name }
      when 'create_tag_folder'
        check(!@m.layers.folders.any? { |f| f.name == name }, 'NAME_CONFLICT')
        return { folder: @m.layers.add_folder(name).name }
      when 'create_tag'
        check(!@m.layers[name], 'NAME_CONFLICT')
        layer = @m.layers.add(name)
        layer.set_attribute(DICT, 'managed', true)
        if @a['folder']
          folders = @m.layers.folders.select { |f| f.name == @a['folder'] }
          check(folders.length == 1, 'ENTITY_NOT_FOUND')
          folders.first.add_layer(layer)
        end
      when 'assign_tag', 'organize_entities'
        layer = existing(@m.layers, @a['tag'])
        list = @a['targets'] ? targets : [container_target(target)]
        list.each { |items| items.last.layer = layer; register(items) }
      when 'rename_tag', 'set_tag_visibility'
        layer = existing(@m.layers, @a['tag'])
        check(layer != @m.layers[0] && layer.get_attribute(DICT, 'managed') == true, 'EDIT_CONTEXT')
        if name
          check(!@m.layers[name], 'NAME_CONFLICT')
          layer.name = name
        else
          check(layer != @m.active_layer, 'EDIT_CONTEXT')
          layer.visible = @a['visible']
        end
      end
      if mat
        { material: mat.name, rgb: mat.color.to_a.first(3), opacity: mat.alpha }
      else
        { tag: layer.name, folder: layer.folder&.name, visible: layer.visible? }
      end
    end

    def usage(entities, prefix, item, found)
      check(prefix.size < 32, 'LIMIT')
      entities.each do |e|
        visit
        if e.layer == item || e.material == item || (e.is_a?(Sketchup::Face) && e.back_material == item)
          found << path(prefix + [e])
          check(found.size < 1000, 'LIMIT')
        end
        usage(e.definition.entities, prefix + [e], item, found) if container?(e)
      end
    end

    def properties
      case @action
      when 'get_entity_attributes'
        { attributes: read_attributes(target.last) }
      when 'get_entity_material'
        items = target
        obj = items.last
        { front: obj.material&.name, back: obj.is_a?(Sketchup::Face) ? obj.back_material&.name : nil,
          inherited: items[0...-1].reverse.find(&:material)&.material&.name, tag: obj.layer.name }
      else
        item = @a['tag'] ? existing(@m.layers, @a['tag']) : existing(@m.materials, @a['material'])
        found = []
        usage(@m.entities, [], item, found)
        { direct_assignments: found, count: found.size }
      end
    end
  end
end
