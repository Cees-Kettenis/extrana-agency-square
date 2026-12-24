defmodule Square.Communications do
  @moduledoc """
  WhatsApp simulation. Operational notices require a current source decision
  and valid destination. Marketing always requires an explicit grant.
  No adapter in this module can make an external request.
  """
  @behaviour Square.Delivery

  import Ecto.Query
  import Square.I18n, only: [t_mark: 1, t: 1, t: 2, ui_text: 1]
  alias Square.{Activity, Clock, CRM, Repo, Scope, Tasks}
  alias Square.Communications.{Campaigns, Message, Permission, Template}

  # Source contexts store canonical English reasons for decisions and audit.
  @known_reasons [
    t_mark("Awaiting simulated delivery"),
    t_mark("Duplicate WhatsApp number"),
    t_mark("Assigned agent is no longer active"),
    t_mark("Recipient or message changed since approval"),
    t_mark("Initial message was not delivered"),
    t_mark("Contact already replied"),
    t_mark("Too soon after late initial delivery"),
    t_mark("Marketing permission missing"),
    t_mark("Marketing permission withdrawn"),
    t_mark("Viewing permission withdrawn"),
    t_mark("Rent permission withdrawn"),
    t_mark("Marketing permission missing for this number"),
    t_mark("Contact pending duplicate review"),
    t_mark("WhatsApp number missing or invalid"),
    t_mark("Stopped after recorded reply"),
    t_mark("Stopped after simulated reply"),
    t_mark("Simulated provider unavailable"),
    t_mark("Simulated delivery only"),
    t_mark("Contact unavailable"),
    t_mark("Tenancy or recipient changed"),
    t_mark("Rent settled"),
    t_mark("Tenancy inactive"),
    t_mark("Reminder sequence changed"),
    t_mark("Superseded by human review"),
    t_mark("Superseded by a later step"),
    t_mark("Enquiry closed or listing withdrawn"),
    t_mark("Agent changed"),
    t_mark("Appointment is no longer confirmed for this recipient"),
    t_mark("Listing or enquiry is no longer available"),
    t_mark("Viewing has already started"),
    t_mark("Property access has changed since the viewing was confirmed"),
    t_mark("Appointment has changed"),
    t_mark("Replaced by the viewing reminder"),
    t_mark("Viewing cancelled"),
    t_mark("Viewing completed"),
    t_mark("Viewing confirmed"),
    t_mark("Viewing rescheduled"),
    t_mark("Viewing no-show"),
    t_mark("Viewing proposed")
  ]

  def display_reason("Cancelled by " <> name), do: t("Cancelled by %{name}", name: name)

  def display_reason("Reminders paused · " <> reason),
    do: t("Reminders paused · %{reason}", reason: reason)

  def display_reason(reason) when reason in @known_reasons, do: ui_text(reason)
  def display_reason(reason), do: reason

  defp purpose_label("marketing"), do: t("Marketing")
  defp purpose_label("rent"), do: t("Rent")
  defp purpose_label("viewing"), do: t("Viewing")

  def today(_, _), do: []
  def search(_, _), do: []

  def seed!(s) do
    for id <- [101, 102] do
      {:ok, _} = permission(s, id, "marketing", true, "Owner registration form")
    end

    {:ok, _} =
      save_template(
        s,
        "Owner introduction",
        "Hi {{name}}, this is {{agent}}. Are you considering renting out your property this year?"
      )

    {:ok, _} =
      save_template(
        s,
        "Property introduction",
        "Hi {{name}}, would you like to see {{listing}}? The asking price is {{price}}. View the photos here {{link}}"
      )

    :ok
  end

  def templates(s),
    do: Repo.all(from t in Template, where: t.agency_id == ^s.agency_id, order_by: t.id)

  def save_template(s, name, body) do
    name = String.trim(name)
    body = String.trim(body)

    if String.length(name) in 1..70 and String.length(body) in 1..1800 do
      locked(s, fn ->
        t = %Template{
          agency_id: s.agency_id,
          actor_id: s.actor_id,
          name: name,
          body: body,
          at: Clock.now(s)
        }

        case Repo.insert(t, on_conflict: :nothing, conflict_target: [:agency_id, :name]) do
          {:ok, %{id: nil}} ->
            {:error, t_mark("This template name already exists. Choose a new name.")}

          {:ok, t} ->
            Activity.log(s, "template", t.id, "Saved message template", t.name)
            {:ok, t}
        end
      end)
    else
      {:error, t_mark("Enter a template name and a message of up to 1,800 characters.")}
    end
  end

  def permission(s, contact_id, purpose, granted, source)
      when purpose in ~w(marketing rent viewing) and is_boolean(granted) and is_binary(source) do
    locked(s, fn ->
      contact = Enum.find(CRM.contacts(s), &(&1.id == contact_id))

      cond do
        is_nil(contact) ->
          {:error, :forbidden}

        granted and purpose == "marketing" and String.length(number(contact)) not in 7..15 ->
          {:error,
           t_mark("Enter a WhatsApp number on the contact before recording marketing permission.")}

        String.length(String.trim(source)) not in 1..150 ->
          {:error, t_mark("Record where the permission decision came from.")}

        true ->
          p =
            Repo.insert!(%Permission{
              agency_id: s.agency_id,
              actor_id: s.actor_id,
              contact_id: contact_id,
              destination: number(contact),
              purpose: purpose,
              granted: granted,
              source: String.trim(source),
              at: Clock.now(s)
            })

          action = if granted, do: "Granted", else: "Withdrew"

          Activity.log(
            s,
            "contact",
            contact_id,
            "#{action} WhatsApp #{purpose} permission",
            p.source
          )

          {:ok, p}
      end
    end)
  end

  def permission(_, _, _, _, _), do: {:error, :invalid}

  def permissions(s) do
    ids = Enum.map(CRM.contacts(s), & &1.id)

    Repo.all(
      from p in Permission,
        where: p.agency_id == ^s.agency_id and p.contact_id in ^ids,
        order_by: [desc: p.id]
    )
  end

  @doc false
  def exclusion(s, c, purpose) do
    latest =
      Repo.one(
        from p in Permission,
          where:
            p.agency_id == ^s.agency_id and p.contact_id == ^c.id and p.channel == "whatsapp" and
              p.purpose == ^purpose,
          order_by: [desc: p.id],
          limit: 1
      )

    case permission_state(c, purpose, latest) do
      :missing ->
        "Marketing permission missing"

      :withdrawn ->
        "#{String.capitalize(purpose)} permission withdrawn"

      :changed_number ->
        "Marketing permission missing for this number"

      _ ->
        cond do
          c.pending_review -> "Contact pending duplicate review"
          String.length(number(c)) not in 7..15 -> "WhatsApp number missing or invalid"
          true -> nil
        end
    end
  end

  def permission_state(_, "marketing", nil), do: :missing
  def permission_state(_, _, nil), do: :service
  def permission_state(_, _, %Permission{granted: false}), do: :withdrawn

  def permission_state(c, "marketing", p),
    do: if(p.destination == number(c), do: :granted, else: :changed_number)

  def permission_state(_, _, _), do: :granted

  @doc false
  def number(c), do: c.phone_key || ""

  defdelegate preview(s, params), to: Campaigns
  defdelegate approve(s, preview), to: Campaigns

  defp scoped(s) do
    base = from m in Message, where: m.agency_id == ^s.agency_id

    if Scope.manager?(s) do
      base
    else
      assigned_ids = Enum.map(CRM.contacts(s), & &1.id)

      from m in base,
        where:
          (m.purpose != "marketing" and m.agent_id == ^s.actor_id) or
            (m.purpose == "marketing" and m.recipient_id in ^assigned_ids)
    end
  end

  def messages(s),
    do:
      Repo.all(
        from m in scoped(s), order_by: [asc: fragment("? <> 'scheduled'", m.status), desc: m.id]
      )

  def for_contact(s, id) do
    Repo.all(from m in scoped(s), where: m.recipient_id == ^id, order_by: [desc: m.id])
  end

  def charge_history(s, id) do
    base =
      case Tasks.lookup(s, "charge:#{id}") do
        %{status: "open"} -> from m in Message, where: m.agency_id == ^s.agency_id
        _ -> scoped(s)
      end

    Repo.all(
      from m in base,
        where: m.source_type == "charge" and m.source_id == ^id,
        order_by: [desc: m.id]
    )
  end

  defp stat_query(s, :reminders) do
    from m in scoped(s),
      where:
        m.status == "sent" and
          (m.purpose == "rent" or (m.purpose == "viewing" and like(m.key, "%:reminder")))
  end

  defp stat_query(s, :prevented) do
    from m in scoped(s),
      where: m.purpose == "rent" and m.status == "cancelled" and m.reason == "Rent settled"
  end

  def stats(s),
    do: Map.new([:reminders, :prevented], &{&1, Repo.aggregate(stat_query(s, &1), :count)})

  def stat_items(s, stat) do
    for m <- Repo.all(from m in stat_query(s, stat), order_by: [desc: m.id]) do
      name = CRM.contact(s, m.recipient_id).name

      %{
        title: "#{purpose_label(m.purpose)} · #{name}",
        detail:
          if(m.status == "sent",
            do: t("Simulated · %{body}", body: m.body),
            else: display_reason(m.reason)
          ),
        path: "/messages?tab=outbox#message-#{m.id}"
      }
    end
  end

  @impl true
  def schedule(s, %{
        source_type: type,
        source_id: id,
        purpose: purpose,
        channel: "whatsapp",
        recipient_id: recipient_id,
        agent_id: agent,
        key: key,
        due_at: %DateTime{} = at
      })
      when {type, purpose} in [{"charge", "rent"}, {"booking", "viewing"}] and is_binary(key) and
             key != "" and is_integer(id) do
    locked(s, fn ->
      if Scope.allowed?(s, agent) && Scope.agent?(s, agent) && CRM.contact(s, recipient_id) do
        m = %Message{
          agency_id: s.agency_id,
          source_type: type,
          source_id: id,
          purpose: purpose,
          recipient_id: recipient_id,
          agent_id: agent,
          key: key,
          due_at: DateTime.truncate(at, :second)
        }

        {:ok, enqueue(s, m)}
      else
        {:error, :forbidden}
      end
    end)
  end

  def schedule(_, _), do: {:error, :invalid}

  @doc false
  def enqueue(s, m) do
    case Repo.get_by(Message, agency_id: s.agency_id, key: m.key) do
      nil ->
        msg = Repo.insert!(m)
        log(s, msg)
        msg

      msg ->
        msg
    end
  end

  defp log(s, m) do
    Activity.log(
      s,
      "message",
      m.id,
      "WhatsApp simulation · #{m.status}",
      "#{String.capitalize(m.purpose)} · #{m.reason}"
    )
  end

  @impl true
  def cancel(s, type, id, reason) when type in ["charge", "booking"] do
    {:ok, _} =
      locked(s, fn ->
        pending =
          from m in scoped(s),
            where: m.source_type == ^type and m.source_id == ^id and m.status == "scheduled"

        {:ok, stop(s, pending, reason)}
      end)

    :ok
  end

  defp stop(s, query, reason) do
    Enum.map(Repo.all(query), &finish(s, &1, "cancelled", reason))
  end

  @doc "Internal cancellation after Viewings closes a booking on an affected enquiry."
  def cancel_booking(s, id, reason) do
    if Repo.in_transaction?() do
      pending =
        from m in Message,
          where:
            m.agency_id == ^s.agency_id and m.source_type == "booking" and m.source_id == ^id and
              m.status == "scheduled"

      stop(s, pending, reason)
      :ok
    else
      {:error, :forbidden}
    end
  end

  def cancel_outreach(s, id) do
    locked(s, fn ->
      case outreach(s, id, "scheduled") do
        nil ->
          {:error, :not_found}

        m ->
          pending =
            from x in scoped(s),
              where:
                x.source_type == "campaign" and x.source_id == ^m.source_id and
                  x.recipient_id == ^m.recipient_id and x.status == "scheduled"

          {:ok, stop(s, pending, "Cancelled by #{s.name}")}
      end
    end)
  end

  defp outreach(s, id, state),
    do:
      Repo.one(
        from m in scoped(s),
          where: m.id == ^id and m.status == ^state and m.source_type == "campaign"
      )

  @doc "Re-check an approved draft immediately before copying. No provider is called."
  def prepare_handoff(s, id), do: locked(s, fn -> available_draft(s, id) end, false)

  def mark_manual(s, id) do
    locked(s, fn ->
      with {:ok, m} <- available_draft(s, id) do
        entry =
          Repo.update!(
            Ecto.Changeset.change(m, manual_actor_id: s.actor_id, manual_at: Clock.now(s))
          )

        Activity.log(
          s,
          "contact",
          m.recipient_id,
          "Recorded manual WhatsApp send",
          "Outbox entry #{m.id}"
        )

        {:ok, entry}
      end
    end)
  end

  defp available_draft(s, id) do
    with true <- Scope.fetch(s.agency_id, s.actor_id) == s,
         %Message{manual_at: nil, reply: nil, purpose: "marketing"} = m <- outreach(s, id, "sent"),
         {:ok, _} <- decision(s, m) do
      {:ok, m}
    else
      {:skip, reason} -> {:error, reason}
      _ -> {:error, t_mark("This draft is no longer available.")}
    end
  end

  def reply(s, id, text) do
    locked(s, fn ->
      with %Message{reply: nil} = m <- outreach(s, id, "sent"),
           c when not is_nil(c) <- CRM.contact(s, m.recipient_id),
           true <- Scope.allowed?(s, c.agent_id) do
        if String.length(String.trim(text)) in 1..1000 do
          msg =
            Repo.update!(
              Ecto.Changeset.change(m, reply: String.trim(text), replied_at: Clock.now(s))
            )

          pending =
            from x in Message,
              where:
                x.agency_id == ^s.agency_id and x.source_type == "campaign" and
                  x.recipient_id == ^c.id and x.status == "scheduled"

          stop(
            s,
            pending,
            if(m.manual_at,
              do: "Stopped after recorded reply",
              else: "Stopped after simulated reply"
            )
          )

          {:ok, _} =
            Tasks.put(s, %{
              key: "reply:#{id}",
              kind: "reply",
              agent_id: c.agent_id,
              property_id: nil,
              contact_id: c.id,
              title: "Reply to #{c.name}",
              detail: msg.reply,
              path: "/messages?tab=outbox&contact_id=#{c.id}",
              due_on: Clock.today(s)
            })

          Activity.log(
            s,
            "contact",
            c.id,
            if(m.manual_at,
              do: "Recorded WhatsApp reply",
              else: "Received simulated WhatsApp reply"
            ),
            msg.reply
          )

          {:ok, msg}
        else
          {:error, t_mark("Enter a reply of up to 1,000 characters.")}
        end
      else
        _ -> {:error, t_mark("No unanswered message found.")}
      end
    end)
  end

  defp due(s),
    do:
      Repo.all(
        from m in scoped(s),
          where: m.status == "scheduled" and m.due_at <= ^Clock.now(s),
          order_by: [asc: m.due_at, asc: m.id]
      )

  def preview(s) do
    for m <- due(s) do
      c = CRM.contact(s, m.recipient_id)

      %{
        title:
          "#{purpose_label(m.purpose)} · #{if c, do: c.name, else: t("Unavailable contact")}",
        detail: content(s, m),
        path: "/messages?tab=outbox#message-#{m.id}"
      }
    end
  end

  def content(s, %Message{status: "scheduled"} = m) do
    case decision(s, m) do
      {:ok, body} -> body
      {:skip, reason} -> t("Will skip · %{reason}", reason: display_reason(reason))
    end
  end

  def content(_s, m), do: m.body

  @impl true
  def run(s) do
    locked(s, fn ->
      {:ok, Enum.map(due(s), &dispatch(s, &1, false))}
    end)
  end

  def simulate_failure(s, id) do
    locked(s, fn ->
      with true <- Scope.enabled?() and Scope.manager?(s),
           %Message{purpose: "marketing"} = m <- Enum.find(due(s), &(&1.id == id)) do
        {:ok, dispatch(s, m, true)}
      else
        _ -> {:error, :forbidden}
      end
    end)
  end

  defp dispatch(s, m, fail?) do
    case decision(s, m) do
      {:ok, body} when fail? -> finish(s, m, "failed", "Simulated provider unavailable", body)
      {:ok, body} -> finish(s, m, "sent", "Simulated delivery only", body)
      {:skip, reason} -> finish(s, m, "skipped", reason)
    end
  end

  defp decision(s, m) do
    with c when not is_nil(c) <- CRM.contact(s, m.recipient_id),
         nil <- exclusion(s, c, m.purpose) do
      case m.source_type do
        "charge" -> Square.Rentals.delivery(s, m)
        "booking" -> Square.Viewings.delivery(s, m)
        "campaign" -> Campaigns.delivery(s, m, c)
      end
    else
      nil -> {:skip, "Contact unavailable"}
      reason -> {:skip, reason}
    end
  end

  defp finish(s, m, status, reason, body \\ nil) do
    updated =
      Repo.update!(
        Ecto.Changeset.change(m,
          status: status,
          reason: reason,
          processed_at: Clock.now(s),
          body: body || m.body
        )
      )

    log(s, updated)
    updated
  end

  @doc false
  def locked(s, fun), do: locked(s, fun, true)

  defp locked(s, fun, notify?) do
    nested = Repo.in_transaction?()

    result =
      Repo.transact(fn ->
        Repo.query!("SELECT pg_advisory_xact_lock($1)", [s.agency_id])
        fun.()
      end)

    if notify? and !nested and match?({:ok, _}, result), do: Activity.notify(s)
    result
  end
end
