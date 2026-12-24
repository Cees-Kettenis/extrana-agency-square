defmodule Square.Insights.Rules do
  @moduledoc """
  Suggestions are recomputed from the same assignments, matches and ledger as
  their destination pages. Each key describes one fact, so dismissal survives
  refresh but never hides the next publication, rent period or renewal window.
  """
  import Ecto.Query
  import Square.I18n, only: [t: 1, t: 2, local_date: 2]
  alias Square.{Clock, CRM, Inventory, Money, Rentals, Repo, Tools, Viewings}
  alias Square.CRM.Matching
  alias Square.Rentals.Ledger

  def items(s) do
    now = Clock.now(s)
    today = day(now)
    {pending, enquiries} = Enum.split_with(CRM.enquiries(s), & &1.pending_review)
    bookings = Viewings.for_enquiries(s, Enum.map(enquiries, & &1.id))
    by_deal = Enum.group_by(bookings, & &1.enquiry_id)
    assigned = Inventory.list(s) |> Enum.filter(&(&1.status == "published"))
    portfolio = Rentals.portfolio(s)
    publications = events(s, "listing", ["published"])
    open = Enum.reject(enquiries, &(&1.status in ~w(won lost)))

    viewings(open, by_deal, now) ++
      contact_reviews(pending) ++
      arrears(portfolio, today) ++
      coverage(s) ++
      leads(s, open, by_deal, today) ++
      opportunities(s, open, publications) ++
      stock(s, assigned, enquiries, by_deal, publications, today) ++
      renewals(portfolio) ++ owners(s, assigned, portfolio, today)
  end

  defp day(dt), do: Clock.local(dt) |> NaiveDateTime.to_date()
  defp date(d), do: local_date(d, "%-d %b %Y")

  defp item(id, category, title, detail, action, path, agent_id, property_id) do
    %{
      id: id,
      category: category,
      title: title,
      detail: detail,
      action: action,
      path: path,
      agent_id: agent_id,
      property_id: property_id
    }
  end

  # Never project an activity's private details. IDs also give a definite
  # ordering when two changes are made during the same second.
  defp events(s, type, actions) do
    from(a in "activities",
      where: a.agency_id == ^s.agency_id and a.record_type == ^type and a.action in ^actions,
      group_by: a.record_id,
      select: {a.record_id, %{at: type(max(a.at), :utc_datetime), version: max(a.id)}}
    )
    |> Repo.all()
    |> Map.new()
  end

  defp coverage(s) do
    for row <- Tools.coverage_alerts(s) do
      item("cover-#{row.id}", t("Leave"), row.title, row.detail, row.action, row.path, nil, nil)
    end
  end

  defp contact_reviews(pending) do
    for e <- pending do
      item(
        "contact-review-#{e.id}",
        t("Contact"),
        e.listing_title,
        t("Check a possible duplicate before following up."),
        t("Compare contacts"),
        "/enquiries/#{e.id}#review-contact",
        e.agent_id,
        e.property_id
      )
    end
  end

  defp viewings(open, bookings, now) do
    rows =
      for e <- open,
          b <- Map.get(bookings, e.id, []),
          Viewings.open?(b),
          b.status != "confirmed" or DateTime.compare(b.ends_at, now) != :gt do
        {detail, action} =
          cond do
            b.status == "confirmed" ->
              {t("Viewing on %{date} ended without a recorded outcome.",
                 date: date(day(b.starts_at))
               ), t("Record outcome")}

            DateTime.after?(b.starts_at, now) ->
              {t("%{time} needs confirmation.", time: Viewings.display_stamp(b.starts_at)),
               t("Review time")}

            true ->
              {t("The time on %{date} passed before confirmation.", date: date(day(b.starts_at))),
               t("Reschedule or cancel")}
          end

        {b.starts_at,
         item(
           "viewing-#{b.id}-#{b.revision}-#{b.status}-#{DateTime.after?(b.starts_at, now)}",
           t("Viewing"),
           "#{e.contact.name} · #{e.listing_title}",
           detail,
           action,
           "/calendar/#{b.id}",
           b.agent_id,
           b.property_id
         )}
      end

    rows |> Enum.sort_by(&elem(&1, 0), DateTime) |> Enum.map(&elem(&1, 1))
  end

  defp leads(s, open, bookings, today) do
    activity =
      events(
        s,
        "enquiry",
        ~w(New Contacted Negotiation Viewing Follow-up Reassigned) ++
          [
            "Viewing completed",
            "Viewing no show",
            "Viewing cancelled",
            "Contact reviewed",
            "Created shortlist link",
            "Replaced shortlist link",
            "Matching preferences updated",
            "Shortlisted"
          ]
      )

    for e <- open,
        is_nil(e.follow_up),
        !Enum.any?(Map.get(bookings, e.id, []), &Viewings.open?/1),
        last = Map.get(activity, e.id, %{version: 0, at: e.created_at}),
        days = Date.diff(today, day(last.at)),
        days >= if(e.status == "new", do: 2, else: 7) do
      reason =
        if e.status == "new",
          do:
            t("Still marked new after %{days} days.", days: Date.diff(today, day(e.created_at))),
          else: t("No progress logged for %{days} days and no follow-up date.", days: days)

      item(
        "lead-#{e.id}-#{last.version}",
        t("Follow-up"),
        "#{e.contact.name} · #{e.listing_title}",
        Enum.join(Enum.reject([reason, CRM.display_action(e.next_action)], &is_nil/1), " "),
        t("Review enquiry"),
        "/enquiries/#{e.id}",
        e.agent_id,
        e.property_id
      )
    end
  end

  defp opportunities(_, [], _), do: []
  defp opportunities(_, _, pubs) when map_size(pubs) == 0, do: []

  defp opportunities(s, open, pubs) do
    ids = Enum.map(open, & &1.id)

    created =
      Repo.all(
        from a in "activities",
          where:
            a.agency_id == ^s.agency_id and a.record_type == "enquiry" and a.record_id in ^ids,
          group_by: a.record_id,
          select: {a.record_id, min(a.id)}
      )
      |> Map.new()

    selected =
      Repo.all(
        from i in "shortlist_items",
          where: i.agency_id == ^s.agency_id and i.enquiry_id in ^ids,
          select: {i.enquiry_id, i.listing_id}
      )
      |> MapSet.new()

    stock = Inventory.published(s.agency_id) |> Enum.filter(&Map.has_key?(pubs, &1.id))

    Enum.flat_map(open, fn e ->
      candidates =
        for home <- stock,
            home.id != e.listing_id,
            !MapSet.member?(selected, {e.id, home.id}),
            newer?(pubs[home.id], e, created[e.id]),
            do: home

      matches =
        if candidates == [],
          do: [],
          else:
            Matching.rank(s, e, [], candidates).items
            |> Enum.filter(&(&1.out_of >= 2 and &1.score == &1.out_of))

      case matches do
        [] ->
          []

        [best | rest] ->
          version = Enum.map(matches, &pubs[&1.id].version) |> Enum.max()

          reason =
            if rest == [],
              do: t("Matches all %{total} preferences.", total: best.out_of),
              else: t("%{total} new homes match every saved preference.", total: length(matches))

          [
            item(
              "matches-#{e.id}-#{version}",
              t("New match"),
              "#{e.contact.name} · #{best.home.title}",
              "#{Matching.display_price(best.home)} · #{reason}",
              t("Review matches"),
              "/enquiries/#{e.id}?matches=1",
              e.agent_id,
              e.property_id
            )
          ]
      end
    end)
  end

  defp newer?(pub, e, nil), do: DateTime.after?(pub.at, e.created_at)
  defp newer?(pub, _, version), do: pub.version > version

  defp stock(s, assigned, enquiries, bookings, pubs, today) do
    recent =
      enquiries
      |> Enum.filter(&(Date.diff(today, day(&1.created_at)) in 0..29))
      |> Enum.group_by(& &1.listing_id)

    Enum.flat_map(assigned, fn l ->
      enquiries = Map.get(recent, l.id, [])
      published = pubs[l.id]

      idle =
        if published,
          do: min(Date.diff(today, day(published.at)), Date.diff(today, l.available_from)),
          else: 0

      cond do
        length(enquiries) >= 3 and Enum.all?(enquiries, &is_nil(bookings[&1.id])) ->
          [
            item(
              "interest-#{l.id}-#{hd(enquiries).id}",
              t("Listing"),
              l.title,
              t(
                "%{total} enquiries in your records in the last 30 days, with no viewings booked.",
                total: length(enquiries)
              ),
              t("Review listing"),
              "/listings/#{l.id}",
              l.agent_id,
              l.space.property_id
            )
          ]

        l.transaction == "rent" and idle >= 45 and
            Rentals.available?(s, l.space_id, Date.add(today, -45), today) ->
          [
            item(
              "vacancy-#{l.id}-#{published.version}",
              t("Vacancy"),
              l.title,
              t(
                "Advertised for at least 45 days without a tenancy in that period. Check the asking rent."
              ),
              t("Review rent"),
              "/listings/#{l.id}",
              l.agent_id,
              l.space.property_id
            )
          ]

        true ->
          []
      end
    end)
  end

  defp renewals(portfolio) do
    for %{tenancy: t} = row <- portfolio,
        row.window,
        is_nil(row.renewal) or row.renewal.status == "interested" do
      action = if row.renewal, do: t("Propose terms"), else: t("Review renewal")

      item(
        "renewal-#{t.id}-#{row.window}-#{if row.renewal, do: "interested", else: "new"}",
        t("Renewal"),
        row.title,
        t("%{name}’s term ends on %{date}.", name: row.tenant.name, date: date(t.end_date)),
        action,
        "/rentals/#{t.id}#renewal",
        t.agent_id,
        t.property_id
      )
    end
  end

  defp arrears(portfolio, today) do
    for %{tenancy: t} = row <- portfolio,
        t.status == "active",
        !t.paused,
        row.totals.overdue > 0,
        charges = Ledger.charges(t) |> Enum.filter(&Date.before?(&1.due_on, today)),
        length(charges) >= 2,
        count = late_periods(t, charges),
        count >= 2 do
      item(
        "late-#{t.id}-#{List.last(charges).id}",
        t("Rent"),
        row.title,
        t("%{name} has been late in %{periods} rent periods. %{amount} remains overdue.",
          name: row.tenant.name,
          periods: count,
          amount: Money.format(row.totals.overdue)
        ),
        t("Review payment history"),
        "/rentals/#{t.id}",
        t.agent_id,
        t.property_id
      )
    end
  end

  # Count distinct periods, not payment submissions. A reversed receipt no
  # longer represents a payment. Current arrears always come from Ledger.
  defp late_periods(tenancy, charges) do
    receipts =
      for p <- Ledger.payments(tenancy),
          !p.reversed,
          !p.reversal_of,
          a <- p.allocations,
          do: {a.charge_id, p.date}

    Enum.count(charges, fn c ->
      c.balance > 0 or
        Enum.any?(receipts, fn {id, paid} -> id == c.id and Date.after?(paid, c.due_on) end)
    end)
  end

  defp owners(s, assigned, portfolio, today) do
    ids =
      MapSet.new(
        Enum.map(assigned, & &1.space.property.owner_id) ++
          for(%{tenancy: t} <- portfolio, t.status == "active", do: t.owner_id)
      )

    actions = Enum.map(CRM.owner_stages(), &("Owner · " <> String.replace(&1, "_", " ")))

    history =
      events(s, "contact", ["Recorded manual WhatsApp send", "Recorded WhatsApp reply" | actions])

    for c <- CRM.contacts(s),
        "owner" in c.roles,
        MapSet.member?(ids, c.id),
        c.owner_stage != "declined",
        is_nil(c.follow_up),
        last = Map.get(history, c.id, %{version: 0, at: c.created_at}),
        days = Date.diff(today, day(last.at)),
        days >= 30 do
      item(
        "owner-#{c.id}-#{last.version}",
        t("Owner"),
        c.name,
        t("No owner conversation logged for %{days} days. Share a property update.", days: days),
        t("Open contact"),
        "/contacts/#{c.id}",
        c.agent_id,
        nil
      )
    end
  end
end
