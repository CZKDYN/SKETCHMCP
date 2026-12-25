# Isolated test double. Never included in the RBZ. No live model is opened here.
require 'json'
module UI
  def self.start_timer(_, _repeat, &tick)
    raise 'duplicate timer' if @tick
    @tick = tick
    1
  end
  def self.stop_timer(_)
    @tick = nil
  end
  def self.poll
    @tick&.call
  end
end

module Sketchup
  class ModelObserver; end
  class SelectionObserver; end
  class Group; end
  class ComponentInstance; end
  class Basket < Array
    def add_observer(_); end
    def remove_observer(_); end
  end
  class Box
    def valid? = true
    def min = [0, 0, 0]
    def max = [1, 2, 3]
    def center = [0.5, 1, 1.5]
  end
  class Model
    attr_reader :selection
    def initialize
      @selection = Basket.new
    end
    def title = 'Fixture Ω'
    def path = ''
    def modified? = false
    def active_path = nil
    def description = 'Fixture'
    def options = { 'UnitsOptions' => { 'LengthUnit' => 2, 'LengthFormat' => 0, 'LengthPrecision' => 1 } }
    def entities = []
    def definitions = []
    def pages = []
    Tag = Struct.new(:name, :display_name, :folder) do
      def visible? = true
    end
    def layers = 5.times.map { |i| Tag.new("item-#{i}", "label-#{i}", nil) }
    def materials = []
    def bounds = Box.new
    def add_observer(observer)
      @observer = observer
    end
    def remove_observer(_); end
    def bump = @observer.onTransactionCommit
  end
  def self.version = 'fixture'
  def self.active_model = @model
  def self.replace = @model = Model.new
  replace
end
%w[settings protocol diagnostics model_inspector operations geometry contract primitives transforms resources measurements engine capture camera verification visual project_files workspace occurrences plan revisions projects assembly architectural_rules architectural_geometry architecture audit dispatcher session bridge panel].each do |part|
  require_relative "../../sketchup_extension/tielsketch/#{part}"
end
return unless $PROGRAM_NAME == __FILE__
STDOUT.sync = true
bridge = TielSketch::Bridge.new
bridge.start
bridge.start
abort bridge.status unless bridge.epoch
puts 'ready'
begin
  loop do
    UI.poll
    case ARGV[0] && File.exist?(ARGV[0]) && File.read(ARGV[0])
    when 'replace'
      Sketchup.replace
      File.delete(ARGV[0])
    when 'bump'
      Sketchup.active_model.bump
      File.delete(ARGV[0])
    when 'emergency'
      bridge.emergency_stop
      raise unless bridge.status == 'Emergency stop' && !bridge.epoch && !bridge.active
      File.delete(ARGV[0])
    when 'restart'
      bridge.start
      File.delete(ARGV[0])
    when 'stop'
      break
    end
    sleep 0.002
  end
ensure
  bridge.stop
end
