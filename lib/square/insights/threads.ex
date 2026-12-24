defmodule Square.Insights.Threads do
  @moduledoc """
  Team notes stay with the record. A mention cannot give a colleague access.
  Every read and write re-resolves the record against its current assignment.
  """
  import Ecto.Query
  import Square.I18n, only: [t: 1]

  alias Square.{
    Activity,
    Clock,
    CRM,
    Dashboard,
    Inventory,
    Passport,
    Rentals,
    Repo,
    Scope,
    Viewings
  }

  alias Square.Insights.Note

  def path(type, id), do: "/inbox?record=#{type}&id=#{id}"

  defp record(s, "enquiry", id) do
    case CRM.enquiry(s, id) do
      %{pending_review: false} = e ->
        {e.contact.name <> " · " <> e.listing_title, "/enquiries/#{id}", e.agent_id,
         e.property_id}

      _ ->
        nil
    end
  end

  defp record(s, "contact", id) do
    with %{agent_id: agent, pending_review: false} = c <- CRM.assigned_contact(s, id),
         true <- Scope.allowed?(s, agent) do
      {c.name, "/contacts/#{id}", agent, nil}
    else
      _ -> nil
    end
  end

  defp record(s, "booking", id) do
    if b = Viewings.get(s, id) do
      details = Viewings.details(s, b)

      {details.customer <> " · " <> details.property, "/calendar/#{id}", b.agent_id,
       b.property_id}
    end
  end

  defp record(s, "tenancy", id) do
    if t = Rentals.get(s, id) do
      space = Inventory.space(s, t.space_id)

      {space.property_name <>
         " · " <> if(space.space_type == "whole", do: t("Whole property"), else: space.name),
       "/rentals/#{id}", t.agent_id, t.property_id}
    end
  end

  defp record(s, "listing", id) do
    if l = Inventory.get(s, id) do
      {l.title, "/listings/#{id}", l.agent_id, l.space.property_id}
    end
  end

  defp record(s, "property", id) do
    if p = Passport.assigned_property(s, id) do
      {p.name, "/properties/#{id}", p.agent_id, id}
    end
  end

  defp record(_, _, _), do: nil

  defp subject(s, type, id) do
    if data = id && record(s, type, id) do
      {title, link, agent_id, property_id} = data

      %{
        type: type,
        id: id,
        title: title,
        link: link,
        path: path(type, id),
        agent_id: agent_id,
        property_id: property_id
      }
    end
  end

  defp colleagues(s, record) do
    for member <- Scope.agents(s),
        member.id != s.actor_id,
        member.role == "manager" or member.id == record.agent_id,
        do: {member.name, member.id}
  end

  defp notes(s), do: from(n in Note, where: n.agency_id == ^s.agency_id, order_by: [desc: n.id])

  def load(s, type, raw_id) do
    id = Dashboard.id(raw_id)

    if info = subject(s, type, id) do
      messages =
        Repo.all(from n in notes(s), where: n.record_type == ^type and n.record_id == ^id)

      %{subject: info, notes: messages, colleagues: colleagues(s, info), names: Scope.names(s)}
    end
  end

  def recent(s) do
    latest =
      from n in Note,
        where: n.agency_id == ^s.agency_id,
        group_by: [n.record_type, n.record_id],
        select: max(n.id)

    for note <- Repo.all(from n in notes(s), where: n.id in subquery(latest)),
        info = subject(s, note.record_type, note.record_id),
        do: %{id: note.id, subject: info, note: note}
  end

  defp unread(s) do
    today = Clock.today(s)

    from n in Note,
      left_join: c in "inbox_choices",
      on:
        c.agency_id == n.agency_id and c.actor_id == n.mention_id and
          c.key == fragment("'mention-' || ?::text", n.id),
      where:
        n.agency_id == ^s.agency_id and n.mention_id == ^s.actor_id and
          (is_nil(c.state) or c.state == "pinned" or
             (c.state == "snoozed" and c.until <= ^today))
  end

  def unread_count(s) do
    query =
      from n in unread(s),
        group_by: [n.record_type, n.record_id],
        select: {n.record_type, n.record_id, count(n.id)}

    Enum.sum_by(Repo.all(query), fn {type, id, count} ->
      if record(s, type, id), do: count, else: 0
    end)
  end

  def mention?(s, raw_id) do
    with id when not is_nil(id) <- Dashboard.id(raw_id),
         true <- to_string(id) == raw_id,
         %Note{} = n <- Repo.get_by(Note, agency_id: s.agency_id, id: id, mention_id: s.actor_id) do
      record(s, n.record_type, n.record_id) != nil
    else
      _ -> false
    end
  end

  def mentions(s, tab) do
    query =
      if tab == "active",
        do: order_by(unread(s), [n], desc: n.id),
        else: from(n in notes(s), where: n.mention_id == ^s.actor_id)

    for note <- Repo.all(query),
        info = subject(s, note.record_type, note.record_id),
        do: {note, info}
  end

  def post(s, type, raw_id, params, request_id) do
    id = Dashboard.id(raw_id)

    with %{id: ^id} = info <- subject(s, type, id),
         {:ok, body} <- valid_body(params["body"]),
         {:ok, mention} <- valid_recipient(s, info, params["mention_id"]),
         {:ok, uuid} <- Ecto.UUID.cast(request_id) do
      note = %Note{
        agency_id: s.agency_id,
        author_id: s.actor_id,
        mention_id: mention,
        record_type: type,
        record_id: id,
        request_id: uuid,
        body: body,
        at: Clock.now(s)
      }

      case Repo.insert(note,
             on_conflict: :nothing,
             conflict_target: [:agency_id, :author_id, :request_id]
           ) do
        {:ok, %{id: nil}} ->
          {:error, t("This note has already been posted.")}

        {:ok, saved} ->
          # The note text is private to its scoped thread, including after a handover.
          reference = if type == "enquiry", do: "##{saved.id}", else: ""
          Activity.log(s, type, id, "Added a team note", reference)
          {:ok, saved}

        error ->
          error
      end
    else
      {:error, _} = error -> error
      _ -> {:error, :unavailable}
    end
  end

  defp valid_body(text) when is_binary(text) do
    body = String.trim(text)

    # PostgreSQL char_length counts code points, even within one grapheme.
    if byte_size(body) in 1..6000 and not String.contains?(body, <<0>>) and
         length(String.to_charlist(body)) <= 1500,
       do: {:ok, body},
       else: {:error, t("Write a note of up to 1,500 characters.")}
  end

  defp valid_body(_), do: {:error, t("Enter a note.")}

  defp valid_recipient(_, _, value) when value in [nil, ""], do: {:ok, nil}

  defp valid_recipient(s, info, value) do
    id = Dashboard.id(value)

    if Enum.any?(colleagues(s, info), &(elem(&1, 1) == id)),
      do: {:ok, id},
      else: {:error, t("Choose someone with access to this record.")}
  end
end
