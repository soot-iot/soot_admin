import Config

config :logger, level: :warning

# Host-app stand-ins used by the generated-admin LiveView tests
# (test/support/test_web.ex, test/support/accounts.ex).
config :soot_admin, ash_domains: [SootAdmin.Test.Accounts]

config :soot_admin, TestWeb.Endpoint,
  secret_key_base: String.duplicate("soot-admin-test-secret", 4),
  live_view: [signing_salt: "soot-admin-test"],
  render_errors: [formats: [html: TestWeb.ErrorHTML], layout: false],
  server: false

config :phoenix, :json_library, Jason
config :bcrypt_elixir, log_rounds: 1
