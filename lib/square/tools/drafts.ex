defmodule Square.Tools.Drafts do
  @moduledoc false
  import Square.I18n, only: [t: 1]

  alias Square.{Inventory, Money, Scope}
  alias Square.Tools.CSV

  def columns,
    do:
      ~w(name address area property_type title transaction price_rm period available_from features)

  def preview(s, csv, agent_id, owner_id) do
    with true <- Square.Tools.manager?(s) and Scope.agent?(s, agent_id),
         owner when not is_nil(owner) <- Enum.find(Inventory.owners(s), &(&1.id == owner_id)),
         {:ok, rows} <- CSV.parse(csv, columns()) do
      addresses = Map.new(Inventory.addresses(s), &{key(&1.address), &1.id})

      {items, _} =
        rows
        |> Enum.with_index(2)
        |> Enum.map_reduce(addresses, fn {data, index}, seen ->
          attrs = data || %{}
          address = key(attrs["address"] || "")
          match = seen[address]

          {reason, attrs} =
            cond do
              match == :sheet -> {t("Repeated address in this file"), attrs}
              match -> {t("Property already exists"), attrs}
              true -> validate(data, agent_id, owner.id)
            end

          item = %{
            id: index,
            attrs: attrs,
            reason: reason,
            existing_id: if(is_integer(match), do: match)
          }

          {item, if(reason, do: seen, else: Map.put(seen, address, :sheet))}
        end)

      {:ok,
       %{
         csv: csv,
         rows: items,
         agent_id: agent_id,
         owner_id: owner_id,
         owner_name: owner.name,
         count: Enum.count(items, &is_nil(&1.reason))
       }}
    else
      false -> {:error, t("Choose an active team member.")}
      nil -> {:error, t("Choose a property owner from Contacts.")}
      error -> error
    end
  end

  defp key(address), do: address |> String.downcase() |> String.replace(~r/\s+/u, " ")

  defp validate(nil, _, _), do: {t("Check the number of columns"), %{}}

  defp validate(attrs, agent, owner) do
    type =
      Enum.find(
        Inventory.types(),
        &(String.downcase(&1) == String.downcase(attrs["property_type"]))
      )

    transaction = String.downcase(attrs["transaction"])

    period =
      if attrs["period"] == "" or transaction == "sale",
        do: "month",
        else: String.downcase(attrs["period"])

    cond do
      Enum.any?(~w(name address area title), &(attrs[&1] == "")) ->
        {t("Complete the name, address, area and title"), attrs}

      Enum.any?(Map.values(attrs), &(byte_size(&1) > 1000)) ->
        {t("Shorten entries to 1,000 bytes per cell"), attrs}

      !type ->
        {t("Check the property type"), attrs}

      transaction not in ~w(rent sale) ->
        {t("Choose rent or sale"), attrs}

      period not in ~w(month week year) ->
        {t("Use month, week or year"), attrs}

      !match?({:ok, price} when price > 0, Money.parse(attrs["price_rm"])) ->
        {t("Enter a price above zero in RM"), attrs}

      !match?({:ok, %Date{year: year}} when year > 0, Date.from_iso8601(attrs["available_from"])) ->
        {t("Use YYYY-MM-DD for the available date"), attrs}

      true ->
        {nil,
         Map.merge(attrs, %{
           "agent_id" => agent,
           "owner_id" => owner,
           "price" => attrs["price_rm"],
           "property_type" => type,
           "transaction" => transaction,
           "period" => period,
           "access_start" => "09:00",
           "access_end" => "18:00",
           "features" => String.replace(attrs["features"], "|", ",")
         })}
    end
  end
end
