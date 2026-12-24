defmodule SquareWeb.PassportController do
  use SquareWeb, :controller
  alias Square.{Accounts, Passport}

  def show(conn, %{"id" => id} = params) do
    access =
      case Map.fetch(params, "token") do
        {:ok, value} when is_binary(value) -> value
        {:ok, _} -> nil
        :error -> Accounts.scope(get_session(conn))
      end

    conn =
      conn
      |> put_resp_header("cache-control", "private, no-store")
      |> put_resp_header("referrer-policy", "no-referrer")
      |> put_resp_header("x-content-type-options", "nosniff")
      |> put_resp_header("content-security-policy", "default-src 'none'; sandbox")

    case Passport.file(access, id) do
      nil ->
        send_resp(conn, 404, "")

      {kind, path} ->
        disposition = if kind == "document", do: "attachment", else: "inline"

        conn
        |> put_resp_header(
          "content-disposition",
          ~s(#{disposition}; filename="property-#{id}#{Path.extname(path)}")
        )
        |> put_resp_content_type(MIME.from_path(path), nil)
        |> send_file(200, path)
    end
  end
end
