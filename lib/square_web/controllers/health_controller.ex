defmodule SquareWeb.HealthController do
  use SquareWeb, :controller

  def show(conn, _) do
    case Square.Repo.query("SELECT 1 FROM agencies LIMIT 1", [], timeout: 2_000, log: false) do
      {:ok, _} -> send_resp(conn, 200, "ok")
      {:error, _} -> send_resp(conn, 503, "unavailable")
    end
  rescue
    DBConnection.ConnectionError -> send_resp(conn, 503, "unavailable")
  end
end
