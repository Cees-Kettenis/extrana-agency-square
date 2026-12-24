import Config

config :square,
       :map_tile_url,
       System.get_env("MAP_TILE_URL", "https://tile.openstreetmap.org/{z}/{x}/{y}.png")

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/square start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
if System.get_env("PHX_SERVER") do
  config :square, SquareWeb.Endpoint, server: true
end

config :square, SquareWeb.Endpoint,
  http: [port: String.to_integer(System.get_env("PORT", "4000"))]

private_ip! = fn host ->
  case :inet.parse_ipv4strict_address(String.to_charlist(host)) do
    {:ok, {10, _, _, _} = ip} -> ip
    {:ok, {172, b, _, _} = ip} when b in 16..31 -> ip
    {:ok, {192, 168, _, _} = ip} -> ip
    _ -> raise "Use this computer's private LAN IPv4 address."
  end
end

if config_env() == :dev and not is_nil(System.get_env("SQUARE_LAN_IP")) do
  host = System.fetch_env!("SQUARE_LAN_IP")
  port = String.to_integer(System.get_env("PORT", "4000"))

  ip = private_ip!.(host)

  directory = Path.expand("~/.local/share/agency-square")
  File.mkdir_p!(directory)
  File.chmod!(directory, 0o700)
  key = Path.join(directory, "lan.key")

  case File.open(key, [:write, :exclusive], fn file ->
         File.chmod!(key, 0o600)
         IO.binwrite(file, Base.encode64(:crypto.strong_rand_bytes(64)))
       end) do
    {:ok, :ok} -> :ok
    {:error, :eexist} -> :ok
    _ -> raise "Cannot create the LAN signing key"
  end

  config :square, SquareWeb.Endpoint,
    http: [ip: ip, port: port],
    url: [host: host, port: port, scheme: "http"],
    check_origin: ["http://#{host}:#{port}"],
    secret_key_base: File.read!(key)
end

if config_env() == :dev and is_nil(System.get_env("SQUARE_LAN_IP")) do
  # Reload browser tabs when matching files change.
  config :square, SquareWeb.Endpoint,
    live_reload: [
      web_console_logger: true,
      patterns: [
        # Static assets, except user uploads
        ~r"priv/static/(?!uploads/).*\.(js|css|png|jpeg|jpg|gif|svg)$"E,
        # Gettext translations
        ~r"priv/gettext/.*\.po$"E,
        # Router, Controllers, LiveViews and LiveComponents
        ~r"lib/square_web/router\.ex$"E,
        ~r"lib/square_web/(controllers|live|components)/.*\.(ex|heex)$"E
      ]
    ]
end

if config_env() != :test do
  agency_id = String.to_integer(System.get_env("SQUARE_AGENCY_ID", "2"))
  if agency_id <= 1, do: raise("Choose an agency ID above 1 for a private workspace.")

  config :square,
    demo: false,
    scheduler: true,
    local_backup: config_env() == :dev,
    public_agency_id: agency_id,
    agency_name: System.get_env("SQUARE_AGENCY_NAME", "Agency Square")
end

if config_env() == :prod do
  database_url =
    System.get_env("DATABASE_URL") ||
      raise """
      environment variable DATABASE_URL is missing.
      For example: ecto://USER:PASS@HOST/DATABASE
      """

  maybe_ipv6 = if System.get_env("ECTO_IPV6") in ~w(true 1), do: [:inet6], else: []

  config :square, Square.Repo,
    # ssl: true,
    url: database_url,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10"),
    # For machines with several cores, consider starting multiple pools of `pool_size`
    # pool_count: 4,
    socket_options: maybe_ipv6

  # The secret key base is used to sign/encrypt cookies and other secrets.
  # A default value is used in config/dev.exs and config/test.exs but you
  # want to use a different value for prod and you most likely don't want
  # to check this value into version control, so we use an environment
  # variable instead.
  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      You can generate one by calling: mix phx.gen.secret
      """

  config :square, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")
  config :square, SquareWeb.Endpoint, secret_key_base: secret_key_base

  public_host = System.get_env("PHX_HOST")
  http_host = System.get_env("SQUARE_HTTP_HOST")

  if public_host in [nil, ""] and http_host do
    hosts =
      case http_host do
        "127.0.0.1" ->
          ["localhost", "127.0.0.1"]

        host ->
          private_ip!.(host)
          [host]
      end

    port = String.to_integer(System.get_env("SQUARE_PORT", "4000"))
    config :square, browser_setup: true, local_http_hosts: hosts

    config :square, SquareWeb.Endpoint,
      url: [host: hd(hosts), port: port, scheme: "http"],
      http: [ip: {0, 0, 0, 0}],
      check_origin: Enum.map(hosts, &"http://#{&1}:#{port}")
  else
    config :square, SquareWeb.Endpoint,
      url: [host: public_host || "example.com", port: 443, scheme: "https"],
      http: [ip: {0, 0, 0, 0, 0, 0, 0, 0}]
  end
end
