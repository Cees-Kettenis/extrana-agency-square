defmodule Square.Appointments do
  @moduledoc """
  A guest may ask for a viewing on a currently public listing. The receipt link
  grants access to this request only. An unverified contact match records a
  preference until staff review it, without revealing a prior customer record.
  """

  import Ecto.Query, only: [from: 2]
  alias Square.{Activity, Clock, CRM, Inventory, Repo, Scope, Tools, Viewings}
  alias Square.Appointments.Request
  alias Square.Viewings.Slots

  @unavailable {:error, :unavailable}

  def new_token, do: Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
  def digest(token), do: :crypto.hash(:sha256, token)
  defp agency, do: Application.fetch_env!(:square, :public_agency_id)
  def today, do: Clock.today(%{agency_id: agency()})

  defp published(id) do
    with listing when not is_nil(listing) <- Inventory.public_listing(agency(), id),
         actor = Tools.cover(%{agency_id: agency()}, listing.agent_id),
         scope when not is_nil(scope) <- Scope.fetch(agency(), actor) do
      {:ok,
       %{
         scope: scope,
         home: Inventory.public_fields(listing),
         space: Inventory.space(scope, listing.space_id),
         booking: nil
       }}
    else
      _ -> @unavailable
    end
  end

  defp lookup(token) when is_binary(token) and byte_size(token) == 43 do
    request = Repo.get_by(Request, agency_id: agency(), token_hash: digest(token))

    with %Request{} = r <- request,
         true <- DateTime.after?(r.expires_at, Clock.now(r)),
         agent when is_integer(agent) <-
           Repo.one(
             from e in "enquiries",
               where: e.agency_id == ^r.agency_id and e.id == ^r.enquiry_id,
               select: e.agent_id
           ),
         %Scope{} = scope <- Scope.fetch(r.agency_id, agent),
         e when not is_nil(e) <- CRM.enquiry(scope, r.enquiry_id),
         true <- e.status not in ~w(won lost),
         listing when not is_nil(listing) <- Inventory.public_listing(r.agency_id, e.listing_id),
         true <- listing.space_id == e.space_id,
         b = Viewings.get(scope, r.booking_id),
         true <- is_nil(r.booking_id) or (not is_nil(b) and b.enquiry_id == e.id) do
      starts_at = if b, do: b.starts_at, else: r.starts_at

      state =
        cond do
          r.cancelled_at || (b && b.status == "cancelled") ->
            :cancelled

          !DateTime.after?(starts_at, Clock.now(scope)) or (not is_nil(b) and !Viewings.open?(b)) ->
            :ended

          b && b.status == "confirmed" ->
            :confirmed

          true ->
            :requested
        end

      {:ok,
       %{
         scope: scope,
         home: Inventory.public_fields(listing),
         space: Inventory.space(scope, e.space_id),
         booking: b,
         request: r,
         state: state,
         starts_at: starts_at
       }}
    else
      _ -> @unavailable
    end
  end

  defp lookup(_), do: @unavailable

  defp duration(%{booking: nil}), do: 30
  defp duration(%{booking: b}), do: DateTime.diff(b.ends_at, b.starts_at, :minute)

  defp free_times(ctx, day) do
    if Date.diff(day, Clock.today(ctx.scope)) in 0..30 do
      request_id = if Map.has_key?(ctx, :request), do: ctx.request.id

      Slots.choices(
        ctx.scope,
        ctx.scope.actor_id,
        ctx.space,
        day,
        ctx.booking,
        duration(ctx),
        request_id
      )
      |> Enum.reject(&(&1 == Map.get(ctx, :starts_at)))
    else
      []
    end
  end

  def options(source, day) do
    with {:ok, ctx} <- resolve(source) do
      editable = Map.get(ctx, :state, :new) in [:new, :confirmed, :requested]
      options = if editable, do: free_times(ctx, day), else: []

      {:ok,
       %{
         home: ctx.home,
         choices: options,
         duration: duration(ctx),
         current: Map.get(ctx, :starts_at),
         state: Map.get(ctx, :state, :new),
         version: version(ctx)
       }}
    end
  end

  defp resolve({:listing, id}), do: published(id)
  defp resolve({:receipt, id, key, visitor}), do: receipt_context(id, key, visitor)
  defp resolve({:request, token}), do: lookup(token)

  defp version(%{booking: %{revision: revision, status: status}}), do: {revision, status}
  defp version(%{request: r}), do: r.starts_at
  defp version(_), do: nil

  # A guest may add a viewing to the enquiry they just created. This short-lived
  # capability is bound to their browser and never returns contact details.
  def receipt(visitor, e) do
    Phoenix.Token.encrypt(
      SquareWeb.Endpoint,
      "viewing-after-enquiry",
      {visitor, e.id, e.contact_id, e.listing_id}
    )
  end

  defp receipt_context(id, key, visitor) do
    with true <- is_binary(key) and byte_size(key) < 1024,
         {:ok, {^visitor, eid, cid, lid}} <-
           Phoenix.Token.decrypt(SquareWeb.Endpoint, "viewing-after-enquiry", key, max_age: 1800),
         true <- visitor.agency_id == agency() and Square.Dashboard.id(id) == lid,
         {:ok, ctx} <- published(lid),
         %{contact_id: ^cid, listing_id: ^lid, status: "new", source: "Website"} = e <-
           CRM.enquiry(ctx.scope, eid),
         true <- e.agent_id == ctx.scope.actor_id and e.space_id == ctx.space.id,
         [] <- Viewings.for_enquiry(ctx.scope, eid),
         false <-
           Repo.exists?(
             from r in Request, where: r.agency_id == ^e.agency_id and r.enquiry_id == ^eid
           ) do
      {:ok, Map.put(ctx, :enquiry, e)}
    else
      _ -> @unavailable
    end
  end

  def request(id, at, params, token) when is_map(params) do
    reserve({:listing, id}, at, token, fn _ ->
      CRM.intake(agency(), id, Map.take(params, ~w(name email phone message)))
    end)
  end

  def add_to_enquiry({:receipt, _, _, _} = source, at, token) do
    reserve(source, at, token, fn ctx -> {:ok, ctx.enquiry} end)
  end

  defp reserve(source, at, token, load_enquiry)
       when is_binary(token) and byte_size(token) == 43 do
    locked(fn ->
      with false <- Repo.exists?(from r in Request, where: r.token_hash == ^digest(token)),
           {:ok, ctx} <- resolve(source),
           :ok <- available(ctx, at),
           {:ok, e} <- load_enquiry.(ctx),
           {:ok, booking} <- propose(ctx, e, at) do
        request = %Request{
          agency_id: agency(),
          enquiry_id: e.id,
          starts_at: at,
          booking_id: booking && booking.id,
          token_hash: digest(token),
          expires_at: DateTime.add(Clock.now(ctx.scope), 60, :day)
        }

        with {:ok, _} <- Repo.insert(request) do
          Activity.log(
            ctx.scope,
            "enquiry",
            e.id,
            "Guest requested a viewing",
            Viewings.stamp(at)
          )

          {:ok, token}
        end
      else
        true -> {:error, :taken}
        other -> other
      end
    end)
  end

  defp available(ctx, %DateTime{} = at) do
    if at in free_times(ctx, Viewings.local_day(at)), do: :ok, else: {:error, :taken}
  end

  defp available(_, _), do: {:error, :taken}

  defp timing(ctx, at) do
    %{
      starts_at: at,
      duration: duration(ctx),
      available_from: Clock.local(at) |> NaiveDateTime.to_time(),
      available_until:
        DateTime.add(at, duration(ctx), :minute) |> Clock.local() |> NaiveDateTime.to_time(),
      meeting_location: if(ctx.booking, do: ctx.booking.meeting_location, else: "Main entrance")
    }
  end

  defp propose(_, %{pending_review: true}, _), do: {:ok, nil}

  defp propose(ctx, e, at),
    do: Viewings.book(ctx.scope, Map.put(timing(ctx, at), :enquiry_id, e.id))

  # Staff accepting a preference after duplicate review attach only the first
  # booking. A later, separate appointment never inherits the old public link.
  def attach(s, b) do
    now = Clock.now(s)

    Repo.update_all(
      from(r in Request,
        where:
          r.agency_id == ^s.agency_id and r.enquiry_id == ^b.enquiry_id and is_nil(r.booking_id) and
            is_nil(r.cancelled_at) and r.starts_at > ^now and r.expires_at > ^now
      ),
      set: [booking_id: b.id]
    )

    :ok
  end

  def requested_time(s, enquiry_id) do
    with %{id: id} <- CRM.enquiry(s, enquiry_id),
         %Request{booking_id: nil, cancelled_at: nil} = request <-
           Repo.get_by(Request, agency_id: s.agency_id, enquiry_id: id),
         true <- DateTime.after?(request.starts_at, Clock.now(s)) do
      request.starts_at
    else
      _ -> nil
    end
  end

  def change(token, previous, action) do
    locked(fn ->
      with {:ok, ctx} <- lookup(token),
           true <- ctx.state in [:requested, :confirmed] and version(ctx) == previous do
        update(ctx, action)
      else
        false -> {:error, :changed}
        other -> other
      end
    end)
  end

  defp update(ctx, :cancel) do
    b = ctx.booking

    with {:ok, _} <- if(b, do: Viewings.cancel(ctx.scope, b.id, b.revision), else: {:ok, nil}),
         {:ok, _} <-
           Repo.update(Ecto.Changeset.change(ctx.request, cancelled_at: Clock.now(ctx.scope))) do
      Activity.log(
        ctx.scope,
        "enquiry",
        ctx.request.enquiry_id,
        "Guest cancelled viewing request",
        Viewings.stamp(ctx.starts_at)
      )

      {:ok, :cancelled}
    end
  end

  defp update(ctx, {:move, at}) do
    with :ok <- available(ctx, at),
         {:ok, _} <- move_booking(ctx, at),
         {:ok, _} <- Repo.update(Ecto.Changeset.change(ctx.request, starts_at: at)) do
      Activity.log(
        ctx.scope,
        "enquiry",
        ctx.request.enquiry_id,
        "Guest requested a new time",
        Viewings.stamp(at)
      )

      {:ok, :requested}
    end
  end

  defp move_booking(%{booking: nil}, _), do: {:ok, nil}

  defp move_booking(ctx, at) do
    Viewings.reschedule(
      ctx.scope,
      ctx.booking.id,
      Map.put(timing(ctx, at), :revision, ctx.booking.revision)
    )
  end

  defp locked(fun) do
    result =
      Repo.transact(fn ->
        Repo.query!("SELECT pg_advisory_xact_lock($1)", [agency()])
        fun.()
      end)

    if match?({:ok, _}, result), do: Activity.notify(%{agency_id: agency()})
    result
  end
end
