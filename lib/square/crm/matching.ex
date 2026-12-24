defmodule Square.CRM.Matching do
  @moduledoc """
  Compare published homes with one enquiry's preferences. Rank the requested
  transaction first, then the number of satisfied criteria. The original
  advert wins a tie. Missing preferences neither help nor hurt a listing.
  """
  import Square.I18n, only: [t: 1, t: 2, local_date: 2]
  alias Square.{Clock, Inventory, Money, Rentals}

  def preferences(s, e) do
    %{
      transaction: e.preferred_transaction || e.transaction,
      space: e.preferred_space_type || Inventory.space(s, e.space_id).space_type,
      budget: e.budget,
      areas: e.areas,
      move_in: e.move_in
    }
  end

  def rank(s, e, selected_ids), do: rank(s, e, selected_ids, Inventory.published(s.agency_id))

  # Allow the inbox to reuse one snapshot of published stock for all enquiries.
  def rank(s, e, selected_ids, published) do
    prefs = preferences(s, e)
    today = Clock.today(s)

    ranked =
      published
      |> Enum.filter(&available?(s, &1, prefs.move_in, today))
      |> Enum.map(fn home ->
        facts = [
          transaction(home, prefs),
          budget(home, prefs),
          area(home, prefs),
          space(home, prefs),
          date(home, prefs, today)
        ]

        %{
          id: home.id,
          home: Inventory.public_fields(home),
          facts: facts,
          selected: home.id in selected_ids,
          original: home.id == e.listing_id,
          score: Enum.count(facts, &(&1.result == :match)),
          out_of: Enum.count(facts, &(&1.result != :neutral))
        }
      end)
      |> Enum.sort_by(fn item ->
        {item.home.transaction != prefs.transaction, -item.score, !item.original, item.id}
      end)

    %{preferences: prefs, items: ranked, unavailable: selected_ids -- Enum.map(ranked, & &1.id)}
  end

  # A later advertised start is an explainable preference mismatch. A space
  # already committed to someone else on the requested date is ineligible.
  defp available?(s, %{transaction: "rent"} = h, %Date{} = date, today) do
    Date.before?(date, today) or Date.before?(date, h.available_from) or
      Rentals.available?(s, h.space_id, date, date)
  end

  defp available?(_, _, _, _), do: true

  defp fact(label, ok, detail) do
    result =
      case ok do
        true -> :match
        false -> :miss
        nil -> :neutral
      end

    %{label: label, result: result, detail: detail}
  end

  defp transaction(h, p),
    do:
      fact(
        t("Transaction"),
        h.transaction == p.transaction,
        if(h.transaction == "sale", do: t("For sale"), else: t("For rent"))
      )

  defp budget(_, %{budget: nil}), do: fact(t("Budget"), nil, t("No limit specified"))

  defp budget(h, p) when h.transaction != p.transaction,
    do: fact(t("Budget"), false, t("Different pricing basis"))

  defp budget(h, p) do
    {price, cap, note} =
      case {h.transaction, h.period} do
        {"sale", _} -> {h.price, p.budget, nil}
        {"rent", "week"} -> {52 * h.price, 12 * p.budget, :weekly}
        {"rent", "year"} -> {h.price, 12 * p.budget, :annual}
        {"rent", "month"} -> {h.price, p.budget, nil}
      end

    fits = price <= cap
    result = if fits, do: t("Within budget"), else: t("Over budget")

    detail =
      case note do
        :weekly -> t("%{result} at 52 weeks per year", result: result)
        :annual -> t("%{result} over 12 months", result: result)
        nil -> result
      end

    fact(t("Budget"), fits, detail)
  end

  defp area(h, %{areas: nil}), do: fact(t("Area"), nil, h.area)

  defp area(h, p) do
    areas = p.areas |> String.split([",", ";"], trim: true) |> Enum.map(&normalize/1)
    fact(t("Area"), normalize(h.area) in areas, h.area)
  end

  defp normalize(s), do: s |> String.downcase() |> String.replace(~r/\s+/u, "") |> String.trim()

  defp space(h, p) do
    wanted = if p.space != "any", do: h.space_type == p.space
    fact(t("Space"), wanted, if(h.space_type == "room", do: t("Room"), else: t("Whole property")))
  end

  defp date(h, p, today) do
    start = Enum.max([h.available_from, today], Date)

    text =
      if start == today,
        do: t("Available now"),
        else: t("From %{date}", date: local_date(start, "%d %b %Y"))

    fact(t("Move-in"), p.move_in && !Date.after?(start, p.move_in), text)
  end

  def display_price(%{transaction: "sale", price: value}),
    do: t("%{price} for sale", price: Money.format(value))

  def display_price(%{period: "month", price: value}),
    do: t("%{price} per month", price: Money.format(value))

  def display_price(%{period: "week", price: value}),
    do: t("%{price} per week", price: Money.format(value))

  def display_price(%{period: "year", price: value}),
    do: t("%{price} per year", price: Money.format(value))

  def display_price(home), do: price(home)

  def price(%{transaction: "sale", price: value}), do: Money.format(value) <> " for sale"
  def price(h), do: Money.format(h.price) <> " per " <> h.period

  def preview(e, items) do
    homes =
      for %{selected: true, home: h} <- items do
        "#{h.title}, #{h.area} · #{price(h)}\n#{SquareWeb.Endpoint.url()}/homes/#{h.id}"
      end

    if homes != [] do
      first_name = e.contact.name |> String.split() |> List.first()

      "Hi #{first_name}, here are the properties I shortlisted for you.\n\n" <>
        Enum.join(homes, "\n\n") <> "\n\nWould you like to arrange a viewing?"
    end
  end
end
