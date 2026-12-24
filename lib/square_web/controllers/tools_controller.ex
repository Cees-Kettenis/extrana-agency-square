defmodule SquareWeb.ToolsController do
  use SquareWeb, :controller

  def export(conn, %{"kind" => kind}) do
    case Square.Tools.export(Square.Accounts.scope(get_session(conn)), kind) do
      {:ok, csv} ->
        conn
        |> put_resp_header("cache-control", "private, no-store")
        |> send_download({:binary, csv}, filename: "#{kind}.csv", content_type: "text/csv")

      {:error, :forbidden} ->
        send_resp(conn, 403, t("Manager sign-in required."))

      _ ->
        send_resp(conn, 404, "")
    end
  end
end
