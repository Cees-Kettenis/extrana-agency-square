defmodule Square.ViewingsConcurrencyTest do
  use ExUnit.Case, async: false
  import Ecto.Query
  alias Ecto.Adapters.SQL.Sandbox
  alias Square.{Repo, Scope, Viewings}
  alias Square.CRM.{Contact, Enquiry}
  alias Square.Inventory.{Listing, Property, Space}

  # Shared sandbox mode serializes calls on a single connection and would
  # conceal this race. Give both transactions their own PostgreSQL backend.
  test "two simultaneous requests for one slot result in one booking and alternatives" do
    supervisor = start_supervised!(Task.Supervisor)
    {scope, enquiry_id} = Sandbox.unboxed_run(Repo, &fixture!/0)

    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        Repo.delete_all(from a in "agencies", where: a.id == ^scope.agency_id)
      end)
    end)

    attrs = %{
      enquiry_id: enquiry_id,
      starts_at: ~U[2027-05-05 03:00:00Z],
      available_from: ~T[09:00:00],
      available_until: ~T[17:00:00],
      duration: 60,
      meeting_location: "Main entrance"
    }

    parent = self()

    attempts =
      for _ <- 1..2 do
        Task.Supervisor.async_nolink(supervisor, fn ->
          Sandbox.unboxed_run(Repo, fn ->
            %{rows: [[pid]]} = Repo.query!("SELECT pg_backend_pid()")
            send(parent, {:ready, pid})

            receive do
              :book -> Viewings.book(scope, attrs)
            after
              5_000 -> flunk("Second connection never arrived")
            end
          end)
        end)
      end

    assert_receive {:ready, first}, 5_000
    assert_receive {:ready, second}, 5_000
    assert first != second
    Enum.each(attempts, &send(&1.pid, :book))
    results = Task.await_many(attempts, 10_000)
    assert Enum.count(results, &match?({:ok, %{status: "proposed"}}, &1)) == 1

    assert Enum.count(results, &match?({:error, {:conflict, [~U[2027-05-05 04:00:00Z] | _]}}, &1)) ==
             1

    assert [_] = Sandbox.unboxed_run(Repo, fn -> Viewings.for_enquiry(scope, enquiry_id) end)
  end

  defp fixture! do
    {:ok, fixture} =
      Repo.transact(fn ->
        id = -System.unique_integer([:positive])
        now = ~U[2027-05-04 01:00:00Z]
        Repo.insert_all("agencies", [%{id: id, name: "Calendar race", clock: now}])
        Repo.insert_all("actors", [%{id: id, agency_id: id, name: "Agent", role: "agent"}])

        c =
          Repo.insert!(%Contact{
            agency_id: id,
            agent_id: id,
            name: "Test",
            roles: ["renter", "owner"],
            email: "race@example.invalid",
            email_key: "race@example.invalid",
            created_at: now
          })

        p =
          Repo.insert!(%Property{
            agency_id: id,
            agent_id: id,
            owner_id: c.id,
            name: "Test house",
            area: "Penang",
            property_type: "Studio",
            address: "1 Example",
            access_start: ~T[09:00:00],
            access_end: ~T[18:00:00]
          })

        sp =
          Repo.insert!(%Space{
            agency_id: id,
            property_id: p.id,
            space_type: "whole",
            name: "Entire property"
          })

        l =
          Repo.insert!(%Listing{
            agency_id: id,
            agent_id: id,
            space_id: sp.id,
            title: "Studio",
            price: 90000,
            transaction: "rent",
            period: "month",
            available_from: ~D[2027-05-01],
            features: [],
            photos: ["/images/homes/acacia.jpg"],
            status: "published"
          })

        e =
          Repo.insert!(%Enquiry{
            agency_id: id,
            agent_id: id,
            contact_id: c.id,
            listing_id: l.id,
            property_id: p.id,
            space_id: sp.id,
            listing_title: l.title,
            source: "Website",
            status: "new",
            transaction: "rent",
            created_at: now
          })

        {:ok, {Scope.fetch(id, id), e.id}}
      end)

    fixture
  end
end
