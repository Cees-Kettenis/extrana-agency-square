defmodule Square.Rentals.ConcurrencyTest do
  use ExUnit.Case, async: false
  import Ecto.Query
  alias Ecto.Adapters.SQL.Sandbox
  alias Square.{CRM, Inventory, Rentals, Repo, Scope}

  test "simultaneous duplicate submissions record a single payment and allocation" do
    supervisor = start_supervised!(Task.Supervisor)
    {:ok, {s, id}} = Sandbox.unboxed_run(Repo, fn -> Repo.transact(&fixture/0) end)

    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        Repo.delete_all(from a in "agencies", where: a.id == ^s.agency_id)
      end)
    end)

    parent = self()

    payment = %{
      request_id: "race",
      amount: 70000,
      date: ~D[2027-05-04],
      reference: "Bank race",
      method: "Bank transfer"
    }

    jobs =
      for _ <- 1..2 do
        Task.Supervisor.async_nolink(supervisor, fn ->
          Sandbox.unboxed_run(Repo, fn ->
            %{rows: [[pid]]} = Repo.query!("SELECT pg_backend_pid()")
            send(parent, {:ready, pid})

            receive do
              :go -> Rentals.pay(s, id, payment)
            after
              5000 -> flunk("Payment barrier timed out")
            end
          end)
        end)
      end

    assert_receive {:ready, a}, 5000
    assert_receive {:ready, b}, 5000
    assert a != b
    Enum.each(jobs, &send(&1.pid, :go))
    outcomes = Task.await_many(jobs, 10000)
    assert Enum.count(outcomes, &match?({:ok, _}, &1)) == 1

    assert %{payments: [%{allocations: [%{amount: 70000}]}], totals: %{overdue: 110_000}} =
             Sandbox.unboxed_run(Repo, fn -> Rentals.ledger(s, id) end)
  end

  defp fixture do
    id = 1_000_000_000 + System.unique_integer([:positive])
    Repo.insert_all("agencies", [%{id: id, name: "Ledger test", clock: ~U[2027-05-04 01:00:00Z]}])
    Repo.insert_all("actors", [%{id: id, agency_id: id, name: "Agent", role: "agent"}])
    s = Scope.fetch(id, id)

    {:ok, owner} =
      CRM.create_contact(s, %{
        "name" => "Owner",
        "email" => "owner@demo.invalid",
        "roles" => ["owner"]
      })

    {:ok, tenant} =
      CRM.create_contact(s, %{
        "name" => "Tenant",
        "email" => "tenant@demo.invalid",
        "roles" => ["tenant"]
      })

    {:ok, l} =
      Inventory.save(s, nil, %{
        "space" => "new",
        "owner_id" => to_string(owner.id),
        "transaction" => "rent",
        "period" => "month",
        "price" => "1800",
        "name" => "Test property",
        "area" => "Penang",
        "address" => "Test address",
        "title" => "Test unit",
        "available_from" => "2027-05-01",
        "access_start" => "09:00",
        "access_end" => "18:00",
        "property_type" => "Studio",
        "photos" => [hd(Inventory.photo_library())]
      })

    {:ok, t} =
      Rentals.activate(s, %{
        request_id: "test",
        space_id: l.space_id,
        owner_id: owner.id,
        tenant_ids: [tenant.id],
        agent_id: id,
        start_date: ~D[2027-05-01],
        end_date: ~D[2027-12-31],
        rent: 180_000,
        deposit: 0,
        billing_day: 1
      })

    {:ok, {s, t.id}}
  end
end
