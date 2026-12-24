defmodule Square.Discovery do
  @moduledoc """
  Browser-scoped favourites and opted-in, in-app availability alerts.
  Only published homes are returned. No contact information or outbound messages.
  """
  import Ecto.Query
  import Square.I18n, only: [t: 1]
  alias Square.{Clock, Inventory, Money, Repo, Scope}
  alias Square.Discovery.{Filter, Search}

  def visitor(agency, key) when is_binary(key) and byte_size(key) == 32 do
    %{agency_id: agency, digest: :crypto.hash(:sha256, key)}
  end

  def topic(v), do: "saved:#{v.agency_id}:#{Base.url_encode64(v.digest)}"

  def homes(id), do: Enum.map(Inventory.published(id), &Inventory.public_fields/1)

  defp favourites(v) do
    from f in "guest_favourites",
      where: f.agency_id == ^v.agency_id and f.visitor == ^v.digest
  end

  defp searches(v) do
    from q in Search, where: q.agency_id == ^v.agency_id and q.visitor == ^v.digest
  end

  def saved(v, homes) do
    by_id = Map.new(homes, &{&1.id, &1})
    ids = Repo.all(from f in favourites(v), order_by: [desc: f.id], select: f.listing_id)
    saved = for id <- ids, home = by_id[id], do: home

    searches =
      for q <- Repo.all(from q in searches(v), order_by: [desc: q.id]) do
        current =
          if q.unread != [] && enabled?(q), do: MapSet.new(matches(homes, q)), else: MapSet.new()

        unread = for id <- q.unread, MapSet.member?(current, id), do: by_id[id]

        %{
          id: q.id,
          criteria: q.criteria,
          label: Filter.label(q.criteria),
          enabled: enabled?(q),
          unread: unread
        }
      end

    %{
      homes: saved,
      ids: MapSet.new(saved, & &1.id),
      searches: searches,
      unread: Enum.sum_by(searches, &length(&1.unread))
    }
  end

  defp enabled?(q), do: !is_nil(q.granted_at) and is_nil(q.withdrawn_at)

  def favourite(v, id, save?) do
    locked(v, fn ->
      cond do
        !save? ->
          Repo.delete_all(from f in favourites(v), where: f.listing_id == ^id)
          {:ok, :removed}

        !Inventory.public_listing(v.agency_id, id) ->
          {:error, t("That home is no longer available.")}

        favourites_full?(v) ->
          {:error, t("Remove a saved home to add another.")}

        true ->
          Repo.insert_all(
            "guest_favourites",
            [%{agency_id: v.agency_id, visitor: v.digest, listing_id: id}],
            on_conflict: :nothing
          )

          {:ok, :saved}
      end
    end)
  end

  # A withdrawn listing is hidden from the saved page, so it cannot count against
  # the visitor's limit once all slots have filled.
  defp favourites_full?(v) do
    if Repo.aggregate(favourites(v), :count) >= 100 do
      public_ids = Enum.map(homes(v.agency_id), & &1.id)
      Repo.delete_all(from f in favourites(v), where: f.listing_id not in ^public_ids)
      Repo.aggregate(favourites(v), :count) >= 100
    else
      false
    end
  end

  def save_search(v, criteria) do
    locked(v, fn ->
      criteria = Filter.criteria(criteria)
      candidates = if criteria["near"], do: homes(v.agency_id), else: []

      with true <- Repo.aggregate(searches(v), :count) < 20,
           {:ok, _} <- Filter.apply_to(candidates, criteria) do
        Repo.insert(%Search{visitor: v.digest, agency_id: v.agency_id, criteria: criteria},
          on_conflict: :nothing
        )
      else
        false -> {:error, t("Remove a saved search to add another.")}
        error -> error
      end
    end)
  end

  def update_search(v, id, action) do
    locked(v, fn ->
      case Repo.get(searches(v), id) do
        nil ->
          {:error, t("That saved search is no longer available.")}

        q ->
          case action do
            "remove" ->
              Repo.delete(q)

            "read" ->
              save(q, unread: [])

            "off" ->
              save(q, withdrawn_at: Clock.now(v), unread: [], previous: [])

            "on" ->
              if enabled?(q) do
                {:ok, q}
              else
                ids = matches(homes(v.agency_id), q)
                save(q, granted_at: Clock.now(v), withdrawn_at: nil, previous: ids)
              end

            _ ->
              {:error, t("Choose an available action.")}
          end
      end
    end)
  end

  defp save(q, attrs), do: q |> Ecto.Changeset.change(attrs) |> Repo.update()

  defp matches(homes, q) do
    case Filter.apply_to(homes, q.criteria) do
      {:ok, list} -> Enum.map(list, & &1.id)
      _ -> []
    end
  end

  def run(s) do
    Repo.transact(fn ->
      Repo.query!("SELECT pg_advisory_xact_lock($1)", [s.agency_id])

      if Scope.manager?(s) and
           match?(%Scope{role: :manager}, Scope.fetch(s.agency_id, s.actor_id)) do
        active =
          Repo.all(
            from q in Search,
              where:
                q.agency_id == ^s.agency_id and not is_nil(q.granted_at) and
                  is_nil(q.withdrawn_at)
          )

        homes = if active != [], do: homes(s.agency_id), else: []

        count =
          Enum.sum_by(active, fn q ->
            ids = matches(homes, q)
            new = ids -- q.previous
            unread = Enum.uniq(new ++ Enum.filter(q.unread, &(&1 in ids)))

            if ids != q.previous or unread != q.unread do
              {:ok, _} = save(q, previous: ids, unread: unread)
            end

            length(new)
          end)

        {:ok, count}
      else
        {:error, :forbidden}
      end
    end)
  end

  defp locked(v, fun) do
    result =
      Repo.transact(fn ->
        Repo.query!("SELECT pg_advisory_xact_lock($1)", [v.agency_id])

        if Repo.exists?(from a in "agencies", where: a.id == ^v.agency_id),
          do: fun.(),
          else: {:error, t("The agency is not yet open.")}
      end)

    if match?({:ok, _}, result),
      do: Phoenix.PubSub.broadcast_from(Square.PubSub, self(), topic(v), :changed)

    result
  end

  def similar(homes, home) do
    homes
    |> Enum.filter(&(&1.id != home.id and &1.transaction == home.transaction))
    |> Enum.sort_by(
      &{&1.space_type != home.space_type, &1.area != home.area, abs(&1.price - home.price)}
    )
    |> Enum.take(3)
  end

  def costs(%{transaction: "rent", price: price}, params) do
    fields =
      Map.merge(
        %{
          "security" => Money.input(2 * price),
          "utilities" => Money.input(div(price, 2)),
          "fees" => "0"
        },
        Map.take(params, ~w(security utilities fees)) |> Map.filter(fn {_, v} -> is_binary(v) end)
      )

    total =
      Enum.reduce_while(Map.values(fields), price, fn value, sum ->
        case is_binary(value) && Money.parse(value) do
          {:ok, amount} -> {:cont, sum + amount}
          _ -> {:halt, nil}
        end
      end)

    {fields, total}
  end
end
