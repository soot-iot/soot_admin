defmodule SootAdmin.MixProject do
  use Mix.Project

  @version "0.1.0"
  @source_url "https://github.com/soot-iot/soot_admin"

  def project do
    [
      app: :soot_admin,
      version: @version,
      elixir: "~> 1.18",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      consolidate_protocols: Mix.env() == :prod,
      deps: deps(),
      description: description(),
      package: package(),
      source_url: @source_url,
      docs: docs(),
      aliases: aliases(),
      dialyzer: [
        plt_add_apps: [:mix, :ex_unit, :public_key, :crypto, :ssl],
        plt_core_path: "priv/plts",
        plt_local_path: "priv/plts",
        ignore_warnings: ".dialyzer_ignore.exs",
        list_unused_filters?: true
      ],
      usage_rules: [
        file: "AGENTS.md",
        usage_rules: [:ash, :igniter, :usage_rules]
      ]
    ]
  end

  def application do
    [
      extra_applications: [:logger]
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  defp description do
    "Admin UI for Soot: Cinder tables, dashboard summary and a LiveView installer."
  end

  defp package do
    [
      licenses: ["MIT"],
      files: ~w(lib priv/soot_admin.css .formatter.exs mix.exs README* LICENSE* CHANGELOG*),
      links: %{
        "GitHub" => @source_url,
        "Changelog" => "#{@source_url}/blob/main/CHANGELOG.md"
      }
    ]
  end

  defp docs do
    [
      main: "readme",
      source_ref: "v#{@version}",
      extras: ["README.md", "CHANGELOG.md"]
    ]
  end

  defp aliases do
    [
      format: "format --migrate",
      credo: "credo --strict",
      # Without --config sobelow always exits 0; .sobelow-conf sets `exit`.
      sobelow: "sobelow --config",
      lint: ["format --check-formatted", "credo --strict", "sobelow"]
    ]
  end

  defp deps do
    [
      {:ash, "~> 3.40"},
      {:ash_pki, github: "soot-iot/ash_pki", branch: "main", override: true},
      {:soot_core, github: "soot-iot/soot_core", branch: "main", override: true},
      {:soot_telemetry, github: "soot-iot/soot_telemetry", branch: "main", override: true},
      {:soot_segments, github: "soot-iot/soot_segments", branch: "main", override: true},
      # cinder 0.18.1 (the latest) requires `gettext ~> 1.0.0`, which keeps
      # gettext at 1.0.2 although 1.1.0 exists.
      {:cinder, "~> 0.18"},
      # 1.2.16 fixes CVE-2026-144442.
      {:phoenix_live_view, "~> 1.2 and >= 1.2.16"},
      # Brings the `ash_authentication_live_session` macro the
      # generated `/admin` scope uses, plus the install task that
      # `mix soot.install` composes to wire it into the operator's
      # router.
      {:ash_authentication_phoenix, "~> 2.17"},
      # 4.15.3 fixes CVE-2026-142372. The stable 4.x
      # line requires `assent < 0.3.0` and `bcrypt_elixir ~> 3.0`, so
      # assent stays at 0.2.13 (CVE-2026-117656, in its Sign in with
      # Apple strategy, is fixed in 0.3.2) and bcrypt_elixir at 3.3.2
      # (4.0.0 exists). Only ash_authentication 5.0.0-rc.19 and later
      # accept assent 0.4; move when 5.0 is released.
      {:ash_authentication, "~> 4.15 and >= 4.15.3"},
      # Only read for its declarations (`SootAdmin.Shadow`): which shadow
      # attributes and device commands the host's MQTT resources declare.
      {:ash_mqtt, github: "soot-iot/ash_mqtt", branch: "main", optional: true},
      {:igniter, "~> 0.9", optional: true},

      # Dev / test
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:dialyxir, "~> 1.4", only: [:dev, :test], runtime: false},
      {:lazy_html, ">= 0.1.0", only: :test},
      {:ex_doc, "~> 0.40", only: [:dev], runtime: false},
      {:mix_audit, "~> 2.1", only: [:dev, :test], runtime: false},
      {:sobelow, "~> 0.19", only: [:dev, :test], runtime: false},
      {:usage_rules, "~> 1.3", only: [:dev], runtime: false}
    ]
  end
end
