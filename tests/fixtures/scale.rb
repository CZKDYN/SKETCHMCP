# Independent enumeration for repeated, mixed and differently nested definitions.
require_relative 'host'
class Sketchup::ComponentInstance
  attr_reader :definition, :persistent_id
  def initialize(definition, id)
    @definition, @persistent_id = definition, id
  end
  def typename = 'ComponentInstance'
end

class Definition
  attr_reader :entities
  def initialize(entities) = @entities = entities
  def group? = false
  def image? = false
end

class Inspector < TielSketch::ModelInspector
  def entity(item, parents) = path(parents + [item])
  def resources = {}
end

def instance(d, id) = Sketchup::ComponentInstance.new(d, id)
def verify_limit
  yield
  raise 'limit bypass'
rescue TielSketch::Fault => e
  raise unless e.message == 'LIMIT'
end

edge = Struct.new(:typename).new('Edge')
leaf = Definition.new([edge])
pair = Definition.new([instance(leaf, 2), edge, instance(leaf, 3)])
rack = Definition.new([instance(pair, 4), instance(leaf, 5)])
model = Definition.new([instance(pair, 6), instance(rack, 7), instance(rack, 8), instance(pair, 9)])
stats = Inspector.new(model, {}) {}.statistics(true)
raise unless stats[:expanded].values_at(:component_instances, :edges) == [16,14]
raise unless stats[:unique_referenced_definitions] == 3
raise unless stats[:unique_definition_contents].values_at(:component_instances, :edges) == [4,2]

def enumerate(list, depth, prefix = [])
  list.flat_map do |item|
    next [] unless item.respond_to?(:definition)
    path = prefix + [item.persistent_id]
    [path.join('.')] + (depth > 1 ? enumerate(item.definition.entities, depth - 1, path) : [])
  end
end

(1..4).each do |depth|
  targets = enumerate(model.entities, depth)
  (0..targets.size+1).each do |offset|
    [1,2,3,7,100].each do |limit|
      inspector = Inspector.new(model, { 'offset' => offset, 'limit' => limit, 'depth' => depth }) {}
      page = inspector.read('get_model_hierarchy')
      raise unless page[:items] == targets.drop(offset).take(limit)
      raise unless page[:next_offset] == (offset + limit < targets.size ? offset + limit : nil)
    end
  end
end

# Reuse of a shallow cached subtree must still enforce the depth cap.
deep = pair
31.times { |i| deep = Definition.new([instance(deep, i+10)]) }
verify_limit { Inspector.new(Definition.new([instance(pair, 1), instance(deep, 2)]), {}) {}.statistics(true) }
cycle = Definition.new([])
cycle.entities << instance(cycle, 1)
verify_limit { Inspector.new(cycle, {}) {}.statistics(true) }
large = Definition.new(Array.new(300) { edge })
oversize = Definition.new(Array.new(900) { |i| instance(large, i+1) })
verify_limit { Inspector.new(oversize, {}) {}.statistics(true) }
verify_limit { Inspector.new(oversize, {'offset'=>899, 'limit'=>1, 'depth'=>2}) {}.read('get_model_hierarchy') }
# No cache may outlive a request. A stale revision at a checkpoint must escape.
leaf.entities << edge
raise unless Inspector.new(model,{}) {}.statistics(true)[:expanded][:edges] == 24
begin
  Inspector.new(oversize, {}) { raise TielSketch::Fault, 'STALE_REVISION' }.statistics(true)
  raise
rescue TielSketch::Fault => e
  raise unless e.message == 'STALE_REVISION'
end
puts 'scale parity OK'
