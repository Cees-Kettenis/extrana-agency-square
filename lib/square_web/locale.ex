defmodule SquareWeb.Locale do
  @moduledoc "Resolve a browser's language for HTTP and the signed LiveView session."
  import Plug.Conn
  alias Square.I18n

  def init(opts), do: opts

  def call(conn, _) do
    conn = fetch_cookies(conn)
    language = I18n.normalize(conn.req_cookies["square_locale"])
    I18n.put_locale(language)
    conn |> put_resp_header("content-language", language) |> assign(:locale, language)
  end

  def session(conn, _opts), do: put_session(conn, :locale, conn.assigns.locale)

  def on_mount(:default, _, session, socket) do
    I18n.put_locale(session["locale"])
    {:cont, socket}
  end
end
