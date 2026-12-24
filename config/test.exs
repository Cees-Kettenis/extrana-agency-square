import Config
config :square, demo: true, browser_setup: true, fixture_routes: true

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
config :square, Square.Repo,
  username: "postgres",
  password: "postgres",
  hostname: "localhost",
  socket_dir: Path.expand("../tmp/pgsock", __DIR__),
  port: 55438,
  database: "extrana_square_test#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: System.schedulers_online() * 2

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :square, SquareWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "/292pzcw0qXFDdP7WF861EPvRJGSqRe8BE5soOaV033C7sBNU2PzrMpb1i7fy68x",
  server: false

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Enable helpful, but potentially expensive runtime checks
config :phoenix_live_view,
  enable_expensive_runtime_checks: true

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true
