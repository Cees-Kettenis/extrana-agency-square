defmodule SquareWeb.RoleController do
  use SquareWeb, :controller
  alias Square.Accounts

  plug :require_browser_setup when action in [:setup, :register]

  defp require_browser_setup(conn, _) do
    host = get_sock_data(conn).address |> :inet.ntoa() |> to_string()

    cond do
      !Application.get_env(:square, :browser_setup, false) or !Accounts.unconfigured?() ->
        conn |> redirect(to: "/login") |> halt()

      conn.host in Application.get_env(:square, :local_http_hosts, ["localhost", host]) ->
        conn

      true ->
        conn |> send_resp(403, t("Open setup using the server address.")) |> halt()
    end
  end

  def setup(conn, _), do: setup_form(conn, %{}, nil)

  def register(conn, %{"staff" => params}) when is_map(params) do
    case Accounts.register_manager(params) do
      {:ok, token} ->
        conn |> renew() |> put_session(:staff_token, token) |> redirect(to: "/today")

      {:error, %Ecto.Changeset{}} ->
        setup_form(conn, params, t("Check your name and work email."))

      {:error, message} ->
        setup_form(conn, params, message)
    end
  end

  def register(conn, _), do: redirect(conn, to: "/setup")

  defp setup_form(conn, params, error) do
    fields = Map.take(params, ~w(name agency_name email))

    render(conn, :setup,
      page_title: t("Agency setup"),
      form: Phoenix.Component.to_form(fields, as: :staff),
      error: error
    )
  end

  def switch(conn, params) do
    id = Square.Dashboard.id(params["actor_id"])

    if Enum.any?(Accounts.demo_roles(), &(&1.id == id)) do
      conn |> renew() |> put_session(:actor_id, id) |> redirect(to: "/today")
    else
      send_resp(conn, 403, t("This role is unavailable."))
    end
  end

  def sign_in(conn, %{"staff" => params}) when is_map(params) do
    case Accounts.sign_in(params) do
      {:ok, token} ->
        conn |> renew() |> put_session(:staff_token, token) |> redirect(to: "/today")

      {:error, msg} ->
        conn |> put_flash(:error, msg) |> redirect(to: "/login")
    end
  end

  def sign_in(conn, _), do: redirect(conn, to: "/login")

  def activate(conn, %{"staff" => params}) when is_map(params) do
    case Accounts.activate(params) do
      {:ok, _} ->
        conn
        |> renew()
        |> put_flash(:info, t("Password saved. Sign in to continue."))
        |> redirect(to: "/login")

      {:error, msg} ->
        conn |> put_flash(:error, msg) |> redirect(to: "/activate")
    end
  end

  def activate(conn, _), do: redirect(conn, to: "/activate")

  def password(conn, %{"staff" => params}) when is_map(params) do
    with %Square.Scope{} = s <- Accounts.scope(get_session(conn)),
         {:ok, _} <- Accounts.change_password(s, params) do
      conn
      |> renew()
      |> put_flash(:info, t("Password updated. Sign in again on each device."))
      |> redirect(to: "/login")
    else
      {:error, msg} -> conn |> put_flash(:error, msg) |> redirect(to: "/account")
      _ -> redirect(conn, to: "/login")
    end
  end

  def password(conn, _), do: redirect(conn, to: "/account")

  def logout(conn, _), do: conn |> renew() |> redirect(to: "/login")

  defp renew(conn) do
    Accounts.sign_out(get_session(conn, :staff_token))
    Plug.CSRFProtection.delete_csrf_token()
    conn |> configure_session(renew: true) |> clear_session()
  end
end
