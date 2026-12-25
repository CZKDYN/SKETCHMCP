# Standalone disposable doubles. Never loaded by the native extension.
require_relative 'host'

module UI
  class HtmlDialog
    STYLE_DIALOG = 1
    attr_reader :actions, :script
    def initialize(**)
      @actions = {}
    end
    def set_file(path) = File.read(path)
    def set_on_closed(&block) = @closed = block
    def add_action_callback(name, &block) = @actions[name] = block
    def show = @open = true
    def visible? = @open
    def bring_to_front = true
    def close
      @open = false
      @closed.call
    end
    def execute_script(code) = @script = code
  end
end

class Sketchup::Group
  def valid? = true
end

model = Sketchup.active_model
def model.title = "x\" </script> \u2028 ⌂"
bridge = TielSketch::Bridge.new
panel = TielSketch::Panel
panel.show(bridge)
window = panel.instance_variable_get(:@window)
raise unless window.actions.keys.sort == %w[emergencyStop refresh]
panel.show(bridge)
raise unless window.equal?(panel.instance_variable_get(:@window))
window.actions['refresh'].call(nil)
json = window.script.delete_prefix('render(').delete_suffix(')')
raise unless JSON.parse(json)['title'] == model.title && json.ascii_only?
raise unless bridge.status == 'Disconnected'
bridge.start
panel.close
panel.show(bridge)
window.actions['emergencyStop'].call(nil)
raise unless bridge.epoch # Stale callbacks are inert.
dispatcher = bridge.instance_variable_get(:@dispatcher)
peer = Struct.new(:id).new('a' * 32)
def peer.connected? = true
def peer.close = raise(IOError)
bridge.instance_variable_get(:@peers) << peer
token = dispatcher.identity[:model]
grant = TielSketch::Operations.new(model, token, peer.id)
dispatcher.instance_variable_set(:@grant, grant)
dispatcher.toggle_visual(peer.id)
model.selection << Sketchup::Group.new
raise unless bridge.arm
data = bridge.panel_state
raise unless data[:mode] == 'EDIT_ENABLED' && data[:camera] && data[:deletion].between?(1, 45)
raise unless data[:session].length == 8 && data[:model] == token[0,8]
model.bump
raise unless bridge.panel_state[:deletion].zero?
panel.instance_variable_get(:@window).actions['emergencyStop'].call(nil)
raise unless bridge.status == 'Emergency stop' && !bridge.active && !bridge.epoch
raise unless !dispatcher.instance_variable_get(:@grant) && !dispatcher.instance_variable_get(:@visual)
bridge.start
raise unless bridge.epoch && !bridge.active
bridge.stop
panel.close
