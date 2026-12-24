defmodule SquareWeb.AppointmentsController do
  use SquareWeb, :controller
  alias Square.{Accounts, Scope}
  alias Square.Appointments.Feed

  def export(conn, _) do
    case Accounts.scope(get_session(conn)) do
      %Scope{} = scope -> serve(conn, Feed.render(scope, :download))
      nil -> redirect(conn, to: "/login")
    end
  end

  def feed(conn, %{"token" => token}) do
    case Feed.subscription(token) do
      nil -> send_resp(conn, 404, "")
      data -> serve(conn, data)
    end
  end

  defp serve(conn, data) do
    conn
    |> put_resp_header("cache-control", "private, no-store")
    |> send_download({:binary, data}, filename: "viewings.ics", content_type: "text/calendar")
  end
end
