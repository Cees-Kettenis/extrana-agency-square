# Standalone loopback server for browser tests. Never use the workspace database.
true = Mix.env() == :test
repo = Application.fetch_env!(:square, Square.Repo)
"extrana_square_testbrowser" = repo[:database]
Application.put_env(:square, Square.Repo, Keyword.delete(repo, :pool))

endpoint = SquareWeb.Endpoint
opts = Application.fetch_env!(:square, endpoint)

Application.put_env(
  :square,
  endpoint,
  Keyword.merge(opts,
    server: true,
    http: [ip: {127, 0, 0, 1}, port: 4000],
    url: [host: "localhost", port: 4000, scheme: "http"],
    secret_key_base: Base.encode64(:crypto.strong_rand_bytes(64))
  )
)

case System.argv() do
  ["workspace"] ->
    Application.put_env(:square, :demo, false)
    Application.put_env(:square, :public_agency_id, System.system_time(:microsecond))
    Application.put_env(:square, :agency_name, "Isolated workspace test")
    System.put_env("SQUARE_PHOTO_DIR", Path.expand("tmp/browser-photos"))

  ["fixtures"] ->
    :ok

  _ ->
    raise "Select workspace or fixtures"
end

{:ok, _} = Application.ensure_all_started(:square)
if Square.Scope.enabled?(), do: Square.Demo.reset!()
