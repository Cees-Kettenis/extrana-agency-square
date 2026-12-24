defmodule Square.Appointments.Feed do
  @moduledoc "A manual calendar download and an optional, time-only subscription per staff member."
  import Ecto.Query
  alias Square.{Activity, Appointments, Clock, Repo, Scope, Viewings}

  def invalidate(agency_id, actor_id) do
    Repo.delete_all(
      from f in "calendar_feeds", where: f.agency_id == ^agency_id and f.actor_id == ^actor_id
    )
  end

  def expires_at(s) do
    Repo.one(
      from f in "calendar_feeds",
        where:
          f.agency_id == ^s.agency_id and f.actor_id == ^s.actor_id and
            f.expires_at > ^Clock.now(s),
        select: type(f.expires_at, :utc_datetime)
    )
  end

  def set(s, mode) when mode in [:issue, :revoke] do
    result =
      Repo.transact(fn ->
        Repo.query!("SELECT pg_advisory_xact_lock($1)", [s.agency_id])

        if Scope.fetch(s.agency_id, s.actor_id) == s do
          invalidate(s.agency_id, s.actor_id)

          Activity.log(
            s,
            "staff",
            s.actor_id,
            if(mode == :issue, do: "Created calendar link", else: "Revoked calendar link")
          )

          if mode == :issue do
            token = Appointments.new_token()

            Repo.insert_all("calendar_feeds", [
              %{
                agency_id: s.agency_id,
                actor_id: s.actor_id,
                role: to_string(s.role),
                expires_at: DateTime.add(Clock.now(s), 90, :day),
                token_hash: Appointments.digest(token)
              }
            ])

            {:ok, token}
          else
            {:ok, nil}
          end
        else
          {:error, :forbidden}
        end
      end)

    if match?({:ok, _}, result), do: Activity.notify(s)
    result
  end

  def subscription(token) when is_binary(token) and byte_size(token) == 43 do
    agency = Application.fetch_env!(:square, :public_agency_id)
    now = Clock.now(%{agency_id: agency})

    feed =
      Repo.one(
        from f in "calendar_feeds",
          where:
            f.agency_id == ^agency and f.token_hash == ^Appointments.digest(token) and
              f.expires_at > ^now,
          select: {f.actor_id, f.role}
      )

    with {id, role} <- feed,
         %Scope{} = s <- Scope.fetch(agency, id),
         true <- to_string(s.role) == role do
      render(s, :private)
    else
      _ -> nil
    end
  end

  def subscription(_), do: nil

  def render(s, visibility) do
    now = Clock.now(s)
    first = Clock.utc(Date.add(Clock.today(s), -30), ~T[00:00:00])

    events =
      Viewings.between(s, first, DateTime.add(now, 365, :day))
      |> Enum.filter(&(&1.agent_id == s.actor_id))
      |> Enum.reject(&(visibility == :download and &1.status == "cancelled"))
      |> Enum.map(&event(s, &1, now, visibility))

    [
      "BEGIN:VCALENDAR",
      "PRODID:-//Agency Square//Viewings//EN",
      "VERSION:2.0",
      "CALSCALE:GREGORIAN",
      events,
      "END:VCALENDAR"
    ]
    |> List.flatten()
    |> Enum.map_join("", &fold(&1, 75))
  end

  defp event(s, b, now, visibility) do
    summary =
      if visibility == :private,
        do: "Viewing",
        else: "Viewing · " <> Viewings.details(s, b).property

    status =
      case b.status do
        "cancelled" -> "CANCELLED"
        state when state in ["proposed", "rescheduled"] -> "TENTATIVE"
        _ -> "CONFIRMED"
      end

    uid = Appointments.digest("#{s.agency_id}:#{b.id}") |> Base.url_encode64(padding: false)

    [
      "BEGIN:VEVENT",
      "UID:#{uid}@agency-square.invalid",
      "DTSTAMP:#{datetime(now)}",
      "DTSTART:#{datetime(b.starts_at)}",
      "DTEND:#{datetime(b.ends_at)}",
      "SEQUENCE:#{b.revision * 3 + if(status == "CANCELLED", do: 2, else: if(status == "CONFIRMED", do: 1, else: 0))}",
      "CLASS:PRIVATE",
      "STATUS:" <> status,
      "SUMMARY:" <> escape(summary),
      "END:VEVENT"
    ]
  end

  defp datetime(t), do: Calendar.strftime(t, "%Y%m%dT%H%M%SZ")

  defp escape(text) do
    text
    |> String.replace("\\", "\\\\")
    |> String.replace(~r/[\r\n]+/, " ")
    |> String.replace(";", "\\;")
    |> String.replace(",", "\\,")
  end

  # RFC 5545 lines are limited to 75 octets including the continuation space.
  defp fold(line, max) when byte_size(line) <= max, do: line <> "\r\n"

  defp fold(line, max) do
    chunk = binary_part(line, 0, max)

    if String.valid?(chunk) do
      chunk <> "\r\n " <> fold(binary_part(line, max, byte_size(line) - max), 74)
    else
      fold(line, max - 1)
    end
  end
end
