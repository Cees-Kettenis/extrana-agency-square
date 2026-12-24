defmodule Square.Viewings.Slots do
  @moduledoc false

  import Ecto.Query
  import Square.I18n, only: [t: 1]
  alias Square.{Clock, Inventory, Repo}
  alias Square.Viewings.Booking

  @open ~w(proposed confirmed rescheduled)
  def open?(b), do: b.status in @open

  # Called under the agency transaction lock. Read even other agents' bookings
  # for overlap checks, but only ever return free times to the requester.
  def check(s, b, space) do
    local = Clock.local(b.starts_at)
    day = NaiveDateTime.to_date(local)
    now = Clock.now(s)
    earliest = Clock.utc(day, Enum.max([b.available_from, space.access_start], Time))
    latest = Clock.utc(day, Enum.min([b.available_until, space.access_end], Time))
    duration = DateTime.diff(b.ends_at, b.starts_at)

    cond do
      Time.compare(b.available_from, b.available_until) != :lt ->
        {:error, t("Enter a customer availability window that ends after it starts.")}

      DateTime.diff(latest, earliest) < duration ->
        {:error,
         t(
           "No slot fits both access and availability. Widen the customer window or shorten the visit."
         )}

      true ->
        busy = busy_intervals(s, b, day)

        if DateTime.compare(b.starts_at, Enum.max([now, earliest], DateTime)) != :lt and
             DateTime.compare(b.ends_at, latest) != :gt and free?(busy, b.starts_at, b.ends_at) do
          :ok
        else
          {:error, {:conflict, alternatives(now, earliest, latest, b.starts_at, duration, busy)}}
        end
    end
  end

  @doc "Half-hour choices for a single public date. Check the choice again inside the write lock."
  def choices(s, agent_id, space, day, booking, duration, request_id) do
    candidate = %Booking{
      id: if(booking, do: booking.id),
      agent_id: agent_id,
      contact_id: if(booking, do: booking.contact_id, else: 0),
      space_id: space.id
    }

    busy = busy_intervals(s, candidate, day, {:guest, request_id || 0})
    earliest = Clock.utc(day, space.access_start)
    latest = Clock.utc(day, space.access_end)
    notice = DateTime.add(Clock.now(s), 1, :hour)

    Stream.iterate(earliest, &DateTime.add(&1, 30, :minute))
    |> Stream.take_while(&(DateTime.diff(latest, &1, :minute) >= duration))
    |> Enum.filter(fn dt ->
      not DateTime.before?(dt, notice) and
        (is_nil(booking) or booking.starts_at != dt) and
        free?(busy, dt, DateTime.add(dt, duration, :minute))
    end)
  end

  defp busy_intervals(s, b, day, audience \\ :staff) do
    ids = Inventory.conflicting_spaces(s, b.space_id)
    start = Clock.utc(day, ~T[00:00:00])
    finish = DateTime.add(start, 8, :day)
    exclude = b.id || 0

    Repo.all(
      from other in Booking,
        where: other.agency_id == ^s.agency_id and other.id != ^exclude and other.status in @open,
        where: other.starts_at < ^finish and other.ends_at > ^start,
        where:
          other.agent_id == ^b.agent_id or other.contact_id == ^b.contact_id or
            other.space_id in ^ids,
        select: {other.starts_at, other.ends_at}
    ) ++ Square.Tools.busy(s, b.agent_id, day) ++ pending(s, b, ids, start, finish, audience)
  end

  # A pending preference looks busy to other guests, just like a proposal.
  # This also prevents calendar changes revealing a possible contact match.
  # Staff can override an unconfirmed preference after checking with the guest.
  defp pending(_, _, _, _, _, :staff), do: []

  defp pending(s, b, ids, start, finish, {:guest, exclude}) do
    Repo.all(
      from r in Square.Appointments.Request,
        join: e in "enquiries",
        on: e.id == r.enquiry_id and e.agency_id == r.agency_id,
        where:
          r.agency_id == ^s.agency_id and r.id != ^exclude and is_nil(r.cancelled_at) and
            is_nil(r.booking_id),
        where:
          e.status not in ["won", "lost"] and (e.agent_id == ^b.agent_id or e.space_id in ^ids),
        where: r.starts_at >= ^start and r.starts_at < ^finish,
        select: r.starts_at
    )
    |> Enum.map(&{&1, DateTime.add(&1, 30, :minute)})
  end

  defp free?(busy, start, finish) do
    not Enum.any?(busy, fn {a, z} ->
      DateTime.compare(start, z) == :lt and DateTime.compare(finish, a) == :gt
    end)
  end

  defp alternatives(now, earliest, latest, requested, duration, busy) do
    start = Enum.max([now, requested], DateTime)

    0..7
    |> Stream.flat_map(fn offset ->
      open = DateTime.add(earliest, offset, :day)
      close = DateTime.add(latest, offset, :day)

      Stream.iterate(open, &DateTime.add(&1, 15, :minute))
      |> Stream.take_while(&(DateTime.diff(close, &1) >= duration))
      |> Stream.filter(
        &(DateTime.compare(&1, start) != :lt and free?(busy, &1, DateTime.add(&1, duration)))
      )
    end)
    |> Enum.take(3)
  end
end
