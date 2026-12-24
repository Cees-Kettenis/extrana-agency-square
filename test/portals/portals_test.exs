defmodule Square.PortalsTest do
  use Square.DataCase, async: true
  alias Square.{Activity, Demo, Maintenance, Portals, Repo, Scope, Statements}
  alias Square.Portals.Grant
  alias Square.CRM.Contact

  setup do
    %{manager: Demo.reset!()}
  end

  test "only an assigned agent or manager issues the requested role, with no token in history", %{
    manager: s
  } do
    assert {:error, :forbidden} = Portals.issue(Scope.demo(3), 101, "owner")
    assert {:error, :forbidden} = Portals.issue(s, 101, "tenant")
    assert {:error, :forbidden} = Portals.issue(s, 104, "manager")
    assert {:ok, token} = Portals.issue(Scope.demo(2), 101, "owner")
    assert {:ok, %{contact_id: 101, agency_id: 1, role: "owner"}} = Portals.resolve(token)
    grant = Repo.one!(Grant)
    refute grant.digest == token
    refute inspect(Activity.list(s, "contact", 101)) =~ token
    assert {:error, :forbidden} = Portals.revoke(Scope.demo(3), 101, "owner")
    assert {:ok, _} = Portals.resolve(token)
    assert {:ok, replacement} = Portals.issue(s, 101, "owner")
    assert {:error, :unavailable} = Portals.resolve(token)
    assert {:ok, _} = Portals.resolve(replacement)
    assert {:ok, :revoked} = Portals.revoke(s, 101, "owner")
    assert {:error, :unavailable} = Portals.resolve(replacement)
  end

  test "expiry and loss of a role both end access", %{manager: s} do
    {:ok, token} = Portals.issue(s, 104, "tenant")
    {:ok, _} = Demo.advance(s, 7)
    assert {:error, :unavailable} = Portals.resolve(token)
    {:ok, replacement} = Portals.issue(s, 104, "tenant")
    contact = Repo.get!(Contact, 104)
    Repo.update!(Ecto.Changeset.change(contact, roles: ["buyer"]))
    Repo.update!(Ecto.Changeset.change(Repo.get!(Contact, 104), roles: ["tenant"]))
    assert {:error, :unavailable} = Portals.resolve(replacement)
  end

  test "only a manager can share a portfolio after work moves to another agent", %{manager: s} do
    a = Scope.demo(2)
    assert {:ok, token} = Portals.issue(a, 101, "owner")
    property = Repo.get!(Square.Inventory.Property, 204)
    Repo.update!(Ecto.Changeset.change(property, agent_id: 3))
    assert {:error, :unavailable} = Portals.resolve(token)
    assert {:error, :forbidden} = Portals.issue(a, 101, "owner")
    assert %{entries: [%{active: false, expires: %DateTime{}}]} = Portals.access(s, 101)
    assert {:ok, :revoked} = Portals.revoke(s, 101, "owner")
    assert {:ok, replacement} = Portals.issue(s, 101, "owner")
    assert {:ok, _} = Portals.resolve(replacement)
  end

  test "a grant from a different agency cannot resolve on this host", %{manager: s} do
    Repo.insert_all("agencies", [%{id: 92, name: "Other", clock: ~U[2027-05-04 01:00:00Z]}])
    Repo.insert_all("actors", [%{id: 93, agency_id: 92, name: "Other manager", role: "manager"}])
    other = Scope.fetch(92, 93)

    {:ok, contact} =
      Square.CRM.create_contact(other, %{
        "name" => "Other owner",
        "email" => "other-owner@example.invalid",
        "agent_id" => "93",
        "roles" => ["owner"]
      })

    assert {:error, :forbidden} = Portals.issue(s, contact.id, "owner")
    assert {:error, :forbidden} = Portals.issue(other, 101, "owner")
    token = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

    Repo.insert!(%Grant{
      agency_id: 92,
      contact_id: contact.id,
      issued_by: 93,
      role: "owner",
      digest: :crypto.hash(:sha256, token),
      expires_at: ~U[2027-06-01 00:00:00Z]
    })

    assert {:error, :unavailable} = Portals.resolve(token)
    assert {:error, :unavailable} = Portals.page(token)
    assert {:error, :unavailable} = Square.Statements.for_portal(token, %{})
    assert {:error, :forbidden} = Portals.revoke(s, contact.id, "owner")
  end

  test "only completed maintenance reduces net income in the month of completion", %{manager: s} do
    {:ok, owner} = Portals.issue(s, 101, "owner")
    {:ok, r} = Maintenance.report(s, %{"property_id" => "204", "issue" => "Tap leaks"})

    assert {:error, :forbidden} = Portals.issue(Scope.demo(2), 101, "owner")

    {:ok, q} =
      Maintenance.change(s, r.id, r.revision, "quote", %{
        "contractor" => "Repairs",
        "work" => "Replace tap",
        "quote" => "300"
      })

    {:ok, a} = Maintenance.decide(owner, r.id, q.revision, "approve")

    {:ok, planned} =
      Maintenance.change(s, r.id, a.revision, "schedule", %{"scheduled_on" => "2027-05-04"})

    assert {:ok, %{totals: %{expenses: 0}}} = Statements.for_portal(owner, %{})

    {:ok, _} =
      Maintenance.change(s, r.id, planned.revision, "complete", %{
        "invoice_ref" => "TAP1",
        "invoice_amount" => "249.90"
      })

    assert {:ok, %{totals: %{net: -24990, expenses: 24990} = totals}} =
             Statements.for_portal(owner, %{})

    assert {:ok, %{totals: ^totals}} = Statements.for_owner(s, 101, %{})

    assert {:ok, %{totals: %{expenses: 0}}} =
             Statements.for_portal(owner, %{"from" => "2027-04", "to" => "2027-04"})

    assert {:ok, %{totals: %{expenses: 0}}} = Statements.for_owner(Scope.demo(2), 101, %{})
  end
end
