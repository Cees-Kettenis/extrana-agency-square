defmodule Square.Stock.Autosave do
  @moduledoc "Recoverable text drafts scoped to the staff member and record."
  import Ecto.Query
  alias Square.{Clock, Inventory, Repo}

  @fields ~w(owner_id name address area access_start access_end access_notes property_type space space_type room_name agent_id transaction period available_from price title features notes bedrooms bathrooms parking furnishing floor_area tenure latitude longitude amenities description description_ms description_zh video_url tour_url)

  def get(s, id) do
    if accessible?(s, id) do
      Repo.one(
        from d in query(s, id),
          select: %{fields: type(d.fields, :map), saved_at: type(d.saved_at, :utc_datetime)}
      )
    end
  end

  def save(s, id, attrs) do
    fields =
      attrs
      |> Map.take(@fields)
      |> Map.filter(fn {_, value} -> is_binary(value) and byte_size(value) < 16_000 end)

    if accessible?(s, id) do
      now = Clock.now(s)

      Repo.insert_all(
        "listing_autosaves",
        [
          %{
            agency_id: s.agency_id,
            actor_id: s.actor_id,
            draft_key: key(id),
            saved_at: now,
            fields: fields
          }
        ],
        on_conflict: {:replace, [:fields, :saved_at]},
        conflict_target: [:agency_id, :actor_id, :draft_key]
      )

      {:ok, now}
    else
      {:error, :forbidden}
    end
  end

  def discard(s, id) do
    Repo.delete_all(query(s, id))
    :ok
  end

  defp accessible?(_, nil), do: true

  defp accessible?(s, id),
    do: match?(%{status: status} when status != "archived", Inventory.get(s, id))

  defp key(nil), do: "new"
  defp key(id), do: "edit:#{id}"

  defp query(s, id) do
    from d in "listing_autosaves",
      where: d.agency_id == ^s.agency_id and d.actor_id == ^s.actor_id and d.draft_key == ^key(id)
  end
end
