defmodule Square.GuestRaceTest do
  use ExUnit.Case, async: false
  import Ecto.Query
  alias Ecto.Adapters.SQL.Sandbox
  alias Square.{Appointments, CRM, Repo, Scope, Viewings}
  alias Square.Inventory.{Listing, Property, Space}

  test "simultaneous guest requests commit only the winning enquiry and proposed booking" do
    supervisor = start_supervised!(Task.Supervisor)
    original = Application.fetch_env!(:square, :public_agency_id)
    id = -System.unique_integer([:positive])

    on_exit(fn ->
      Application.put_env(:square, :public_agency_id, original)

      Sandbox.unboxed_run(Repo, fn ->
        Repo.delete_all(from a in "agencies", where: a.id == ^id)
      end)
    end)

    listing = Sandbox.unboxed_run(Repo, fn -> fixture(id) end)
    Application.put_env(:square, :public_agency_id, id)
    parent = self()

    attempts =
      for i <- 1..2 do
        Task.Supervisor.async_nolink(supervisor, fn ->
          Sandbox.unboxed_run(Repo, fn ->
            {:ok, %{choices: [at | _]}} =
              Appointments.options({:listing, listing.id}, ~D[2027-05-05])

            send(parent, {:ready, i})

            receive do
              :go ->
                guest = %{"name" => "Guest #{i}", "email" => "guest-#{i}@example.invalid"}
                Appointments.request(listing.id, at, guest, Appointments.new_token())
            after
              5000 -> flunk("Both visitors must choose the time before booking")
            end
          end)
        end)
      end

    assert_receive {:ready, 1}, 5000
    assert_receive {:ready, 2}, 5000
    Enum.each(attempts, &send(&1.pid, :go))
    results = Task.await_many(attempts, 10_000)
    assert Enum.count(results, &match?({:ok, _}, &1)) == 1
    assert {:error, :taken} in results

    Sandbox.unboxed_run(Repo, fn ->
      s = Scope.fetch(id, id)
      assert [e] = CRM.enquiries(s)
      assert [%{status: "proposed"}] = Viewings.for_enquiry(s, e.id)
    end)
  end

  defp fixture(id) do
    now = ~U[2027-05-04 01:00:00Z]
    Repo.insert_all("agencies", [%{id: id, name: "Booking race", clock: now}])
    Repo.insert_all("actors", [%{id: id, agency_id: id, name: "Agent", role: "agent"}])

    owner =
      Repo.insert!(%CRM.Contact{
        agency_id: id,
        agent_id: id,
        name: "Owner",
        roles: ["owner"],
        email: "office@example.invalid",
        email_key: "office@example.invalid",
        created_at: now
      })

    house =
      Repo.insert!(%Property{
        agency_id: id,
        agent_id: id,
        owner_id: owner.id,
        name: "House",
        area: "Penang",
        property_type: "Studio",
        address: "Private",
        access_start: ~T[09:00:00],
        access_end: ~T[17:00:00]
      })

    unit =
      Repo.insert!(%Space{
        agency_id: id,
        property_id: house.id,
        space_type: "whole",
        name: "Entire property"
      })

    Repo.insert!(%Listing{
      agency_id: id,
      agent_id: id,
      space_id: unit.id,
      title: "Studio",
      price: 90000,
      transaction: "rent",
      period: "month",
      available_from: ~D[2027-05-01],
      features: [],
      photos: ["/images/homes/acacia.jpg"],
      status: "published"
    })
  end
end
