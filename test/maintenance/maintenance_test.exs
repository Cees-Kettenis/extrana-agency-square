defmodule Square.MaintenanceTest do
  use Square.DataCase
  alias Square.{Accounts, Activity, Clock, Demo, Maintenance, Portals, Scope, Tasks, Repo}
  alias Square.Maintenance.Repair
  @jpeg {"priv/static/images/homes/fern.jpg", "image/jpeg"}
  @quote %{
    "contractor" => "Skylark Services",
    "work" => "Replace drain line",
    "quote" => "320.00"
  }
  @invoice %{"invoice_amount" => "299.90", "invoice_ref" => "AC-0001"}
  @report %{"issue" => "Air conditioner leaking", "tenancy_id" => "601"}

  setup do
    s = Demo.reset!()
    {:ok, owner} = Portals.issue(s, 101, "owner")
    {:ok, tenant} = Portals.issue(s, 104, "tenant")
    %{s: s, owner: owner, tenant: tenant, a: Scope.demo(2), other: Scope.demo(3)}
  end

  test "tenant request, owner review, appointment and lower actual costs", %{
    owner: owner,
    tenant: tenant,
    a: a,
    other: other,
    s: s
  } do
    assert {:ok, %Repair{agent_id: 2} = r} =
             Maintenance.tenant_report(tenant, @report, %{issue: @jpeg})

    assert {:ok, q} = Maintenance.change(a, r.id, r.revision, "quote", @quote)

    assert %{detail: "Air conditioner leaking", due_on: ~D[2027-05-06]} =
             Tasks.lookup(a, "repair:#{r.id}")

    assert {:error, _} =
             Maintenance.change(a, q.id, q.revision, "schedule", %{"scheduled_on" => "2027-05-04"})

    assert {:ok, d} = Maintenance.decide(owner, q.id, q.revision, "decline", "Lower price please")

    assert {:ok, q2} =
             Maintenance.change(a, d.id, d.revision, "quote", %{@quote | "quote" => "300"})

    assert {:error, _} = Maintenance.decide(owner, q.id, q.revision, "approve")
    assert {:ok, approved} = Maintenance.decide(owner, q.id, q2.revision, "approve")
    assert {:error, _} = Maintenance.decide(owner, q.id, q2.revision, "approve")

    assert {:error, _} =
             Maintenance.change(a, r.id, approved.revision, "schedule", %{
               "scheduled_on" => "2027-05-03"
             })

    assert {:ok, planned} =
             Maintenance.change(a, r.id, approved.revision, "schedule", %{
               "scheduled_on" => "2027-05-04"
             })

    assert {:error, _} =
             Maintenance.change(a, r.id, planned.revision, "complete", %{
               @invoice
               | "invoice_amount" => "300.01"
             })

    assert Maintenance.expenses(1, 101, Clock.today(a), Clock.today(a)) == 0

    assert {:ok, done} =
             Maintenance.change(a, r.id, planned.revision, "complete", @invoice, %{
               completion: @jpeg,
               invoice: @jpeg
             })

    assert {:error, _} =
             Maintenance.change(a, r.id, done.revision, "cancel", %{"cancel_reason" => "testing"})

    assert [%{status: "completed", invoice_amount: 29990}] = Maintenance.for_property(s, 204)
    assert [%{property: "Pinang Court"}] = Maintenance.list(a)
    assert [%{path: _}] = Maintenance.search(a, "leaking")
    assert [%{path: _}] = Maintenance.search(a, "AC-0001")
    assert [] == Maintenance.search(other, "AC-0001")
    assert [%{invoice_ref: "AC-0001"}] = Maintenance.portal(owner).repairs
    assert [%{status: "completed"} = t] = Maintenance.portal(tenant).repairs
    refute Map.has_key?(t, :invoice_amount)
    refute Map.has_key?(t, :invoice_ref)
    refute Maintenance.file(tenant, r.id, "invoice")
    assert Maintenance.file(owner, r.id, "invoice")
    assert Maintenance.file(tenant, r.id, "completion")
    assert Maintenance.expenses(1, 101, Clock.today(a), Clock.today(a)) == 29990
    assert Maintenance.expenses(a, 101, Clock.today(a), Clock.today(a)) == 29990
    assert Maintenance.expenses(other, 101, Clock.today(a), Clock.today(a)) == 0
    assert Maintenance.expenses(1, 102, Clock.today(a), Clock.today(a)) == 0
    assert Maintenance.expenses(1, 101, ~D[2027-05-05], ~D[2027-05-31]) == 0
    assert %{status: "done"} = Tasks.lookup(s, "repair:#{r.id}")
    assert length(Activity.list(a, "repair", r.id)) == 7
  end

  test "revocation, incorrect role, stale quote and invalid photo never allow changes", %{
    s: s,
    other: other,
    tenant: token,
    owner: owner
  } do
    assert {:error, _} = Maintenance.tenant_report(owner, @report)
    assert {:error, _} = Maintenance.tenant_report(token, %{@report | "tenancy_id" => "680"})

    assert {:error, _} =
             Maintenance.tenant_report(token, @report, %{issue: {"mix.exs", "image/jpeg"}})

    assert [] == Maintenance.list(s)
    {:ok, r} = Maintenance.tenant_report(token, @report, %{issue: @jpeg})
    {:ok, q} = Maintenance.change(s, r.id, r.revision, "quote", @quote)
    {:ok, wrong} = Portals.issue(s, 102, "owner")
    assert [] == Maintenance.portal(wrong).repairs
    refute Maintenance.file(wrong, r.id, "issue")
    refute Maintenance.get(other, r.id)
    refute Maintenance.file(other, r.id, "issue")
    assert {:error, _} = Maintenance.decide(wrong, r.id, q.revision, "approve")
    assert {:error, _} = Maintenance.decide(token, r.id, q.revision, "approve")
    assert {:ok, :revoked} = Portals.revoke(s, 101, "owner")
    assert {:error, _} = Maintenance.decide(owner, r.id, q.revision, "approve")
    refute Maintenance.file(owner, r.id, "issue")
    assert {:ok, :revoked} = Portals.revoke(s, 104, "tenant")
    refute Maintenance.portal(token)
    refute Maintenance.file(token, r.id, "issue")
    assert {:error, _} = Maintenance.tenant_report(token, @report)
    Repo.insert_all("agencies", [%{id: 812, name: "Other", clock: Clock.now(s)}])
    Repo.insert_all("actors", [%{id: 811, agency_id: 812, name: "Else", role: "manager"}])
    outsider = Scope.fetch(812, 811)
    refute Maintenance.get(outsider, r.id)
    refute Maintenance.file(outsider, r.id, "issue")

    assert {:error, _} =
             Maintenance.change(outsider, r.id, q.revision, "cancel", %{"cancel_reason" => "No"})

    assert {:error, _} = Maintenance.report(outsider, %{"property_id" => "204", "issue" => "No"})
  end

  test "agent-issued links lose access if repair responsibility changes", %{s: s, a: a} do
    {:ok, owner} = Portals.issue(a, 101, "owner")
    {:ok, tenant} = Portals.issue(a, 104, "tenant")
    {:ok, r} = Maintenance.tenant_report(tenant, @report)
    assert [_] = Maintenance.portal(owner).repairs
    assert [_] = Maintenance.portal(tenant).repairs
    assert {:error, _} = Maintenance.change(a, r.id, r.revision, "assign", %{"agent_id" => "3"})
    assert {:ok, _} = Maintenance.change(s, r.id, r.revision, "assign", %{"agent_id" => "3"})
    refute Maintenance.portal(owner)
    refute Maintenance.portal(tenant)
    assert {:error, _} = Portals.issue(a, 101, "owner")
    assert {:error, _} = Portals.issue(a, 104, "tenant")
    {:ok, fresh} = Portals.issue(s, 101, "owner")
    assert [_] = Maintenance.portal(fresh).repairs
  end

  test "disabling an agent transfers the repair and task, preserving owner approval", %{
    s: s,
    a: a,
    owner: owner,
    tenant: tenant,
    other: other
  } do
    {:ok, r} = Maintenance.tenant_report(tenant, @report)
    {:ok, q} = Maintenance.change(a, r.id, r.revision, "quote", @quote)
    {:ok, accepted} = Maintenance.decide(owner, q.id, q.revision, "approve")
    assert {:ok, _} = Accounts.update(s, 2, %{"action" => "disable", "replacement_id" => "3"})
    assert %{status: "approved", agent_id: 3} = reassigned = Maintenance.get(other, r.id)
    assert reassigned.revision == accepted.revision + 1
    refute Maintenance.get(a, r.id)
    assert %{agent_id: 3} = Tasks.lookup(other, "repair:#{r.id}")

    assert {:ok, _} =
             Maintenance.change(other, r.id, reassigned.revision, "schedule", %{
               "scheduled_on" => "2027-05-05"
             })

    assert [%{scheduled_on: ~D[2027-05-05]}] = Maintenance.portal(tenant).repairs
  end

  test "a sale closes private access and blocks new expenses on the old owner's account", %{
    s: s,
    owner: owner,
    tenant: tenant
  } do
    {:ok, r} = Maintenance.tenant_report(tenant, @report, %{issue: @jpeg})
    {:ok, q} = Maintenance.change(s, r.id, r.revision, "quote", @quote)
    {:ok, approved} = Maintenance.decide(owner, q.id, q.revision, "approve")

    {:ok, scheduled} =
      Maintenance.change(s, r.id, approved.revision, "schedule", %{"scheduled_on" => "2027-05-05"})

    assert {:error, _} = Maintenance.change(s, r.id, scheduled.revision, "complete", @invoice)
    {:ok, _} = Demo.advance(s, 1)

    Repo.get!(Square.Inventory.Property, r.property_id)
    |> Ecto.Changeset.change(sold: true)
    |> Repo.update!()

    refute Maintenance.file(owner, r.id, "issue")
    refute Maintenance.file(tenant, r.id, "issue")
    refute Enum.any?(Maintenance.properties(s), &(&1.id == r.property_id))
    assert {:error, _} = Maintenance.change(s, r.id, scheduled.revision, "complete", @invoice)

    assert {:ok, _} =
             Maintenance.change(s, r.id, scheduled.revision, "cancel", %{
               "cancel_reason" => "Property sold"
             })

    assert Maintenance.expenses(s, 101, Clock.today(s), Clock.today(s)) == 0
    Demo.reset!()
    assert [] == Maintenance.list(s)
    refute Maintenance.file(s, r.id, "issue")
    refute Maintenance.portal(owner)
  end
end
