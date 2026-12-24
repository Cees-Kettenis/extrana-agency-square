defmodule SquareWeb.BrandController do
  use SquareWeb, :controller

  def logo(conn, %{"id" => key}) do
    case Square.Brand.logo(key) do
      nil ->
        send_resp(conn, 404, "")

      png ->
        conn
        |> put_resp_content_type("image/png", nil)
        |> put_resp_header("cache-control", "no-store")
        |> send_resp(200, png)
    end
  end
end
