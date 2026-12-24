defmodule Square.Accounts.SetupTest do
  use SquareWeb.ConnCase
  import Phoenix.LiveViewTest
  alias Square.Accounts
  @moduletag :guest

  @staff %{
    "name" => "Alya Tan",
    "agency_name" => "Island Realty",
    "email" => "alya@example.invalid",
    "password" => "a long test password",
    "password_confirmation" => "a long test password",
    "role" => "agent"
  }

  setup %{conn: conn} do
    old_id = Application.fetch_env!(:square, :public_agency_id)
    old_mode = Application.fetch_env!(:square, :demo)
    Application.put_env(:square, :demo, false)
    Application.put_env(:square, :public_agency_id, 788)

    on_exit(fn ->
      Application.put_env(:square, :demo, old_mode)
      Application.put_env(:square, :public_agency_id, old_id)
    end)

    %{conn: %{conn | host: "localhost"}}
  end

  test "disabled browser setup blocks both the form and registration", %{conn: conn} do
    previous = Application.fetch_env!(:square, :browser_setup)
    Application.put_env(:square, :browser_setup, false)
    on_exit(fn -> Application.put_env(:square, :browser_setup, previous) end)
    assert redirected_to(get(conn, "/setup")) == "/login"
    assert redirected_to(post(conn, "/setup", staff: @staff)) == "/login"
    assert Accounts.unconfigured?()
  end

  test "another device can set up the first manager exactly once", %{conn: conn} do
    remote =
      %{conn | remote_ip: {192, 168, 1, 12}, host: "192.168.1.10"}
      |> Plug.Test.put_sock_data(%{address: {192, 168, 1, 10}, port: 4000})

    assert get(remote, "/setup").status == 200
    assert post(%{conn | host: "foreign.invalid"}, "/setup", staff: @staff).status == 403
    assert Accounts.unconfigured?()
    assert {:error, {:redirect, %{to: "/setup"}}} = live(conn, "/login")
    assert get(conn, "/setup").status == 200
    assert post(conn, "/setup", staff: %{@staff | "email" => "invalid"}).status == 200
    assert Accounts.unconfigured?()
    logged = post(remote, "/setup", staff: @staff)
    assert redirected_to(logged) == "/today"
    assert %{role: :manager, agency_id: 788} = Accounts.scope(get_session(logged))
    assert Accounts.agency_name() == "Island Realty"
    refute Accounts.unconfigured?()
    assert redirected_to(get(remote, "/setup")) == "/login"
    assert redirected_to(post(conn, "/setup", staff: @staff)) == "/login"
    assert {:ok, login, _} = live(conn, "/login")
    refute has_element?(login, ".auth-demo")
    assert {:ok, view, _} = live(recycle(logged), "/today")
    refute has_element?(view, "#metric-overdue")
    assert has_element?(view, "#first-invite[href='/team?invite=1']")

    {:ok, contact, _} =
      view |> element("#first-property") |> render_click() |> follow_redirect(recycle(logged))

    assert has_element?(contact, "#role-owner[checked]")

    {:ok, listing, _} =
      contact
      |> form("#contact-editor",
        contact: %{"name" => "Owner One", "email" => "one@example.invalid"}
      )
      |> render_submit()
      |> follow_redirect(recycle(logged))

    assert has_element?(listing, "#listing_owner_id option[selected]", "Owner One")
    assert {:ok, page, _} = live(conn, "/")
    assert has_element?(page, ".sq-wordmark", "Island Realty")
    refute has_element?(page, "#home-filters")
  end
end
