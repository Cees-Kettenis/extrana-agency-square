defmodule Square.Tools.Exchange do
  @moduledoc false
  import Square.I18n, only: [t: 1]
  alias Square.{CRM, Inventory, Money, Scope}
  alias Square.Tools.CSV

  def preview(s, csv, agent_id) do
    with true <- Square.Tools.manager?(s) and Scope.agent?(s, agent_id),
         {:ok, attrs} <- CSV.parse(csv) do
      existing =
        for contact <- CRM.contacts(s), key <- keys(contact), into: %{}, do: {key, contact.id}

      {rows, _} =
        attrs
        |> Enum.with_index(2)
        |> Enum.map_reduce(existing, fn {data, index}, seen ->
          case check(data, agent_id) do
            {:ok, identity, attrs} ->
              keys = keys(identity)
              match = Enum.find_value(keys, &Map.get(seen, &1))

              reason =
                case match do
                  nil -> nil
                  :sheet -> t("Repeated in this file")
                  _ -> t("Already in Contacts")
                end

              seen = if match, do: seen, else: Enum.reduce(keys, seen, &Map.put(&2, &1, :sheet))

              {%{
                 id: index,
                 attrs: attrs,
                 reason: reason,
                 existing_id: if(is_integer(match), do: match)
               }, seen}

            {:error, message} ->
              {%{id: index, attrs: data || %{}, reason: message, existing_id: nil}, seen}
          end
        end)

      {:ok,
       %{rows: rows, agent_id: agent_id, count: Enum.count(rows, &is_nil(&1.reason)), csv: csv}}
    else
      false -> {:error, t("Choose an active team member.")}
      error -> error
    end
  end

  defp check(nil, _), do: {:error, t("Expected four columns")}

  defp check(data, agent_id) do
    roles =
      data["roles"]
      |> String.downcase()
      |> String.split(["|", ",", ";"], trim: true)
      |> Enum.map(&String.trim/1)

    data = Map.update!(data, "phone", &String.replace_prefix(&1, "'+", "+"))

    with {:ok, identity} <- CRM.contact_identity(data),
         true <- roles != [] and Enum.all?(roles, &(&1 in CRM.roles())) do
      {:ok, identity, Map.merge(data, %{"roles" => Enum.uniq(roles), "agent_id" => agent_id})}
    else
      false -> {:error, t("Choose owner, tenant, renter or buyer")}
      error -> error
    end
  end

  defp keys(c), do: Enum.reject([c.phone_key, c.email_key], &is_nil/1)

  def export(s, kind) do
    if Square.Tools.manager?(s), do: render(s, kind), else: {:error, :forbidden}
  end

  defp render(_, "listing-template"), do: {:ok, CSV.encode([Square.Tools.Drafts.columns()])}
  defp render(_, "template"), do: {:ok, CSV.encode([CSV.header()])}

  defp render(s, "contacts") do
    rows = for c <- CRM.contacts(s), do: [c.name, c.email, c.phone, Enum.join(c.roles, "|")]
    {:ok, CSV.encode([CSV.header() | rows])}
  end

  defp render(s, "enquiries") do
    names = Scope.names(s)

    rows =
      for e <- CRM.enquiries(s) do
        [
          e.contact.name,
          e.listing_title,
          names[e.agent_id],
          e.status,
          e.source,
          Money.input(e.budget),
          e.follow_up,
          e.next_action
        ]
      end

    {:ok,
     CSV.encode([~w(customer listing agent status source budget_rm follow_up next_action) | rows])}
  end

  defp render(s, "listings") do
    base = SquareWeb.Endpoint.url()

    rows =
      for listing <- Inventory.published(s.agency_id) do
        l = Inventory.public_fields(listing)

        [
          l.title,
          l.area,
          l.property_type,
          l.space_type,
          l.transaction,
          Money.input(l.price),
          if(l.transaction == "rent", do: l.period),
          l.available_from,
          l.bedrooms,
          l.bathrooms,
          l.floor_area,
          l.parking,
          l.furnishing,
          l.tenure,
          l.description,
          Enum.join(l.features, "|"),
          "#{base}/homes/#{l.id}",
          Enum.map_join(l.photos, "|", &(base <> &1))
        ]
      end

    {:ok,
     CSV.encode([
       ~w(title area type space transaction price_rm period available_from bedrooms bathrooms floor_area parking furnishing tenure description features url photos)
       | rows
     ])}
  end

  defp render(_, _), do: {:error, :not_found}
end
