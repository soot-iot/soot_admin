import Config

# Ash 3.39 requires the root project to pick how string length
# constraints count. Library config is not inherited by host apps;
# `mix soot_core.install` writes the same line into the host.
config :ash, default_string_length_count: :codepoints

if File.exists?(Path.join([__DIR__, "#{config_env()}.exs"])) do
  import_config "#{config_env()}.exs"
end
