defmodule Square.Viewings do
  @moduledoc """
  Viewing appointments reserve times, never tenancy terms. An enquiry supplies
  the customer, property, space and responsible agent. All changes serialize
  against other stock and schedule changes in the same agency.
  """
  import Ecto.Query
  import Square.I18n, only: [t: 1, t_mark: 1, local_date: 2, ui_text: 1]
  alias Square.{Activity, Clock, Communications, CRM, Inventory, Repo, Scope}
  alias Square.Viewings.{Booking, Slots}

  @open ~w(proposed confirmed rescheduled)

  defp scoped(s) do
    q = from b in Booking, where: b.agency_id == ^s.agency_id, order_by: b.starts_at
    if Scope.manager?(s), do: q, else: where(q, [b], b.agent_id == ^s.actor_id)
  end

  def get(s, id) when is_integer(id), do: Repo.get(scoped(s), id)
  def get(_, _), do: nil
  def for_contact(s, id), do: Repo.all(where(scoped(s), [b], b.contact_id == ^id))
  def for_enquiry(s, id), do: Repo.all(where(scoped(s), [b], b.enquiry_id == ^id))
  def for_enquiries(s, ids), do: Repo.all(where(scoped(s), [b], b.enquiry_id in ^ids))
  def open?(booking), do: Slots.open?(booking)

  def choices(s) do
    enquiries =
      CRM.enquiries(s)
      |> Enum.reject(&(&1.status in ["won", "lost"] or &1.pending_review))
      |> Enum.filter(&published?(s, &1))

    bookings =
      for_enquiries(s, Enum.map(enquiries, & &1.id))
      |> Enum.filter(&open?/1)
      |> Enum.group_by(& &1.enquiry_id)

    enquiries
    |> Enum.map(fn e ->
      space = Inventory.space(s, e.space_id)
      booking = List.first(Map.get(bookings, e.id, []))
      %{id: e.id, customer: e.contact.name, property: title(space), booking: booking}
    end)
    |> Enum.sort_by(&(!is_nil(&1.booking)))
  end

  def prepare(s, enquiry_id) do
    with {:ok, e} <- eligible(s, enquiry_id),
         space when not is_nil(space) <- Inventory.space(s, e.space_id),
         contact when not is_nil(contact) <- CRM.contact(s, e.contact_id) do
      {:ok, %{enquiry: e, space: space, customer: contact.name, property: title(space)}}
    else
      nil -> {:error, :not_found}
      err -> err
    end
  end

  @doc "Suggest a time for the prefilled form. Nothing is held until book/2 checks under the agency lock."
  def suggestion(s, %{space: space, enquiry: e}) do
    tomorrow = Date.add(Clock.today(s), 1)
    window = Time.diff(space.access_end, space.access_start, :minute)
    duration = max(15, min(60, window))
    preferred = Enum.max([~T[10:00:00], space.access_start], Time)

    start =
      if Time.diff(space.access_end, preferred, :minute) >= duration,
        do: preferred,
        else: space.access_start

    at = Clock.utc(tomorrow, start)

    candidate = %Booking{
      agent_id: e.agent_id,
      space_id: e.space_id,
      contact_id: e.contact_id,
      starts_at: at,
      ends_at: DateTime.add(at, duration, :minute),
      available_from: space.access_start,
      available_until: space.access_end
    }

    case Slots.check(s, candidate, space) do
      :ok -> {at, duration}
      {:error, {:conflict, [first | _]}} -> {first, duration}
      _ -> {nil, duration}
    end
  end

  defp eligible(s, id) do
    case CRM.enquiry(s, id) do
      nil ->
        {:error, :not_found}

      %{pending_review: true} ->
        {:error, t("Review contact match in the enquiry before booking.")}

      %{status: status} when status in ~w(won lost) ->
        {:error, t("This enquiry is closed.")}

      e ->
        if published?(s, e),
          do: {:ok, e},
          else: {:error, t("This listing has been withdrawn. Offer another property.")}
    end
  end

  defp published?(s, e) do
    case Inventory.public_listing(s.agency_id, e.listing_id) do
      %{space_id: id} -> id == e.space_id
      _ -> false
    end
  end

  def week(s, monday) do
    first = Clock.utc(monday, ~T[00:00:00])
    last = DateTime.add(first, 7, :day)

    between(s, first, last)
    |> Enum.map(&details(s, &1))
    |> Enum.group_by(&local_day(&1.booking.starts_at))
  end

  def between(s, first, last) do
    scoped(s)
    |> where([b], b.starts_at >= ^first and b.starts_at < ^last)
    |> Repo.all()
  end

  def next_day(s) do
    now = Clock.now(s)

    case Repo.one(
           from b in scoped(s),
             where: b.status in @open and b.ends_at > ^now,
             select: b.starts_at,
             limit: 1
         ) do
      nil -> Clock.today(s)
      dt -> local_day(dt)
    end
  end

  def details(s, b) do
    space = Inventory.space(s, b.space_id)
    contact = CRM.contact(s, b.contact_id)
    %{booking: b, customer: contact.name, property: title(space), space: space}
  end

  defp title(%{space_type: "whole"} = space), do: space.property_name
  defp title(space), do: "#{space.property_name} · #{space.name}"

  def outcomes(s, filters) do
    first = Clock.utc(filters.date, ~T[00:00:00])
    last = DateTime.add(first, 1, :day)

    query =
      from b in scoped(s),
        join: event in "activities",
        on:
          event.agency_id == b.agency_id and event.record_type == "booking" and
            event.record_id == b.id,
        where:
          b.status in ["completed", "no_show"] and event.action in ["Completed", "No-show"] and
            event.at >= ^first and event.at < ^last

    for b <- Repo.all(query),
        is_nil(filters.agent_id) or filters.agent_id == b.agent_id,
        is_nil(filters.property_id) or filters.property_id == b.property_id do
      details(s, b)
    end
  end

  def display_stamp(dt), do: local_date(Clock.local(dt), "%d %b %Y, %H:%M")

  def today(s, filters) do
    min_time = Clock.utc(filters.date, ~T[00:00:00])
    now = Clock.now(s)
    min_time = if filters.date == Clock.today(s), do: now, else: min_time
    q = from b in scoped(s), where: b.ends_at > ^min_time and b.status in @open
    q = if filters.agent_id, do: where(q, [b], b.agent_id == ^filters.agent_id), else: q
    q = if filters.property_id, do: where(q, [b], b.property_id == ^filters.property_id), else: q

    for b <- Repo.all(q) do
      item = details(s, b)

      action =
        cond do
          b.status != "confirmed" -> t("Confirm viewing")
          DateTime.compare(b.starts_at, now) != :gt -> t("Record outcome")
          true -> t("View appointment")
        end

      %{
        kind: :viewing,
        id: b.id,
        agent_id: b.agent_id,
        property_id: b.property_id,
        title: item.property,
        detail: "#{item.customer} · #{ui_text(status(b.status))} · #{b.meeting_location}",
        due: b.starts_at,
        path: "/calendar/#{b.id}",
        action: action,
        amount: nil
      }
    end
  end

  def search(s, text) do
    query = String.downcase(text)

    for b <- Repo.all(scoped(s)),
        i = details(s, b),
        String.contains?(
          String.downcase("#{i.property} #{i.customer} #{b.meeting_location}"),
          query
        ) do
      %{
        title: "#{i.customer} · #{i.property}",
        detail: "#{ui_text(status(b.status))} · #{display_stamp(b.starts_at)}",
        path: "/calendar/#{b.id}"
      }
    end
  end

  def book(s, %{enquiry_id: id} = attrs) do
    write(s, fn ->
      with {:ok, %{enquiry: e, space: space}} <- prepare(s, id),
           :ok <- check_preference(s, id, attrs) do
        b = %Booking{
          agency_id: s.agency_id,
          enquiry_id: e.id,
          contact_id: e.contact_id,
          agent_id: e.agent_id,
          space_id: e.space_id,
          property_id: e.property_id
        }

        save_time(s, b, attrs, space)
      end
    end)
  end

  def book(_, _), do: {:error, :invalid}

  defp check_preference(s, id, %{requested: %DateTime{} = requested}) do
    if Square.Appointments.requested_time(s, id) == requested,
      do: :ok,
      else: {:error, :changed_request}
  end

  defp check_preference(_, _, _), do: :ok

  def reschedule(s, id, attrs) do
    change(s, id, @open, attrs[:revision], fn b ->
      with {:ok, %{space: space}} <- prepare(s, b.enquiry_id) do
        save_time(s, b, attrs, space)
      end
    end)
  end

  defp save_time(s, b, attrs, space) do
    with {:ok, updated} <- Booking.timing(b, attrs),
         updated = %{
           updated
           | ends_at: DateTime.add(updated.starts_at, updated.duration, :minute)
         },
         :ok <- Slots.check(s, updated, space) do
      if b.id do
        next = %{updated | status: "rescheduled", revision: b.revision + 1, confirmed_at: nil}

        persist(
          s,
          b,
          Map.take(next, [
            :starts_at,
            :ends_at,
            :available_from,
            :available_until,
            :meeting_location,
            :private_notes,
            :status,
            :revision,
            :confirmed_at
          ])
        )
      else
        with {:ok, saved} <- Repo.insert(updated) do
          Square.Appointments.attach(s, saved)
          record(s, saved)
        end
      end
    end
  end

  def confirm(s, id, revision \\ nil) do
    change(s, id, ~w(proposed rescheduled), revision, fn b ->
      with {:ok, %{space: space}} <- prepare(s, b.enquiry_id),
           :ok <- Slots.check(s, b, space) do
        persist(s, b, %{status: "confirmed", confirmed_at: Clock.now(s)})
      end
    end)
  end

  def cancel(s, id, revision \\ nil) do
    change(s, id, @open, revision, fn b -> persist(s, b, %{status: "cancelled"}) end)
  end

  def complete(s, id, feedback, follow_up \\ nil, revision \\ nil) do
    outcome(s, id, "completed", feedback, follow_up, revision)
  end

  def no_show(s, id, feedback, follow_up, revision \\ nil) do
    outcome(s, id, "no_show", feedback, follow_up, revision)
  end

  defp outcome(s, id, result, feedback, follow_up, revision) do
    change(s, id, ["confirmed"], revision, fn b ->
      cond do
        not is_binary(feedback) or String.trim(feedback) == "" or String.length(feedback) > 1500 ->
          {:error, t("Enter feedback of up to 1,500 characters.")}

        result == "no_show" and is_nil(follow_up) ->
          {:error, t("Choose a date to contact the customer about another slot.")}

        not is_nil(follow_up) and
            (not is_struct(follow_up, Date) or Date.before?(follow_up, Clock.today(s))) ->
          {:error, t("Choose a follow-up for today or later.")}

        true ->
          persist(s, b, %{status: result, feedback: String.trim(feedback), follow_up: follow_up})
      end
    end)
  end

  defp write(s, fun) do
    nested = Repo.in_transaction?()

    result =
      Repo.transact(fn ->
        Repo.query!("SELECT pg_advisory_xact_lock($1)", [s.agency_id])
        fun.()
      end)

    if not nested and match?({:ok, _}, result), do: Activity.notify(s)
    result
  end

  defp change(s, id, statuses, revision, fun) do
    write(s, fn ->
      case get(s, id) do
        nil ->
          {:error, :not_found}

        b ->
          if b.status in statuses and (is_nil(revision) or revision == b.revision),
            do: fun.(b),
            else: {:error, t("This appointment has changed. Check the latest details first.")}
      end
    end)
  end

  defp cancellation_reason("rescheduled"), do: t_mark("Viewing rescheduled")
  defp cancellation_reason("completed"), do: t_mark("Viewing completed")
  defp cancellation_reason("no_show"), do: t_mark("Viewing no-show")
  defp cancellation_reason("confirmed"), do: t_mark("Viewing confirmed")
  defp cancellation_reason("cancelled"), do: t_mark("Viewing cancelled")

  defp persist(s, b, changes) do
    with {:ok, updated} <- Repo.update(Ecto.Changeset.change(b, changes)),
         :ok <-
           Communications.cancel(
             s,
             "booking",
             b.id,
             cancellation_reason(updated.status)
           ),
         :ok <- schedule(s, updated) do
      record(s, updated)
    end
  end

  defp record(s, b) do
    with {:ok, _} <- CRM.viewing_update(s, b.enquiry_id, b.status, b.feedback, b.follow_up) do
      Activity.log(
        s,
        "booking",
        b.id,
        status(b.status),
        "#{stamp(b.starts_at)} · #{b.meeting_location}"
      )

      {:ok, b}
    end
  end

  @doc "Internal CRM callback when an enquiry closes or stock becomes unavailable."
  def close_enquiry(s, id) do
    true = Repo.in_transaction?()

    bookings =
      from b in Booking,
        where: b.agency_id == ^s.agency_id and b.enquiry_id == ^id and b.status in @open

    for b <- Repo.all(bookings) do
      Repo.update!(Ecto.Changeset.change(b, status: "cancelled"))
      :ok = Communications.cancel_booking(s, b.id, t_mark("Enquiry closed or listing withdrawn"))
      Activity.log(s, "booking", b.id, "Cancelled", t_mark("Enquiry closed or listing withdrawn"))
    end

    :ok
  end

  @doc "Called by CRM inside its locked reassignment transaction."
  def reassign(s, enquiry_id, agent_id) do
    if Scope.manager?(s) and Scope.agent?(s, agent_id) and Repo.in_transaction?() do
      for_enquiry(s, enquiry_id)
      |> Enum.filter(&(&1.status in @open and &1.agent_id != agent_id))
      |> Enum.reduce_while(:ok, fn b, _ ->
        overlapping =
          from other in Booking,
            where:
              other.agency_id == ^s.agency_id and other.status in @open and
                other.agent_id == ^agent_id,
            where: other.starts_at < ^b.ends_at and other.ends_at > ^b.starts_at

        if Repo.exists?(overlapping) or Square.Tools.absent?(s, agent_id, local_day(b.starts_at)) do
          {:halt,
           {:error, t("The receiving agent has a conflict. Reschedule the viewing first.")}}
        else
          with {:ok, next} <-
                 Repo.update(
                   Ecto.Changeset.change(b, agent_id: agent_id, revision: b.revision + 1)
                 ),
               :ok <- Communications.cancel(s, "booking", b.id, t_mark("Agent changed")),
               :ok <- schedule(s, next) do
            Activity.log(s, "booking", b.id, "Reassigned", "Agent #{agent_id}")
            {:cont, :ok}
          else
            error -> {:halt, error}
          end
        end
      end)
    else
      {:error, :forbidden}
    end
  end

  defp schedule(s, %{status: "confirmed"} = b) do
    now = Clock.now(s)
    reminder = DateTime.add(b.starts_at, -2, :hour)

    with {:ok, _} <- queue(s, b, "confirmation", now),
         {:ok, _} <-
           if(DateTime.after?(reminder, now),
             do: queue(s, b, "reminder", reminder),
             else: {:ok, nil}
           ) do
      :ok
    end
  end

  defp schedule(_, _), do: :ok

  defp queue(s, b, kind, due) do
    Communications.schedule(s, %{
      source_type: "booking",
      source_id: b.id,
      recipient_id: b.contact_id,
      purpose: "viewing",
      channel: "whatsapp",
      due_at: due,
      key: key(b, kind),
      agent_id: b.agent_id
    })
  end

  defp key(b, kind), do: "booking:#{b.id}:#{b.revision}:#{kind}"

  def delivery(s, m) do
    b = get(s, m.source_id)
    now = Clock.now(s)

    cond do
      is_nil(b) or b.status != "confirmed" or b.agent_id != m.agent_id or
          b.contact_id != m.recipient_id ->
        {:skip, t_mark("Appointment is no longer confirmed for this recipient")}

      not match?({:ok, _}, eligible(s, b.enquiry_id)) ->
        {:skip, t_mark("Listing or enquiry is no longer available")}

      not DateTime.after?(b.starts_at, now) ->
        {:skip, t_mark("Viewing has already started")}

      Slots.check(s, b, Inventory.space(s, b.space_id)) != :ok ->
        {:skip, t_mark("Property access has changed since the viewing was confirmed")}

      m.key not in [key(b, "reminder"), key(b, "confirmation")] ->
        {:skip, t_mark("Appointment has changed")}

      m.key == key(b, "confirmation") and DateTime.diff(b.starts_at, b.confirmed_at) > 7200 and
          DateTime.diff(b.starts_at, now) <= 7200 ->
        {:skip, t_mark("Replaced by the viewing reminder")}

      true ->
        lead = if m.key == key(b, "reminder"), do: "Viewing reminder", else: "Viewing confirmed"
        i = details(s, b)

        {:ok,
         "#{lead} for #{i.customer}. #{i.property} on #{stamp(b.starts_at)} MYT. Meet at #{b.meeting_location}."}
    end
  end

  def local_day(dt), do: Clock.local(dt) |> NaiveDateTime.to_date()
  def stamp(dt), do: Calendar.strftime(Clock.local(dt), "%d %b %Y, %H:%M")
  # Keep these in English in event records and generated communication.
  def status("no_show"), do: t_mark("No-show")
  def status("proposed"), do: t_mark("Proposed")
  def status("confirmed"), do: t_mark("Confirmed")
  def status("cancelled"), do: t_mark("Cancelled")
  def status("rescheduled"), do: t_mark("Rescheduled")
  def status("completed"), do: t_mark("Completed")
  def status(s), do: String.capitalize(s)

  def seed!(s) do
    booking =
      Repo.insert!(%Booking{
        id: 801,
        agency_id: s.agency_id,
        agent_id: 3,
        contact_id: 106,
        enquiry_id: 502,
        property_id: 203,
        space_id: 305,
        starts_at: Clock.utc(~D[2027-05-05], ~T[14:00:00]),
        ends_at: Clock.utc(~D[2027-05-05], ~T[15:00:00]),
        available_from: ~T[13:00:00],
        available_until: ~T[16:00:00],
        meeting_location: "Front gate",
        status: "confirmed",
        confirmed_at: Clock.now(s)
      })

    {:ok, _} = record(s, booking)
    {:ok, _} = queue(s, booking, "reminder", DateTime.add(booking.starts_at, -2, :hour))
    booking
  end
end
