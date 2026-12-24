defmodule SquareWeb.DiscoverySession do
  @moduledoc "Anonymous browser identity for the visitor's saved homes and alerts."
  import Plug.Conn
  @cookie "_square_saved"
  @ttl 180 * 86_400

  def init(opts), do: opts

  def call(%{method: "GET", path_info: path} = conn, _opts)
      when path == [] or hd(path) in ["homes", "saved", "compare", "visit", "brochure"] do
    conn =
      conn
      |> fetch_cookies(signed: [@cookie])
      |> put_resp_header("cache-control", "private, no-store")

    case conn.cookies[@cookie] do
      key when is_binary(key) and byte_size(key) == 32 ->
        put_session(conn, :discovery_key, key)

      _ ->
        key = Base.url_encode64(:crypto.strong_rand_bytes(24), padding: false)

        conn
        |> put_resp_cookie(@cookie, key,
          sign: true,
          secure: conn.scheme == :https,
          max_age: @ttl,
          same_site: "Lax",
          http_only: true
        )
        |> put_session(:discovery_key, key)
    end
  end

  def call(conn, _opts), do: conn
end
