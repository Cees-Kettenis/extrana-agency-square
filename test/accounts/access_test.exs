defmodule Square.Accounts.AccessTest do
  use SquareWeb.ConnCase
  import Phoenix.LiveViewTest
  import Ecto.Query
  alias Square.{Accounts, Demo, Scope, Repo}
  alias Square.Accounts.Member

  @moduletag :guest
  @invite %{"name" => "Alya Tan", "email" => "alya@example.invalid", "role" => "agent"}
  @pass "a private test password"
  @credentials %{"email" => "ALYA@example.invalid", "password" => @pass}

  setup do
    %{manager: Demo.reset!()}
  end

  defp activate(code),
    do:
      Accounts.activate(%{
        "setup_code" => code,
        "password" => @pass,
        "password_confirmation" => @pass
      })

  defp onboard(s) do
    {:ok, %{code: code}} = Accounts.invite(s, @invite)
    assert {:ok, _} = activate(code)
    {:ok, token} = Accounts.sign_in(@credentials)
    {Accounts.scope(%{"staff_token" => token}), token}
  end

  test "public pages, sign in and sign out", %{conn: conn, manager: s} do
    assert {:ok, public, _} = live(conn, "/")
    assert has_element?(public, "#theme option[value=system][selected]")
    assert {:ok, login, _} = live(conn, "/login")
    assert has_element?(login, "#demo-role-1")
    assert {:error, {:redirect, %{to: "/login"}}} = live(conn, "/today")
    {a, _} = onboard(s)
    logged = post(conn, "/login", %{"staff" => @credentials})
    assert redirected_to(logged) == "/today"
    assert Accounts.scope(get_session(logged)) == a
    assert {:ok, view, _} = live(recycle(logged), "/account")
    assert has_element?(view, "#change-password")
    refute has_element?(view, "a[href='/team']")
    assert {:error, {:redirect, %{to: "/today"}}} = live(recycle(logged), "/team")
    assert redirected_to(post(recycle(logged), "/logout")) == "/login"
    refute Accounts.scope(get_session(logged))
    assert_redirect(view, "/login")
  end

  test "invite, role changes, reset, handover and restore", %{manager: s, conn: conn} do
    {:ok, v, _} = live(init_test_session(conn, %{"actor_id" => 1}), "/team")
    v |> element("#invite-member") |> render_click()
    v |> form("#invite-form", member: @invite) |> render_submit()
    assert has_element?(v, "#setup-code")
    m = Repo.get_by!(Member, email: @invite["email"])
    refute Scope.agent?(s, m.id)

    assert {:error, %Ecto.Changeset{}} =
             Accounts.invite(s, Map.put(@invite, "email", @credentials["email"]))

    assert {:ok, %{code: code}} = Accounts.update(s, m.id, %{"action" => "reset"})
    assert {:ok, _} = activate(code)
    assert {:error, _} = activate(code)
    assert {:ok, token} = Accounts.sign_in(@credentials)
    session = %{"staff_token" => token}
    assert Scope.agent?(s, m.id)
    assert {:ok, agent, _} = live(init_test_session(build_conn(), session), "/today")
    v |> element("#edit-member-#{m.id}") |> render_click()
    v |> form("#role-form", member: %{role: "manager"}) |> render_submit()
    assert_redirect(agent, "/login")
    assert Scope.manager?(Scope.fetch(1, m.id))
    refute Accounts.scope(session)
    assert {:ok, %{code: code}} = Accounts.update(s, m.id, %{"action" => "reset"})
    refute match?({:ok, _}, Accounts.sign_in(@credentials))
    assert {:ok, _} = activate(code)
    assert {:ok, _} = Accounts.update(s, m.id, %{"action" => "disable", "replacement_id" => "2"})
    refute Scope.agent?(s, m.id)
    assert {:error, _} = Accounts.sign_in(@credentials)
    assert {:ok, %{code: code}} = Accounts.update(s, m.id, %{"action" => "restore"})
    assert {:ok, _} = activate(code)
    assert Scope.manager?(Scope.fetch(1, m.id))
  end

  test "expiry, validation and password rotation", %{manager: s} do
    {:ok, %{code: code}} = Accounts.invite(s, @invite)

    assert {:error, _} =
             Accounts.activate(%{
               "setup_code" => code,
               "password" => "short",
               "password_confirmation" => "short"
             })

    Repo.update_all(from(m in Member, where: m.email == ^@invite["email"]),
      set: [setup_until: ~U[2000-01-01 00:00:00Z]]
    )

    assert {:error, _} = activate(code)
    m = Repo.get_by!(Member, email: @invite["email"])
    {:ok, %{code: code}} = Accounts.update(s, m.id, %{"action" => "reset"})
    {:ok, _} = activate(code)
    {:ok, token} = Accounts.sign_in(@credentials)
    Repo.update_all("staff_sessions", set: [expires_at: ~U[2000-01-01 00:00:00Z]])
    refute Accounts.scope(%{"staff_token" => token})
    {:ok, token} = Accounts.sign_in(@credentials)
    session = %{"staff_token" => token}
    a = Accounts.scope(session)
    new = "different password"
    params = %{"password" => new, "password_confirmation" => new}
    assert {:error, _} = Accounts.change_password(a, params)
    assert {:ok, _} = Accounts.change_password(a, Map.put(params, "current_password", @pass))
    refute Accounts.scope(session)
    assert {:error, _} = Accounts.sign_in(@credentials)
    assert {:ok, _} = Accounts.sign_in(Map.put(@credentials, "password", new))
  end

  test "agents, self changes, foreign ids and stale managers are denied", %{manager: s} do
    {a, _} = onboard(s)
    assert Accounts.team(a) == []
    assert {:error, _} = Accounts.invite(a, @invite)
    assert {:error, _} = Accounts.update(s, s.actor_id, %{"action" => "role", "role" => "agent"})
    Repo.insert_all("agencies", [%{id: 45, name: "Other", clock: ~U[2027-05-04 01:00:00Z]}])
    Repo.insert_all("actors", [%{id: 46, agency_id: 45, name: "Other", role: "agent"}])
    assert {:error, _} = Accounts.update(s, 46, %{"action" => "role", "role" => "manager"})

    assert {:error, _} =
             Accounts.update(s, a.actor_id, %{"action" => "disable", "replacement_id" => "46"})

    assert {:ok, _} = Accounts.update(s, a.actor_id, %{"action" => "role", "role" => "manager"})
    old = Scope.fetch(1, a.actor_id)
    assert {:ok, _} = Accounts.update(s, a.actor_id, %{"action" => "role", "role" => "agent"})
    assert {:error, _} = Accounts.update(old, 2, %{"action" => "role", "role" => "manager"})
    assert Accounts.team(old) == []
  end

  test "editing an email requires a new setup and cannot change the role", %{manager: s} do
    {m, token} = onboard(s)
    email = "updated@example.invalid"

    assert {:ok, %{code: code}} =
             Accounts.update(s, m.actor_id, %{
               "action" => "profile",
               "email" => email,
               "name" => "New Name",
               "role" => "manager"
             })

    refute Accounts.scope(%{"staff_token" => token})
    assert {:error, _} = Accounts.sign_in(@credentials)
    assert {:ok, _} = activate(code)
    assert {:ok, new} = Accounts.sign_in(%{@credentials | "email" => email})
    assert %{name: "New Name", role: :agent} = Accounts.scope(%{"staff_token" => new})
  end

  test "failed sign-ins temporarily lock a password", %{manager: s} do
    {_, _} = onboard(s)

    for _ <- 1..5,
        do: assert({:error, _} = Accounts.sign_in(%{@credentials | "password" => "wrong"}))

    assert {:error, _} = Accounts.sign_in(@credentials)

    Repo.update_all(from(m in Member, where: m.email == ^@invite["email"]),
      set: [locked_until: ~U[2000-01-01 00:00:00Z]]
    )

    assert {:ok, _} = Accounts.sign_in(@credentials)
  end

  test "pilot is separate from demo and has no bypass", %{conn: conn, manager: s} do
    {_, token} = onboard(s)
    Application.put_env(:square, :demo, false)
    Application.put_env(:square, :public_agency_id, 25)

    on_exit(fn ->
      Application.put_env(:square, :public_agency_id, 1)
      Application.put_env(:square, :demo, true)
    end)

    refute Accounts.scope(%{"actor_id" => 1})
    refute Accounts.scope(%{"staff_token" => token})
    assert post(conn, "/role", %{"actor_id" => "1"}).status == 403
    assert {:ok, %{code: old}} = Accounts.bootstrap(@invite)
    assert {:error, _} = Accounts.bootstrap(@invite)
    assert {:ok, %{code: code}} = Accounts.reissue_first(@invite["email"])
    assert {:error, _} = activate(old)
    assert {:ok, _} = activate(code)
    assert {:ok, token} = Accounts.sign_in(@credentials)
    login = init_test_session(conn, %{"staff_token" => token})
    assert {:error, {:redirect, %{to: "/today"}}} = live(login, "/demo")
    assert {:ok, v, _} = live(login, "/today")
    assert has_element?(v, "a[href='/team']")
    refute has_element?(v, "a[href='/demo']")
    assert {:ok, ops, _} = live(login, "/operations")
    refute has_element?(ops, "#reset")
    refute has_element?(ops, "#advance")
    ops |> element("#run") |> render_click()
    assert has_element?(ops, "[role=status]")
    assert {:ok, v, _} = live(login, "/team")
    refute has_element?(v, "#team-1")
    assert {:error, _} = Accounts.reissue_first(@invite["email"])

    for path <-
          ~w(/ /calendar /listings /contacts /owners /messages /enquiries /rentals /activity /account) do
      assert {:ok, _, _} = live(login, path)
    end
  end
end
