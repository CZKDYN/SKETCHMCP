# frozen_string_literal: true

require 'sketchup.rb'
require 'extensions.rb'

module TielSketch
  unless file_loaded?(__FILE__)
    begin
      extension = SketchupExtension.new('TielSketch MCP', 'tielsketch/main')
      extension.description = 'Guarded local native modeling for Codex. Starts disconnected.'
      extension.version = '0.9.0rc1'
      extension.creator = 'TielSketch'
      Sketchup.register_extension(extension, true)
      file_loaded(__FILE__)
    rescue StandardError, LoadError => e
      UI.messagebox("TielSketch registration failed (#{e.class}). Check Extension Manager.")
      raise
    end
  end
end
