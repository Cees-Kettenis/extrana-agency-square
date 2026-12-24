defmodule Square.Recent do
  @moduledoc "Only store internal record paths. Resolve every title with current permissions."
  import Ecto.Query
  alias Square.{CRM, Dashboard, Inventory, Maintenance, Rentals, Repo, Scope, Viewings}

  @record ~r"^/(contacts|enquiries|listings|calendar|rentals|properties|maintenance)/([1-9][0-9]{0,18})$"
  def visit(s, uri) do
    path = URI.parse(uri).path || ""

    if Regex.match?(@record, path) do
      Repo.query!(
        """
        UPDATE actors SET recent_paths =
          (array_prepend($1::varchar, array_remove(recent_paths, $1::varchar)))[1:8]
        WHERE agency_id=$2 AND id=$3 AND status='active' AND recent_paths[1] IS DISTINCT FROM $1
        """,
        [path, s.agency_id, s.actor_id]
      )
    end

    :ok
  end

  defp actor(s),
    do:
      from(a in "actors",
        where: a.agency_id == ^s.agency_id and a.id == ^s.actor_id and a.status == "active"
      )

  def clear(s), do: Repo.update_all(actor(s), set: [recent_paths: []])

  def list(s) do
    paths =
      if Scope.fetch(s.agency_id, s.actor_id) == s,
        do: Repo.one(from a in actor(s), select: a.recent_paths)

    for path <- paths || [],
        [_, type, key] <- [Regex.run(@record, path)],
        id = Dashboard.id(key),
        title = name(s, type, id) do
      %{path: path, title: title, detail: ""}
    end
  end

  defp name(s, "contacts", id),
    do: with(c when not is_nil(c) <- CRM.assigned_contact(s, id), do: c.name)

  defp name(s, "enquiries", id),
    do: with(e when not is_nil(e) <- CRM.enquiry(s, id), do: e.contact.name)

  defp name(s, "listings", id),
    do: with(l when not is_nil(l) <- Inventory.get(s, id), do: l.title)

  defp name(s, "calendar", id),
    do: with(b when not is_nil(b) <- Viewings.get(s, id), do: Viewings.details(s, b).customer)

  defp name(s, "rentals", id),
    do:
      with(
        t when not is_nil(t) <- Rentals.get(s, id),
        do: Inventory.space(s, t.space_id).property_name
      )

  defp name(s, "maintenance", id),
    do: with(r when not is_nil(r) <- Maintenance.get(s, id), do: r.issue)

  defp name(s, "properties", id),
    do: Enum.find_value(Square.Passport.list(s), &(&1.id == id && &1.name))
end
