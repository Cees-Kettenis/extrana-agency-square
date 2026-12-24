defmodule Square.Scenarios.IsolationTest do
  use SquareWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Square.{
    Clock,
    Communications,
    CRM,
    Demo,
    Inventory,
    Rentals,
    Repo,
    Scope,
    Tasks,
    Viewings
  }

  setup do
    s = Demo.reset!()

    Repo.insert_all("agencies", [
      %{id: 92, name: "Second Agency", clock: ~U[2027-05-04 01:00:00Z]}
    ])

    Repo.insert_all("actors", [%{id: 93, agency_id: 92, name: "Manager Two", role: "manager"}])
    second = Scope.fetch(92, 93)

    {:ok, record} =
      CRM.create_contact(second, %{
        "name" => "Cora Lake",
        "email" => "cora@example.invalid",
        "agent_id" => "93",
        "roles" => ["renter"]
      })

    %{s: s, second: second, record: record}
  end

  test "each agency can only open its own records, including direct contact URLs", %{
    conn: conn,
    s: s,
    second: other,
    record: record
  } do
    assert Scope.manager?(other)
    assert CRM.contact(other, record.id).name == record.name
    refute CRM.contact(s, record.id)
    refute CRM.contact(other, 105)
    refute CRM.enquiry(other, 501)
    refute Rentals.ledger(other, 601)
    refute Inventory.space(other, 303)
    refute Inventory.public_listing(other.agency_id, 403)
    assert [] == Viewings.for_enquiry(other, 502)
    assert [] == Communications.for_contact(other, 101)
    assert [] == Tasks.for_contact(other, 105)
    assert [] == CRM.search(s, "Cora Lake")

    # Query parameters and a valid but foreign actor ID cannot select a different agency.
    assert post(conn, "/role", %{"actor_id" => "93", "agency_id" => "92"}).status == 403
    assert {:error, :forbidden} = Demo.run(other)
    assert {:error, :forbidden} = Demo.advance(Scope.demo(2), 7)
    assert_denied(conn, "/contacts/#{record.id}?agency_id=92&actor_id=93", record.name)

    assert_denied(
      init_test_session(conn, %{"actor_id" => 93}),
      "/contacts/#{record.id}",
      record.name
    )

    assert {:error, _} = CRM.update_enquiry(other, 501, %{"note" => "Should never save"})
    assert CRM.enquiry(s, 501).status == "new"
  end

  test "the manager confirms reset and an agent cannot invoke the reset event", %{
    conn: conn,
    s: s,
    second: other,
    record: record
  } do
    {:ok, _} = Demo.advance(s, 1)
    {:ok, agent, _} = live(init_test_session(conn, %{"actor_id" => 2}), "/demo")
    refute has_element?(agent, "#reset")
    refute has_element?(agent, "#run")
    render_click(agent, "reset")
    render_click(agent, "restore")
    assert Clock.today(s) == ~D[2027-05-05]

    {:ok, manager, _} = live(conn, "/demo")
    refute has_element?(manager, "#restore")
    render_click(manager, "restore")
    assert Clock.today(s) == ~D[2027-05-05]
    manager |> element("#reset") |> render_click()
    assert has_element?(manager, "#restore")
    manager |> element("#restore") |> render_click()
    assert_redirect(manager, "/today")
    assert Clock.today(s) == ~D[2027-05-04]
    assert CRM.contact(other, record.id).name == record.name
  end

  test "PostgreSQL rejects a direct cross-agency link even if a caller bypasses the context", %{
    record: record
  } do
    Repo.query!("SET CONSTRAINTS ALL IMMEDIATE")

    error =
      assert_raise Postgrex.Error, fn ->
        Repo.query!("UPDATE enquiries SET contact_id = $1 WHERE id = 501", [record.id])
      end

    assert error.postgres.code == :foreign_key_violation
    assert error.postgres.constraint == "enquiries_agency_contact_id_fk"
  end

  test "replay restores the demo data without touching another agency", %{
    s: s,
    second: other,
    record: record
  } do
    original = snapshot(s)

    assert {:ok, _} =
             CRM.update_enquiry(s, 501, %{"status" => "lost", "reason" => "Changed plans"})

    assert {:ok, _} = Demo.advance(s, 7)
    assert {:ok, _} = Demo.run(s)
    refute snapshot(s) == original

    for _ <- 1..2 do
      assert snapshot(Demo.reset!()) == original
      Repo.query!("SET CONSTRAINTS ALL IMMEDIATE")
      Repo.query!("SET CONSTRAINTS ALL DEFERRED")
      assert CRM.contact(other, record.id).name == record.name
      assert Scope.fetch(92, 93) == other
    end
  end

  defp snapshot(s) do
    filters = %{agent_id: nil, property_id: nil, date: Clock.today(s)}

    %{
      clock: Clock.now(s),
      agents: Scope.agents(s),
      contacts: CRM.contacts(s) |> Enum.map(& &1.id) |> Enum.sort(),
      listings: Inventory.published(s.agency_id) |> Enum.map(& &1.id) |> Enum.sort(),
      unanswered: CRM.today(s, filters),
      arrears: Rentals.today(s, filters),
      calendar: Viewings.today(s, filters),
      messages:
        Communications.messages(s)
        |> Enum.map(&{&1.source_type, &1.source_id, &1.status, &1.due_at})
        |> Enum.sort(),
      tasks: Tasks.open(s) |> Enum.map(&{&1.key, &1.due_on, &1.status}) |> Enum.sort()
    }
  end

  defp assert_denied(conn, path, name) do
    case live(conn, path) do
      {:ok, view, _} ->
        refute has_element?(view, "main", name)
        refute has_element?(view, "main input[value='#{name}']")

      {:error, {kind, %{to: dest}}} ->
        assert kind in [:redirect, :live_redirect]
        refute dest == path
    end
  end
end
