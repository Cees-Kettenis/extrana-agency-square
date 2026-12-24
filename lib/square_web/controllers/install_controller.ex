defmodule SquareWeb.InstallController do
  use SquareWeb, :controller
  import Phoenix.Component, only: [sigil_H: 2]

  @worker_path Path.expand("../../../priv/pwa/sw.js", __DIR__)
  @manifest_path Path.expand("../../../priv/pwa/manifest.webmanifest", __DIR__)
  @external_resource @worker_path
  @external_resource @manifest_path
  @worker File.read!(@worker_path)
  @manifest @manifest_path |> File.read!() |> Jason.decode!()

  def manifest(conn, _) do
    shortcuts = [
      %{name: t("Today's work"), url: "/today"},
      %{name: t("Calendar"), url: "/calendar"},
      %{name: t("New enquiry"), url: "/enquiries?new=1"}
    ]

    data = Map.merge(@manifest, %{"lang" => locale(), "shortcuts" => shortcuts})
    respond(conn, "application/manifest+json", Jason.encode!(data))
  end

  def worker(conn, _) do
    pages =
      for language <- Square.I18n.locales(), into: %{} do
        html =
          Square.I18n.in_locale(language, fn ->
            offline(%{}) |> Phoenix.HTML.Safe.to_iodata() |> IO.iodata_to_binary()
          end)

        {language, html}
      end

    respond(conn, "text/javascript", [
      "const offlinePages = ",
      Jason.encode!(pages),
      "\n",
      @worker
    ])
  end

  defp respond(conn, type, data) do
    conn
    |> put_resp_header("cache-control", "private, no-cache")
    |> put_resp_header("vary", "Cookie")
    |> put_resp_content_type(type)
    |> send_resp(200, data)
  end

  defp offline(assigns) do
    ~H"""
    <!doctype html>
    <html lang={locale()}>
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width" />
        <title>{t("Reconnect")} · Agency Square</title>
        <style>
          body{color-scheme:light dark;background:Canvas;color:CanvasText;font:1rem/1.5 system-ui;margin:12vh auto;width:min(90%,28rem)}
        </style>
      </head>
      <body>
        <h1>{t("Connection lost")}</h1>
        <p>{t("Reconnect to the agency network to see the latest records.")}</p>
        <a href="">{t("Try again")}</a>
      </body>
    </html>
    """
  end
end
