defmodule Square.Demo do
  alias Square.{Repo, Scope}

  def base! do
    true = Scope.enabled?()
    # All sandbox fixtures share the same stable IDs. Acquire locks in reset order.
    Repo.query!("SELECT pg_advisory_xact_lock($1)", [1])

    Repo.insert_all("agencies", [
      %{id: 1, demo: true, name: "Straits Realty", clock: ~U[2027-05-04 01:00:00Z]}
    ])

    Repo.insert_all(
      "actors",
      for(
        {id, name, role} <- [
          {1, "Nadia Lim", "manager"},
          {2, "Amir Tan", "agent"},
          {3, "Mei Wong", "agent"}
        ],
        do: %{id: id, agency_id: 1, name: name, role: role}
      )
    )

    Scope.demo()
  end

  import Ecto.Query
  alias Square.{Activity, CRM, Inventory, Rentals, Viewings, Communications, Clock}

  def reset! do
    true = Scope.enabled?()

    {:ok, s} =
      Repo.transact(fn ->
        Repo.query!("SELECT pg_advisory_xact_lock($1)", [1])

        Repo.delete_all(from a in "agencies", where: a.id == 1 and a.demo == true)

        s = base!()
        CRM.seed!(s)
        Inventory.seed!(s)
        CRM.seed_enquiries!(s)
        Rentals.seed!(s)
        Viewings.seed!(s)
        Communications.seed!(s)
        {:ok, s}
      end)

    Activity.notify(s)
    s
  end

  def advance(s, days) when is_integer(days) and days in 1..365 do
    managed(s, fn ->
      now = DateTime.add(Clock.now(s), days, :day)
      Repo.update_all(from(a in "agencies", where: a.id == ^s.agency_id), set: [clock: now])
      Activity.log(s, "agency", s.agency_id, "Advanced demo clock", "#{days} days")
      {:ok, now}
    end)
  end

  def advance(_, _), do: {:error, :invalid}

  def run(s) do
    if Scope.enabled?() and s.agency_id == 1,
      do: Square.Operations.run(s),
      else: {:error, :forbidden}
  end

  defp managed(s, fun) do
    if Scope.enabled?() and s.agency_id == 1 and Scope.manager?(s) do
      result =
        Repo.transact(fn ->
          Repo.query!("SELECT pg_advisory_xact_lock($1)", [s.agency_id])
          fun.()
        end)

      if match?({:ok, _}, result), do: Activity.notify(s)
      result
    else
      {:error, :forbidden}
    end
  end
end
