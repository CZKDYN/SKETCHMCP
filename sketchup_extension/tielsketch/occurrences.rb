# frozen_string_literal: true

module TielSketch
  class Occurrences < Visual
    FILTERS = %w[model_id revision selection paths name tag material definition region_mm offset limit].freeze

    def restricted(list)
      list.each do |e|
        return 'LOCKED' if e.respond_to?(:locked?) && e.locked?
        return 'HIDDEN' unless visible_item?(e)
        next unless container?(e)
        return 'GLUED' if e.respond_to?(:glued_to) && e.glued_to
        d = e.definition
        return 'SPECIALIZED' if d.behavior.always_face_camera? || d.behavior.cuts_opening? ||
                                [e, d].any? { |o| o.attribute_dictionary('dynamic_attributes') ||
                                                  o.attribute_dictionary('SU_DefinitionSet')&.[]('LiveComponent') } ||
                                (d.respond_to?(:live_component?) && d.live_component?)
      end
      nil
    end

    def signature(list)
      list.map do |e|
        row = [e.typename, e.respond_to?(:name) ? text(e.name) : nil, e.layer.name, e.material&.name]
        if container?(e)
          row += [e.transformation.to_a.map { |n| n.round(7) }, e.definition.entities.length]
        elsif e.respond_to?(:vertices)
          row << e.vertices.map { |v| v.position.to_a.map { |n| n.to_f.round(7) } }.sort
        end
        row
      end
    end

    def fingerprint(list)
      ProjectFiles.digest(JSON.generate(signature(list)))
    end

    def describe_path(list)
      leaf = list.last
      group = container?(leaf)
      transform = world(list)
      reason = restricted(list)
      a = entity(leaf, list[0...-1])
      stats = extent(list)
      scales = axes(transform).map { |axis| norm(axis) }
      if !group
        reason ||= 'RAW_CONNECTED'
        a[:adjacent_faces] = leaf.vertices.flat_map(&:faces).uniq.length if leaf.respond_to?(:vertices)
      end
      a.merge(parent_chain: list[0...-1].map { |e| { id: pid(e), name: text(e.name), definition_id: pid(e.definition) } },
              definition_id: group ? pid(leaf.definition) : nil, raw: !group,
              instances: group ? leaf.definition.instances.length : nil,
              shared_ancestors: list[0...-1].select { |e| e.definition.instances.length > 1 }.map { |e| pid(e) },
              constraints: reason, eligible: reason.nil? && !@m.active_path, hidden: leaf.hidden?,
              scaled: scales.any? { |s| (s - 1).abs > 1e-6 }, scales: scales,
              orientation: axes(transform).map { |axis| unit(axis) }, fingerprint: fingerprint(list),
              attributes: group ? read_attributes(leaf) : {}).merge(stats.slice(:world, :origin_mm, :mirrored, :local_mm, :faces, :edges))
    end

    def walk_groups(parent = [], &block)
      children(parent).each do |e|
        visit
        next unless container?(e)
        check(parent.size < 31, 'LIMIT')
        branch = parent + [e]
        yield branch
        walk_groups(branch, &block)
      end
    end

    def matches?(list, p)
      e = list.last
      return false if p['name'] && !(e.respond_to?(:name) && e.name.downcase.include?(p['name'].downcase))
      return false if p['tag'] && e.layer.name != p['tag']
      return false if p['material'] && e.material&.name != p['material']
      return false if p['definition'] && !(container?(e) && e.definition.name == p['definition'])
      if p['region_mm']
        lo, hi = p['region_mm']
        b = bounds(e.bounds, world(list[0...-1]))
        return false if b[:empty] || 3.times.any? { |i| b[:min][i] > hi[i] || b[:max][i] < lo[i] }
      end
      true
    end

    def search
      p = @params
      check(!@m.active_path, 'EDIT_CONTEXT')
      check((p.keys - FILTERS).empty? && (1..25).cover?(p['limit']) && (0..100_000).cover?(p['offset']) &&
            p['paths'].is_a?(Array) && p['paths'].length <= 25 &&
            p['paths'].all? { |v| v.is_a?(String) && Dispatcher::PATH.match?(v) } &&
            !(p['selection'] && !p['paths'].empty?), 'INVALID_ARGUMENT')
      if p['region_mm']
        box = p['region_mm']
        check(box.size == 2 && box.all? { |v| valid_field('origin', v) } &&
              box[0].zip(box[1]).all? { |a, b| a <= b }, 'INVALID_ARGUMENT')
      end
      result = page do |emit|
        visit_row = lambda do |list|
          emit.call { describe_path(list) } if matches?(list, p)
        end
        if p['selection']
          @m.selection.each { |e| visit_row.call([e]) }
        elsif !p['paths'].empty?
          p['paths'].each { |key| visit_row.call(resolve(key)) }
        else
          walk_groups(&visit_row)
        end
      end
      result.merge(incomplete: !!result[:next_offset], ambiguous: result[:items].length > 1 || !!result[:next_offset])
    end
  end
end
