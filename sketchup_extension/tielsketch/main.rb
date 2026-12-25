# frozen_string_literal: true

require 'sketchup.rb'

module TielSketch
  unless file_loaded?(__FILE__)
    begin
      %w[settings protocol diagnostics model_inspector operations geometry contract primitives transforms resources measurements engine capture camera verification visual project_files workspace occurrences plan revisions projects assembly architectural_rules architectural_geometry architecture audit dispatcher session bridge panel].each do |part|
        require_relative part
      end

      class Lifecycle < Sketchup::AppObserver
        def onNewModel(_model)
          TielSketch.bridge.invalidate_model
        end

        alias onOpenModel onNewModel


        def onQuit
          TielSketch::Panel.close
          TielSketch.bridge.stop
        end
      end

      def self.bridge
        @bridge ||= Bridge.new
      end

      def self.status_text
        model = Sketchup.active_model
        title = model ? model.title : '(no model)'
        title = '(untitled)' if title.to_s.empty?
        ["TielSketch MCP #{VERSION} | #{bridge.mode}", bridge.status, "Camera and viewport: #{bridge.visual? ? 'ON' : 'OFF'}",
         "SketchUp #{Sketchup.version} | Ruby #{RUBY_VERSION}p#{RUBY_PATCHLEVEL}",
         "Model: #{title}", "Instance: #{bridge.epoch || '-'}", "Session: #{bridge.active&.id || '-'}",
         "Last success: #{bridge.diag.last_ok || '-'}",
         "Last error: #{bridge.diag.last_error || '-'}"].join("\n")
      end

      menu = UI.menu('Extensions').add_submenu('TielSketch MCP')
      menu.add_item('Connect') { bridge.start; UI.messagebox(status_text) if bridge.status == 'Error' }
      visual = menu.add_item('Allow Camera and Viewport (send model images to Codex)') do
        UI.messagebox('Connect an authenticated client first.') unless bridge.toggle_visual
      end
      menu.set_validation_proc(visual) { bridge.visual? ? MF_CHECKED : MF_UNCHECKED }
      menu.add_item('Start disposable run (save new private test SKP)') do
        begin
          UI.messagebox('Connect a read-only session first.') unless bridge.mode == 'READ_ONLY' && bridge.toggle(true)
        rescue Fault => e
          UI.messagebox("Could not start disposable run (#{e.message}). Use a new unmodified template.")
        end
      end
      edit = menu.add_item('Enable Editing (current session and model)') do
        begin
          UI.messagebox('Connect an authenticated client with a model open first.') unless bridge.toggle
        rescue StandardError => e
          Sketchup.status_text = "TielSketch | READ_ONLY | #{e.is_a?(Fault) ? e.message : 'WORKING_REQUIRED'}"
        end
      end
      menu.set_validation_proc(edit) { bridge.mode == 'EDIT_ENABLED' ? MF_CHECKED : MF_UNCHECKED }
      menu.add_item('Authorize deletion of selected object once (45s)') do
        UI.messagebox('Enable editing and select one root group or component first.') unless bridge.arm
      end
      menu.add_item('Status Panel') { Panel.show(bridge) }
      menu.add_item('Emergency Stop') { bridge.emergency_stop }
      menu.add_item('Disconnect') { bridge.stop }
      menu.add_item('Connection Status') { UI.messagebox(status_text) }
      menu.add_item('Test Connection') { UI.messagebox(bridge.self_test) }
      menu.add_item('Show Diagnostics') do
        UI.messagebox("TielSketch MCP #{VERSION} | #{bridge.mode} | #{bridge.status}\n" + JSON.pretty_generate(bridge.diag.summary))
      end
      menu.add_item('Open Log Folder') do
        begin
          Storage.check!
          UI.openURL('file:///' + Storage.logs.tr('\\', '/').gsub(' ', '%20'))
        rescue StandardError
          UI.messagebox('Private log directory unavailable. Run local setup.')
        end
      end
      menu.add_item('About TielSketch MCP') do
        UI.messagebox("TielSketch MCP #{VERSION}\nRead-only by default. Session-bound native modeling for SketchUp 2026.\nChoose Connect to allow Codex inspection.")
      end
      @observer = Lifecycle.new
      Sketchup.add_observer(@observer)
      file_loaded(__FILE__)
    rescue LoadError, SyntaxError, StandardError => e
      UI.messagebox("TielSketch MCP failed to load (#{e.class}). Check the v0.9.0rc1 package and bundled Ruby libraries.")
      raise
    end
  end
end
