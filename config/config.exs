# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :phoenix, :filter_parameters, [
  "password",
  "setup_code",
  "token",
  "receipt",
  "discovery_key",
  "portal_key",
  "draft"
]

config :square,
  currency: "RM",
  utc_offset: 8 * 60 * 60,
  time_zone: "Asia/Kuala_Lumpur",
  public_agency_id: 1,
  agency_name: "Straits Realty",
  market: "Malaysia",
  map_bounds: [[0.8, 99.5], [7.4, 119.4]],
  ecto_repos: [Square.Repo],
  generators: [timestamp_type: :utc_datetime]

# Configure the endpoint
config :square, SquareWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: SquareWeb.ErrorHTML, json: SquareWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: Square.PubSub,
  live_view: [signing_salt: "tXn+Pjch"]

# Configure LiveView
config :phoenix_live_view,
  # the attribute set on all root tags. Used for Phoenix.LiveView.ColocatedCSS.
  root_tag_attribute: "phx-r"

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.25.4",
  square: [
    args:
      ~w(js/app.js --bundle --target=es2022 --outdir=../priv/static/assets/js --external:/fonts/* --external:/images/* --alias:@=.),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
