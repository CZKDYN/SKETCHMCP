require_relative '../../sketchup_extension/tielsketch/settings'
require_relative '../../sketchup_extension/tielsketch/operations'
require_relative '../../sketchup_extension/tielsketch/diagnostics'
module TielSketch
  class Dispatcher
    SAFE_ID = /\A[0-9a-f]{32}\z/
  end
end
module Sketchup
  class Model
    VERSION_2021 = 21
  end
  def self.active_model = @model ||= TestModel.new
end
class TestModel
  def path = ''
  def modified? = false
  def active_path = nil
  def title = ''
  def entities = []
  def start_operation(*)
    events << :start
  end
  def commit_operation = events << :commit
  def abort_operation = events << :abort
  def events = @events ||= []
  def save_copy(path, _)
    File.binwrite(path, "fixture" * 100)
  end
end
m = Sketchup.active_model
op = TielSketch::Operations.new(m, 'a', 'b')
raise unless op.valid?(m, 'a', 'b') && !op.valid?(m, 'a', 'c') && !op.valid?(m, 'z', 'b')
raise if op.valid?(TestModel.new, 'a', 'b')
raise if op.save_new == op.save_new
def m.save_copy(*) = false
begin
  op.save_new
  raise
rescue TielSketch::Fault => e
  raise unless e.message == 'BACKUP_FAILED'
end
op.transaction('valid') { true }
begin
  op.transaction('invalid') { op.transaction('inner') { true } }
  raise
rescue TielSketch::Fault => e
  raise unless e.message == 'BUSY'
end
raise unless m.events == [:start, :commit, :start, :abort]
j = TielSketch::Journal.new('a' * 32)
j.record('pending', 'a')
j.record('committed', 'a')
begin
  j.record('pending', 'b')
  raise
rescue TielSketch::Fault => e
  raise unless e.message == 'DUPLICATE' && j.status['status'] == 'committed'
end


# Test only the authorization boundary and the real deletion handler with a fake group.
require_relative '../../sketchup_extension/tielsketch/geometry'
require_relative '../../sketchup_extension/tielsketch/resources'
module Sketchup
  class Group
    def persistent_id = 123
    def valid? = !@erased
    def erase! = @erased = true
  end
end
module TielSketch
  class Engine
    include Resources
    def initialize(model, params)
      @m, @action = model, params['action']
    end
    def target(*) = [@m.selection.first]
    def container_target(items) = items
    def path(items) = items.first.persistent_id.to_s
    def prepare(*) = true
    def run = manage
  end
end
def m.active_layer = 0
def m.layers = [0]
def m.selection = @selected ||= [Sketchup::Group.new]
def m.save_copy(path, _) = File.binwrite(path, 'fixture' * 100)
def attempt(op, key, revision, denial)
  params = { 'action' => 'delete_entity', 'operation_id' => SecureRandom.hex(16), 'target' => key }
  result = op.execute('delete_entity', params, revision) { true }
  raise unless !denial && result[:deleted] == '123'
rescue TielSketch::Fault => e
  raise unless denial && e.message == 'DELETE_DENIED'
end
attempt(op, '123', 1, true)
raise unless op.arm(1)
attempt(op, '999', 1, true)
attempt(op, '123', 1, true)
raise unless op.arm(1)
attempt(op, '123', 2, true)
raise unless m.selection.first.valid? && op.arm(2)
attempt(op, '123', 2, false)
raise if m.selection.first.valid?
attempt(op, '123', 2, true)
