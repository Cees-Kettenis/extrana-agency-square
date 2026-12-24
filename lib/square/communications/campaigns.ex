defmodule Square.Communications.Campaigns do
  @moduledoc false
  import Ecto.Query
  import Square.I18n, only: [t_mark: 1]

  alias Square.{Activity, Clock, Communications, CRM, Inventory, Money, Repo, Scope}
  alias Square.Communications.{Campaign, Message}

  def preview(s, params) do
    segment = params["segment"] || "owner"
    body = String.trim(params["body"] || "")
    follow_up = String.trim(params["follow_up"] || "")

    with true <- String.length(body) in 1..1800 and String.length(follow_up) <= 1800,
         {:ok, contacts} <- audience(s, segment),
         {:ok, listing} <- lookup(s, params["listing_id"]),
         {:ok, due_at} <- due_at(s, params["due_at"]) do
      agents = Map.new(Scope.agents(s), &{&1.id, &1.name})

      {rows, _} =
        Enum.map_reduce(contacts, MapSet.new(), fn c, seen ->
          fields = fields(c, agents[c.agent_id], listing)
          text = merge(body, fields)
          follow = merge(follow_up, fields)
          destination = Communications.number(c)

          reason =
            Communications.exclusion(s, c, "marketing") ||
              if(MapSet.member?(seen, destination), do: "Duplicate WhatsApp number")

          errors =
            Regex.scan(~r/\{\{.*?\}\}|[{}]/u, text <> follow) |> List.flatten() |> Enum.uniq()

          row = %{
            id: c.id,
            name: c.name,
            agent_id: c.agent_id,
            number: destination,
            body: text,
            follow_up: follow,
            reason: reason,
            errors: errors
          }

          {row, if(reason, do: seen, else: MapSet.put(seen, destination))}
        end)

      excluded = Enum.count(rows, & &1.reason)

      {:ok,
       %{
         request_id: Ecto.UUID.generate(),
         actor_id: s.actor_id,
         agency_id: s.agency_id,
         params: params,
         segment: segment,
         body: body,
         follow_up: unless(follow_up == "", do: follow_up),
         listing_id: listing && listing.id,
         due_at: due_at,
         rows: rows,
         eligible: length(rows) - excluded,
         excluded: excluded,
         ready: excluded < length(rows) and Enum.all?(rows, &(&1.errors == []))
       }}
    else
      false -> {:error, t_mark("Enter a message. Each message can be up to 1,800 characters.")}
      error -> error
    end
  end

  defp audience(s, segment) do
    contacts = CRM.contacts(s) |> Enum.sort_by(& &1.id)

    case segment do
      role when role in ~w(owner tenant buyer renter) ->
        {:ok, Enum.filter(contacts, &(role in &1.roles))}

      "contact:" <> id ->
        case Enum.find(contacts, &(to_string(&1.id) == id)) do
          nil -> {:error, :forbidden}
          c -> {:ok, [c]}
        end

      _ ->
        {:error, t_mark("Choose a segment or an individual.")}
    end
  end

  defp lookup(_, id) when id in [nil, ""], do: {:ok, nil}

  defp lookup(s, id) do
    with {n, ""} when n in 1..9_223_372_036_854_775_807 <- Integer.parse(to_string(id)),
         listing when not is_nil(listing) <- Inventory.public_listing(s.agency_id, n) do
      {:ok, listing}
    else
      _ -> {:error, t_mark("This listing is no longer public. Choose a different home.")}
    end
  end

  defp due_at(s, value) when value in [nil, ""], do: {:ok, Clock.now(s)}

  defp due_at(s, value) do
    with {:ok, dt} <-
           NaiveDateTime.from_iso8601(if byte_size(value) == 16, do: value <> ":00", else: value),
         instant = Clock.utc(NaiveDateTime.to_date(dt), NaiveDateTime.to_time(dt)),
         false <- DateTime.before?(instant, Clock.now(s)) do
      {:ok, instant}
    else
      _ -> {:error, t_mark("Choose a time in the future.")}
    end
  end

  defp fields(c, agent, listing) do
    base = %{"name" => c.name, "agent" => agent}

    if listing do
      Map.merge(base, %{
        "listing" => listing.title,
        "price" =>
          Money.format(listing.price) <>
            if(listing.transaction == "rent", do: " per #{listing.period}", else: ""),
        "link" => SquareWeb.Endpoint.url() <> "/homes/#{listing.id}"
      })
    else
      base
    end
  end

  defp merge(text, fields),
    do: Regex.replace(~r/\{\{\s*(\w+)\s*\}\}/, text, fn all, key -> Map.get(fields, key, all) end)

  def approve(s, p) do
    Communications.locked(s, fn ->
      previous = Repo.get_by(Campaign, agency_id: s.agency_id, request_id: p.request_id)

      cond do
        p.agency_id != s.agency_id or p.actor_id != s.actor_id ->
          {:error, :forbidden}

        previous && previous.actor_id == s.actor_id ->
          {:ok, previous}

        previous ->
          {:error, :forbidden}

        !p.ready ->
          {:error, t_mark("Check the audience and resolve all merge fields before approval.")}

        true ->
          with {:ok, fresh} <- preview(s, p.params) do
            # "Next run" starts at approval. The wall clock can advance during review.
            reviewed =
              if p.params["due_at"] in [nil, ""], do: %{p | due_at: fresh.due_at}, else: p

            if reviewed == %{fresh | request_id: p.request_id} do
              schedule(s, reviewed)
            else
              {:error,
               t_mark("Audience or message details changed. Preview again before approval.")}
            end
          end
      end
    end)
  end

  defp schedule(s, p) do
    now = Clock.now(s)

    attrs =
      Map.take(p, [
        :agency_id,
        :actor_id,
        :request_id,
        :listing_id,
        :segment,
        :body,
        :follow_up,
        :due_at
      ])

    campaign = Repo.insert!(struct!(%Campaign{approved_at: now}, attrs))

    for row <- p.rows do
      initial = %Message{
        source_type: "campaign",
        source_id: campaign.id,
        agency_id: s.agency_id,
        agent_id: row.agent_id,
        recipient_id: row.id,
        destination: row.number,
        purpose: "marketing",
        key: "campaign:#{campaign.id}:#{row.id}",
        body: row.body,
        due_at: p.due_at
      }

      if row.reason do
        Communications.enqueue(s, %{
          initial
          | status: "skipped",
            reason: row.reason,
            processed_at: now
        })
      else
        Communications.enqueue(s, initial)

        if p.follow_up do
          Communications.enqueue(s, %{
            initial
            | key: initial.key <> ":follow",
              body: row.follow_up,
              follow_up: true,
              due_at: DateTime.add(p.due_at, 3, :day)
          })
        end
      end
    end

    Activity.log(
      s,
      "campaign",
      campaign.id,
      "Approved simulated WhatsApp outreach",
      "#{p.eligible} eligible · #{p.excluded} excluded"
    )

    {:ok, campaign}
  end

  def delivery(s, m, c) do
    campaign = Repo.get_by!(Campaign, agency_id: s.agency_id, id: m.source_id)

    with true <- c.agent_id == m.agent_id and m.destination == Communications.number(c),
         true <- campaign.segment == "contact:#{c.id}" or campaign.segment in c.roles,
         {:ok, listing} <- lookup(s, campaign.listing_id),
         %Scope{} = agent <- Scope.fetch(s.agency_id, c.agent_id),
         fields = fields(c, agent.name, listing),
         text = merge(if(m.follow_up, do: campaign.follow_up, else: campaign.body), fields),
         true <- text == m.body do
      if m.follow_up, do: check_initial(s, m), else: {:ok, text}
    else
      {:error, reason} -> {:skip, reason}
      nil -> {:skip, "Assigned agent is no longer active"}
      false -> {:skip, "Recipient or message changed since approval"}
    end
  end

  defp check_initial(s, m) do
    first =
      Repo.one(
        from x in Message,
          where:
            x.agency_id == ^s.agency_id and x.source_type == "campaign" and
              x.source_id == ^m.source_id and x.recipient_id == ^m.recipient_id and
              not x.follow_up
      )

    cond do
      first.status != "sent" ->
        {:skip, "Initial message was not delivered"}

      first.reply ->
        {:skip, "Contact already replied"}

      DateTime.diff(Clock.now(s), first.processed_at, :second) < 3 * 86400 ->
        {:skip, "Too soon after late initial delivery"}

      true ->
        {:ok, m.body}
    end
  end
end
