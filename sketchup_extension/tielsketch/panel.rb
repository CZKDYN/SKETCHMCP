# frozen_string_literal: true

module TielSketch
  # Local-only controls. Grants and listener startup stay in the native menu.
  module Panel
    def self.show(bridge)
      return @window.bring_to_front if @window&.visible?
      dialog = UI::HtmlDialog.new(dialog_title: 'TielSketch MCP | Status',
                                  preferences_key: 'TielSketch.Status.v1',
                                  width: 418, height: 595, min_width: 355, min_height: 440,
                                  resizable: true, scrollable: true,
                                  style: UI::HtmlDialog::STYLE_DIALOG)
      @window = dialog
      dialog.set_file(File.join(__dir__, 'ui', 'status.html'))
      dialog.set_on_closed { @window = nil if dialog.equal?(@window) }
      dialog.add_action_callback('refresh') do |_context|
        publish(dialog, bridge) if dialog.equal?(@window)
      end
      dialog.add_action_callback('emergencyStop') do |_context|
        next unless dialog.equal?(@window)
        bridge.emergency_stop
        publish(dialog, bridge)
      end
      dialog.show
    rescue StandardError
      bridge.diag.failure('PANEL_ERROR')
      UI.messagebox('Panel unavailable. Use Connection Status or Emergency Stop in the Extensions menu.')
    end

    def self.publish(dialog, bridge)
      state = bridge.panel_state
      return unless state
      dialog.execute_script("render(#{JSON.generate(state, ascii_only: true)})")
    rescue StandardError
      bridge.diag.failure('PANEL_ERROR')
    end

    def self.close
      @window&.close
    rescue StandardError
      nil
    ensure
      @window = nil
    end
  end
end
