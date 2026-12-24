defmodule SquareWeb.MaintenanceController do
  use SquareWeb, :controller
  alias Square.{Accounts, Maintenance}

  def show(conn, %{"id" => id, "kind" => kind} = params) do
    viewer = Map.get_lazy(params, "token", fn -> Accounts.scope(get_session(conn)) end)

    conn =
      conn
      |> put_resp_header("cache-control", "private, no-store")
      |> put_resp_header("referrer-policy", "no-referrer")
      |> put_resp_header("x-content-type-options", "nosniff")

    case Maintenance.file(viewer, id, kind) do
      %{content: content, content_type: type} ->
        conn |> put_resp_content_type(type, nil) |> send_resp(200, content)

      _ ->
        send_resp(conn, 404, "")
    end
  end
end
