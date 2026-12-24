defmodule SquareWeb.PhotoController do
  use SquareWeb, :controller
  alias Square.{Accounts, Inventory}

  def show(conn, %{"id" => id}) do
    case Inventory.photo(Accounts.scope(get_session(conn)), id) do
      nil ->
        send_resp(conn, 404, "")

      file ->
        conn
        |> put_resp_header("cache-control", "private, no-store")
        |> put_resp_header("x-content-type-options", "nosniff")
        |> put_resp_content_type(MIME.from_path(file), nil)
        |> send_file(200, file)
    end
  end
end
