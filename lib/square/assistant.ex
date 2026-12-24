defmodule Square.Assistant do
  @moduledoc "Prepare drafts from assigned records. Staff must review every change before applying it."
  import Square.I18n, only: [t: 1, t: 2, t_mark: 1, ui_text: 1, local_date: 2]
  import Ecto.Query, except: [update: 3]
  alias Square.{Activity, Clock, CRM, Dashboard, Inventory, Rentals, Repo, Scope, Viewings}
  alias Square.Assistant.{Terms, Writing}

  @columns %{"en" => "description", "ms" => "description_ms", "zh" => "description_zh"}
  @lost t_mark(
          "This record changed or is no longer assigned to you. Reopen it before continuing."
        )
  @limits %{
    "listing" => 3000,
    "reply" => 2000,
    "summary" => 6000,
    "note" => 1500,
    "agreement" => 12000
  }

  def choices(s) do
    listings =
      for l <- Inventory.list(s),
          l.status != "archived",
          !l.space.property.sold,
          do: {l.title, l.id}

    enquiries =
      for e <- CRM.enquiries(s),
          !e.pending_review,
          do: {"#{e.contact.name} · #{e.listing_title}", e.id}

    rentals =
      for t <- Rentals.list(s),
          space = Inventory.space(s, t.space_id),
          tenant = CRM.contact(s, hd(t.tenant_ids)) do
        {"#{space.property_name} · #{tenant.name} · #{local_date(t.start_date, "%-d %b %Y")}",
         t.id}
      end

    [
      {"listing_id", t("Describe a property"), listings, "/listings"},
      {"enquiry_id", t("Reply or make a note"), enquiries, "/enquiries"},
      {"tenancy_id", t("Draft tenancy terms"), rentals, "/rentals"}
    ]
  end

  def open(s, params) do
    language = if params["language"] in ~w(en ms zh), do: params["language"], else: "en"

    case params do
      %{"listing_id" => id} -> listing(s, Dashboard.id(id), language)
      %{"enquiry_id" => id} -> enquiry(s, Dashboard.id(id), params["tool"], language)
      %{"tenancy_id" => id} -> agreement(s, Dashboard.id(id))
      _ -> :index
    end
  end

  defp listing(s, id, language) do
    with %{} = l <- Inventory.get(s, id),
         true <- l.status != "archived" and not l.space.property.sold do
      public = l |> Inventory.summary() |> Inventory.public_fields()

      current =
        case language do
          "ms" -> l.description_ms
          "zh" -> l.description_zh
          _ -> l.description
        end

      %{
        key: "listing_id",
        id: id,
        title: l.title,
        back: "/listings/#{id}",
        tools: ["listing"],
        tool: "listing",
        language: language,
        published: l.status == "published",
        existing: current,
        body: Writing.description(public, language),
        snapshot: {public, l.status, l.agent_id}
      }
    else
      _ -> nil
    end
  end

  defp enquiry(s, id, requested, language) do
    with %{pending_review: false} = e <- CRM.enquiry(s, id) do
      home = Inventory.public_listing(s.agency_id, e.listing_id)

      tools =
        cond do
          e.status == "won" and e.transaction == "rent" and is_nil(e.tenancy_id) and !is_nil(home) ->
            ~w(terms summary)

          e.status in ~w(won lost) ->
            ["summary"]

          true ->
            ~w(reply note summary)
        end

      tool = if requested in tools, do: requested, else: hd(tools)
      language = if tool == "reply", do: language, else: "en"
      agent = Scope.names(s)[e.agent_id]
      bookings = if tool in ["reply", "summary"], do: Viewings.for_enquiry(s, id), else: []

      current =
        bookings
        |> Enum.filter(&Viewings.open?/1)
        |> Enum.min_by(& &1.starts_at, DateTime, fn -> nil end)

      upcoming = if current && DateTime.after?(current.starts_at, Clock.now(s)), do: current

      body =
        case tool do
          "summary" ->
            Writing.handover(
              e,
              agent,
              Activity.list(s, "enquiry", id),
              bookings
            )

          "reply" ->
            Writing.reply(e, home, language, s.name, upcoming)

          _ ->
            ""
        end

      %{
        key: "enquiry_id",
        id: id,
        first_reply: e.status == "new",
        customer: e.contact.name,
        title: "#{e.contact.name} · #{e.listing_title}",
        back: "/enquiries/#{id}",
        tools: tools,
        tool: tool,
        language: language,
        body: body,
        viewing_link: viewing_link(home, current, id),
        existing: e.message,
        snapshot: {e, home},
        next_action: e.next_action,
        follow_up: e.follow_up
      }
    else
      _ -> nil
    end
  end

  defp viewing_link(_, %{id: id}, _), do: {t_mark("Open viewing"), "/calendar/#{id}"}
  defp viewing_link(nil, _, _), do: nil
  defp viewing_link(_, _, id), do: {t_mark("Book viewing"), "/calendar/new?enquiry_id=#{id}"}

  defp agreement(s, id) do
    with %{} = t <- Rentals.get(s, id),
         %{} = space <- Inventory.space(s, t.space_id),
         %{} = owner <- CRM.contact(s, t.owner_id) do
      tenants = Enum.map(t.tenant_ids, &CRM.contact(s, &1).name)

      %{
        key: "tenancy_id",
        id: id,
        title: space.property_name,
        back: "/rentals/#{id}",
        tools: ["agreement"],
        tool: "agreement",
        language: "en",
        body: Writing.agreement(t, space, owner.name, tenants),
        snapshot: {t, space, owner.name, tenants}
      }
    else
      _ -> nil
    end
  end

  def limit(tool), do: @limits[tool]

  def path(item, tool, lang),
    do:
      "/assistant?" <>
        URI.encode_query(%{item.key => item.id, "tool" => tool, "language" => lang})

  defp current(s, d) do
    open(s, %{d.key => d.id, "tool" => d.tool, "language" => d.language})
  end

  defp drafts(s, id, tool, lang) do
    from d in "assistant_drafts",
      where:
        d.agency_id == ^s.agency_id and d.actor_id == ^s.actor_id and d.record_id == ^id and
          d.tool == ^tool and d.language == ^lang,
      select: %{id: d.id, fields: d.fields, saved_at: type(d.saved_at, :utc_datetime)}
  end

  def saved(s, item) do
    if current(s, item) == item, do: Repo.one(drafts(s, item.id, item.tool, item.language))
  end

  def terms(s, id, raw) do
    with token when is_integer(token) <- Dashboard.id(raw),
         %{tool: "terms"} <- open(s, %{"enquiry_id" => id, "tool" => "terms"}),
         %{fields: fields} <- Repo.one(where(drafts(s, id, "terms", "en"), [d], d.id == ^token)) do
      fields
    else
      _ -> %{}
    end
  end

  def discard(s, item) do
    reviewed(s, item, fn ->
      Repo.delete_all(drafts(s, item.id, item.tool, item.language))
      {:ok, :discarded}
    end)
  end

  def save(s, item, params) do
    reviewed(s, item, fn ->
      with {:ok, fields} <- validate(item.tool, params) do
        attrs = %{
          agency_id: s.agency_id,
          actor_id: s.actor_id,
          record_id: item.id,
          tool: item.tool,
          language: item.language,
          fields: fields,
          saved_at: Clock.now(s)
        }

        {1, [%{id: id}]} =
          Repo.insert_all("assistant_drafts", [attrs],
            conflict_target: [:agency_id, :actor_id, :record_id, :tool, :language],
            on_conflict: {:replace, [:fields, :saved_at]},
            returning: [:id]
          )

        {:ok, id}
      end
    end)
  end

  def apply_review(s, item, params) do
    result =
      reviewed(s, item, fn ->
        with {:ok, fields} <- validate(item.tool, params),
             {:ok, _} <- update(s, item, fields) do
          Repo.delete_all(drafts(s, item.id, item.tool, item.language))
          {:ok, item.back}
        end
      end)

    if match?({:ok, _}, result), do: Activity.notify(s)
    result
  end

  defp reviewed(s, item, fun) do
    Repo.transact(fn ->
      Repo.query!("SELECT pg_advisory_xact_lock($1)", [s.agency_id])

      if Scope.fetch(s.agency_id, s.actor_id) == s and current(s, item) == item,
        do: fun.(),
        else: {:error, ui_text(@lost)}
    end)
  end

  defp validate("terms", params), do: Terms.validate(params)

  defp validate(tool, %{"body" => body} = params)
       when is_binary(body) and is_map_key(@limits, tool) do
    body = String.trim(body)

    cond do
      String.length(body) not in 1..limit(tool) ->
        {:error, t("Use 1 to %{limit} characters.", limit: limit(tool))}

      String.contains?(body, ["{{", "}}"]) ->
        {:error, t("Replace the merge fields before saving.")}

      tool == "note" and params["schedule"] == "true" ->
        with action when is_binary(action) <- params["next_action"],
             true <- String.length(String.trim(action)) in 1..200,
             date when is_binary(date) <- params["follow_up"],
             {:ok, _} <- Date.from_iso8601(date) do
          {:ok,
           %{
             "body" => body,
             "schedule" => "true",
             "next_action" => String.trim(action),
             "follow_up" => date
           }}
        else
          _ -> {:error, t("Enter the next action and its date.")}
        end

      true ->
        {:ok, %{"body" => body}}
    end
  end

  defp validate(_, _), do: {:error, t("Enter some text first.")}

  defp update(s, %{tool: "listing"} = d, fields),
    do: Inventory.apply_copy(s, d.id, %{@columns[d.language] => fields["body"]})

  defp update(s, %{tool: "note"} = d, fields) do
    attrs = Map.take(fields, ~w(next_action follow_up)) |> Map.put("note", fields["body"])
    CRM.update_enquiry(s, d.id, attrs)
  end

  defp update(_, _, _), do: {:error, t("Choose a listing or note to apply changes.")}

  def suggested_action(s, note) when is_binary(note) do
    case Regex.run(
           ~r/\b(?:call|phone|email|contact|send|arrange|book|follow up|check|confirm)\b[^.?!\n]{0,150}/iu,
           note
         ) do
      [action] ->
        today = Clock.today(s)

        date =
          cond do
            Regex.match?(~r/\btomorrow\b/i, action) -> Date.add(today, 1)
            Regex.match?(~r/\btoday\b/i, action) -> today
            true -> Regex.run(~r/\b\d{4}-\d\d-\d\d\b/, action) |> List.wrap() |> List.first()
          end

        %{"schedule" => "true", "next_action" => String.trim(action), "follow_up" => date}

      _ ->
        %{}
    end
  end
end
