defmodule SquareWeb.CalendarLive do
  use SquareWeb, :live_view
  alias Square.{Activity, Appointments, Clock, Communications, Scope, Viewings}
  alias Square.Appointments.Feed

  @impl true
  def handle_params(params, _, socket) do
    socket =
      assign(socket,
        params: params,
        page_title: t("Viewings"),
        feed_link: nil,
        requested: nil,
        mode: socket.assigns.live_action,
        error: nil,
        alternatives: [],
        booking: nil,
        form: nil,
        outcome_form: to_form(%{"status" => "completed"}, as: :outcome)
      )

    {:noreply, refresh(socket)}
  end

  def refresh(socket) do
    s = socket.assigns.current_scope
    agents = Scope.names(s)
    socket = assign(socket, today: Clock.today(s), agents: agents)
    params = socket.assigns.params

    case socket.assigns.live_action do
      :index ->
        date = valid_date(params["week"]) || socket.assigns.today
        monday = Date.add(date, 1 - Date.day_of_week(date))

        assign(socket,
          feed_expiry: Feed.expires_at(s),
          monday: monday,
          days: Enum.map(0..6, &Date.add(monday, &1)),
          week: Viewings.week(s, monday)
        )

      :new ->
        if Map.has_key?(params, "enquiry_id") do
          with id when not is_nil(id) <- id(params["enquiry_id"]),
               {:ok, i} <- Viewings.prepare(s, id) do
            requested = Appointments.requested_time(s, id)
            stale = socket.assigns.form && socket.assigns.requested != requested

            socket =
              assign(socket,
                info: i,
                enquiry_id: id,
                agent_id: i.enquiry.agent_id,
                requested: requested
              )

            if stale do
              changed_request(socket)
            else
              assign(socket, :form, socket.assigns.form || booking_form(socket, i, nil))
            end
          else
            {:error, reason} -> unavailable(socket, reason)
            _ -> unavailable(socket, :not_found)
          end
        else
          assign(socket, mode: :choose, choices: Viewings.choices(s))
        end

      :show ->
        with id when not is_nil(id) <- id(params["id"]),
             b when not is_nil(b) <- Viewings.get(s, id) do
          old = socket.assigns.booking
          info = Viewings.details(s, b)

          notices =
            Communications.for_contact(s, b.contact_id)
            |> Enum.filter(&(&1.source_type == "booking" and &1.source_id == b.id))

          socket =
            assign(socket,
              booking: b,
              info: info,
              agent_id: b.agent_id,
              enquiry_id: b.enquiry_id,
              notices: notices,
              history: Activity.list(s, "booking", b.id)
            )

          if old && (old.revision != b.revision || old.status != b.status),
            do: assign(socket, mode: :show, alternatives: [], error: nil),
            else: socket
        else
          _ -> unavailable(socket, :not_found)
        end
    end
  end

  defp unavailable(socket, reason),
    do: socket |> put_flash(:error, message(reason)) |> push_navigate(to: "/calendar")

  defp booking_form(socket, %{space: space} = info, b) do
    {starts_at, duration} =
      cond do
        b -> {b.starts_at, DateTime.diff(b.ends_at, b.starts_at, :minute)}
        socket.assigns.requested -> {socket.assigns.requested, 30}
        true -> Viewings.suggestion(socket.assigns.current_scope, info)
      end

    {available_from, available_until} =
      cond do
        b ->
          {b.available_from, b.available_until}

        socket.assigns.requested ->
          {Clock.local(starts_at), Clock.local(DateTime.add(starts_at, duration, :minute))}

        true ->
          {space.access_start, space.access_end}
      end

    to_form(
      %{
        "date" => if(starts_at, do: Date.to_iso8601(Viewings.local_day(starts_at))),
        "time" => if(starts_at, do: time(Clock.local(starts_at))),
        "duration" => to_string(duration),
        "available_from" => time(available_from),
        "available_until" => time(available_until),
        "meeting_location" => if(b, do: b.meeting_location, else: t("Main entrance")),
        "private_notes" => if(b, do: b.private_notes, else: "")
      },
      as: :booking
    )
  end

  @impl true
  def handle_event("calendar-link", %{"action" => action}, %{assigns: %{mode: :index}} = socket)
      when action in ["issue", "revoke"] do
    mode = if action == "issue", do: :issue, else: :revoke

    case Feed.set(socket.assigns.current_scope, mode) do
      {:ok, token} ->
        url = if token, do: SquareWeb.Endpoint.url() <> "/calendar-feed/" <> token
        {:noreply, socket |> assign(feed_link: url) |> refresh()}

      _ ->
        {:noreply, put_flash(socket, :error, t("Unable to change calendar access."))}
    end
  end

  def handle_event("reschedule", _, %{assigns: %{booking: %{id: _} = b}} = socket) do
    form = booking_form(socket, socket.assigns.info, b)
    {:noreply, assign(socket, mode: :edit, form: form, error: nil, alternatives: [])}
  end

  def handle_event("suggest", %{"time" => value}, socket) do
    case Enum.find(socket.assigns.alternatives, &(DateTime.to_iso8601(&1) == value)) do
      nil ->
        {:noreply, socket}

      dt ->
        p =
          socket.assigns.form.params
          |> Map.put("date", Date.to_iso8601(Viewings.local_day(dt)))
          |> Map.put("time", time(Clock.local(dt)))

        {:noreply, assign(socket, form: to_form(p, as: :booking), error: nil, alternatives: [])}
    end
  end

  def handle_event("save", %{"booking" => p}, %{assigns: %{mode: mode}} = socket)
      when mode in [:new, :edit] do
    socket = assign(socket, form: to_form(p, as: :booking), alternatives: [])
    a = socket.assigns

    with %Date{} = date <- valid_date(p["date"]),
         {:ok, t} <- Ecto.Type.cast(:time, p["time"]),
         %Time{} <- t do
      attrs = %{
        starts_at: Clock.utc(date, t),
        duration: p["duration"],
        available_from: p["available_from"],
        available_until: p["available_until"],
        meeting_location: p["meeting_location"],
        private_notes: p["private_notes"],
        enquiry_id: a.enquiry_id
      }

      result =
        if mode == :edit do
          Viewings.reschedule(
            a.current_scope,
            a.booking.id,
            Map.put(attrs, :revision, a.booking.revision)
          )
        else
          Viewings.book(a.current_scope, Map.put(attrs, :requested, a.requested))
        end

      respond(socket, result)
    else
      _ -> respond(socket, {:error, t("Enter a valid date and start time.")})
    end
  end

  def handle_event("confirm", _, %{assigns: %{booking: %{id: id, revision: rev}}} = socket),
    do: respond(socket, Viewings.confirm(socket.assigns.current_scope, id, rev))

  def handle_event("cancel", _, %{assigns: %{booking: %{id: id, revision: rev}}} = socket),
    do: respond(socket, Viewings.cancel(socket.assigns.current_scope, id, rev))

  def handle_event(
        "outcome",
        %{"outcome" => p},
        %{assigns: %{booking: %{id: id, revision: rev}}} = socket
      ) do
    socket = assign(socket, outcome_form: to_form(p, as: :outcome))
    scope = socket.assigns.current_scope
    date = valid_date(p["follow_up"])

    result =
      cond do
        is_nil(date) and p["follow_up"] not in [nil, ""] ->
          {:error, t("Enter a valid follow-up date.")}

        p["status"] == "completed" ->
          Viewings.complete(scope, id, p["feedback"], date, rev)

        p["status"] == "no_show" ->
          Viewings.no_show(scope, id, p["feedback"], date, rev)

        true ->
          {:error, :invalid}
      end

    respond(socket, result)
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  defp changed_request(socket) do
    socket
    |> put_flash(:error, t("This viewing request changed. Check the enquiry before booking."))
    |> push_navigate(to: "/enquiries/#{socket.assigns.enquiry_id}")
  end

  defp respond(socket, {:error, :changed_request}), do: {:noreply, changed_request(socket)}
  defp respond(socket, {:ok, b}), do: {:noreply, push_patch(socket, to: "/calendar/#{b.id}")}

  defp respond(socket, {:error, {:conflict, options}}) do
    socket =
      if socket.assigns.mode == :show,
        do:
          assign(socket,
            mode: :edit,
            form: booking_form(socket, socket.assigns.info, socket.assigns.booking)
          ),
        else: socket

    {:noreply,
     assign(socket,
       error: t("That time is outside access or customer hours, in the past, or already booked."),
       alternatives: options
     )}
  end

  defp respond(socket, {:error, reason}), do: {:noreply, assign(socket, error: message(reason))}

  defp message(:not_found), do: t("This record is unavailable for your account.")
  defp message(msg) when is_binary(msg), do: ui_text(msg)

  defp message(%Ecto.Changeset{errors: [{key, {reason, opts}} | _]}) do
    title =
      case key do
        :starts_at -> t("Start time")
        :duration -> t("Duration")
        :available_from -> t("Earliest viewing time")
        :available_until -> t("Available until")
        :meeting_location -> t("Meeting location")
        :private_notes -> t("Private notes")
        _ -> t("Viewing")
      end

    "#{title} #{translate_error({reason, opts})}."
  end

  defp message(_), do: t("Check the appointment details and try again.")

  defp id(value) when is_binary(value) do
    case Integer.parse(value) do
      {n, ""} when n in 1..9_223_372_036_854_775_807 -> n
      _ -> nil
    end
  end

  defp id(_), do: nil

  defp valid_date(value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, %Date{year: year} = date} when year in 1900..9998 -> date
      _ -> nil
    end
  end

  defp valid_date(_), do: nil

  defp time(t), do: Calendar.strftime(t, "%H:%M")
  defp date(d), do: local_date(d, "%d %b %Y")
  defp span(b), do: time(Clock.local(b.starts_at)) <> "–" <> time(Clock.local(b.ends_at))
  defp focus_day(booking), do: "/calendar?week=#{Viewings.local_day(booking.starts_at)}"

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} active="calendar">
      <div class="viewings stack">
        <.week_grid :if={@mode == :index} {assigns} />
        <.chooser :if={@mode == :choose} {assigns} />
        <.edit_booking :if={@mode in [:edit, :new]} {assigns} />
        <.appointment :if={@mode == :show} {assigns} />
      </div>
    </Layouts.app>
    """
  end

  defp week_grid(assigns) do
    ~H"""
    <div class="page-head">
      <h1>{t("Calendar")}</h1>
      <div class="actions">
        <.link class="button" navigate="/planner" id="day-planner">{t("Plan day")}</.link>
        <.link class="button primary" navigate="/calendar/new" id="new-booking">{t("Book viewing")}</.link>
      </div>
    </div>
    <section class="panel vw-calendar">
      <div class="page-head vw-tools">
        <div>
          <h2>{local_date(@monday, "%d %b")} – {date(Date.add(@monday, 6))}</h2>
          <span class="muted">{t("Malaysia time · MYT")}</span>
        </div>
        <div class="actions">
          <.link
            patch={"/calendar?week=#{Date.add(@monday,-7)}"}
            class="button"
            aria-label={t("Previous week")}
          >{t("Previous")}</.link>
          <.link patch="/calendar" class="button">{t("This week")}</.link>
          <.link
            patch={"/calendar?week=#{Date.add(@monday,7)}"}
            class="button"
            aria-label={t("Next week")}
          >{t("Next")}</.link>
        </div>
      </div>
      <div id="viewing-week" class="vw-week">
        <section
          :for={day <- @days}
          data-empty={t("No viewings")}
          class={["vw-day", day == @today && "vw-today", !Map.has_key?(@week, day) && "vw-free"]}
        >
          <h3>
            <.link
              class="plan-day"
              navigate={"/planner?date=#{day}"}
              aria-label={t("Plan %{date}", date: date(day))}
            >
              <span>{local_date(day, "%a")}</span> <b>{day.day}</b>
            </.link>
          </h3>
          <.link
            :for={i <- Map.get(@week, day, [])}
            id={"appointment-#{i.booking.id}"}
            navigate={"/calendar/#{i.booking.id}"}
            class={"vw-entry vw-#{i.booking.status}"}
          >
            <strong>{span(i.booking)}</strong>
            <span>{i.customer}</span>
            <span class="vw-small">{i.property}</span>
            <span class="vw-small">{@agents[i.booking.agent_id]}</span>
            <b>{ui_text(Viewings.status(i.booking.status))}</b>
          </.link>
        </section>
      </div>
      <p :if={map_size(@week) == 0} class="empty">
        {t("No viewings this week. Start from an open enquiry to book one.")}
      </p>
    </section>
    <details class="panel visit-sync" id="calendar-sync">
      <summary>{t("Connect my calendar")}</summary>
      <div class="stack">
        <p>
          {t(
            "Import my viewings once, or subscribe to a private link that shows busy times only. Calendar apps must be able to reach this server."
          )}
        </p>
        <div class="actions">
          <a class="button" href="/calendar.ics" download>{t("Download my viewings")}</a>
          <button
            id="issue-calendar-link"
            phx-click="calendar-link"
            phx-value-action="issue"
            data-confirm={
              if @feed_expiry,
                do: t("Replace the existing link? Your previous subscription will stop working.")
            }
          >
            {if @feed_expiry, do: t("Replace subscription link"), else: t("Create subscription link")}
          </button>
          <button
            :if={@feed_expiry}
            id="revoke-calendar-link"
            class="danger"
            phx-click="calendar-link"
            phx-value-action="revoke"
            data-confirm={t("Stop shared access to your calendar?")}
          >{t("Revoke link")}</button>
        </div>
        <div :if={@feed_link} id="feed-result" class="stack">
          <.input
            type="text"
            name="link"
            id="calendar-url"
            value={@feed_link}
            readonly
            label={t("Paste this private link into your calendar app. Shown once.")}
          />
          <div>
            <button
              id="copy-calendar-link"
              data-source="calendar-url"
              phx-click={JS.dispatch("square:copy")}
            >{t("Copy link")}</button>
          </div>
        </div>
        <p :if={@feed_expiry} class="muted">
          {t("Subscription expires on %{date} MYT.", date: Viewings.display_stamp(@feed_expiry))}
        </p>
      </div>
    </details>
    """
  end

  defp chooser(assigns) do
    ~H"""
    <div class="page-head">
      <h1>{t("Book viewing")}</h1>
      <.link navigate="/calendar">{t("Back to calendar")}</.link>
    </div>
    <section class="panel stack">
      <div class="page-head">
        <h2 :if={@choices != []}>{t("Choose an open enquiry")}</h2>
        <p :if={@choices == []}>{t("Choose a listing and customer before booking.")}</p>
        <.link id="booking-new-enquiry" class="button" navigate="/enquiries?new=1&from=calendar">{t(
          "New enquiry"
        )}</.link>
      </div>
      <div :for={choice <- @choices} id={"booking-choice-#{choice.id}"} class="page-head vw-choice">
        <div>
          <strong>{choice.customer}</strong>
          · {choice.property}
          <p :if={choice.booking} class="muted">
            {ui_text(Viewings.status(choice.booking.status))} · {Viewings.display_stamp(
              choice.booking.starts_at
            )} MYT
          </p>
        </div>
        <div class="actions">
          <.link :if={choice.booking} navigate={"/calendar/#{choice.booking.id}"} class="button">{t(
            "Open viewing"
          )}</.link>
          <.link navigate={"/calendar/new?enquiry_id=#{choice.id}"} class="button">
            {if choice.booking, do: t("Book another"), else: t("Choose time →")}
          </.link>
        </div>
      </div>
    </section>
    """
  end

  defp edit_booking(assigns) do
    ~H"""
    <div class="page-head">
      <h1>{if @booking, do: t("Reschedule viewing"), else: t("Book viewing")}</h1>
      <.link navigate={if @booking, do: "/calendar/#{@booking.id}", else: "/enquiries/#{@enquiry_id}"}>{if @booking,
        do: t("Back to viewing"),
        else: t("Back to enquiry")}</.link>
    </div>
    <div class="vw-layout">
      <section class="panel stack vw-summary">
        <h2>{@info.property}</h2>
        <p :if={@mode == :new && @requested}>
          {t("Guest requested %{date} MYT.", date: Viewings.display_stamp(@requested))}
        </p>
        <div><span class="eyebrow">{t("Customer")}</span>{@info.customer}</div>
        <div><span class="eyebrow">{t("Assigned agent")}</span>{@agents[@agent_id]}</div>
        <div>
          <span class="eyebrow">{t("Property access · MYT")}</span>{time(@info.space.access_start)}–{time(
            @info.space.access_end
          )}
        </div>
      </section>
      <.form for={@form} phx-submit="save" id="booking-form" class="panel stack">
        <div class="vw-fields vw-schedule">
          <.input field={@form[:date]} label={t("Viewing date")} type="date" min={@today} required />
          <.input field={@form[:time]} label={t("Start time (MYT)")} type="time" required />
          <.input
            field={@form[:duration]}
            label={t("Duration (min)")}
            type="number"
            min="15"
            max="180"
            required
          />
        </div>
        <fieldset class="vw-availability">
          <legend>{t("Customer availability")}</legend>
          <div class="vw-fields">
            <.input field={@form[:available_from]} label={t("From")} type="time" required />
            <.input field={@form[:available_until]} label={t("Until")} type="time" required />
          </div>
        </fieldset>
        <.input
          field={@form[:meeting_location]}
          label={t("Meeting point shared with customer")}
          required
          maxlength="180"
        />
        <.input
          field={@form[:private_notes]}
          type="textarea"
          rows="2"
          label={t("Private notes for staff")}
          maxlength="1500"
        />
        <p :if={@error} role="alert" class="error">{@error}</p>
        <div :if={@alternatives != []} class="stack" id="available-slots">
          <strong>{t("Next free slots")}</strong>
          <div class="actions">
            <button
              :for={dt <- @alternatives}
              type="button"
              phx-click="suggest"
              phx-value-time={DateTime.to_iso8601(dt)}
            >{Viewings.display_stamp(dt)}</button>
          </div>
          <small class="muted">{t("Check with the customer before selecting another day.")}</small>
        </div>
        <div class="actions">
          <button class="primary" id="save-booking" phx-disable-with={t("Checking availability…")}>{if @booking,
            do: t("Save new time"),
            else: t("Propose viewing")}</button>
          <small class="muted">{t("Confirm separately once the customer agrees.")}</small>
        </div>
      </.form>
    </div>
    """
  end

  defp notice_status("scheduled"), do: t("Scheduled")
  defp notice_status("sent"), do: t("Sent")
  defp notice_status("cancelled"), do: t("Cancelled")
  defp notice_status("skipped"), do: t("Skipped")
  defp notice_status("failed"), do: t("Failed")
  defp notice_status(status), do: String.capitalize(status)

  defp appointment(assigns) do
    ~H"""
    <div class="page-head">
      <h1>{t("Viewing")}</h1>
      <.link navigate={focus_day(@booking)}>{t("Show on calendar")}</.link>
    </div>
    <section class="panel stack">
      <div class="page-head">
        <div>
          <span class="badge">{ui_text(Viewings.status(@booking.status))}</span>
          <h2 class="vw-heading">{@info.property}</h2>
          <strong>{date(Viewings.local_day(@booking.starts_at))} · {span(@booking)} MYT</strong>
        </div>
        <div :if={Viewings.open?(@booking)} class="actions">
          <button
            :if={@booking.status != "confirmed"}
            id="confirm-booking"
            phx-click="confirm"
            class="primary"
          >{t("Confirm viewing")}</button>
          <button id="reschedule-booking" phx-click="reschedule">{t("Reschedule")}</button>
          <button
            id="cancel-booking"
            phx-click="cancel"
            class="danger"
            data-confirm={t("Cancel this viewing and all pending reminders?")}
          >{t("Cancel viewing")}</button>
        </div>
      </div>
      <div class="vw-facts">
        <div>
          <span class="eyebrow">{t("Customer")}</span><.link navigate={"/contacts/#{@booking.contact_id}"}>{@info.customer}</.link>
        </div>
        <div><span class="eyebrow">{t("Agent")}</span>{@agents[@booking.agent_id]}</div>
        <div><span class="eyebrow">{t("Meeting point")}</span>{@booking.meeting_location}</div>
        <div>
          <span class="eyebrow">{t("Customer available")}</span>{time(@booking.available_from)}–{time(
            @booking.available_until
          )}
        </div>
      </div>
      <div :if={@booking.private_notes != ""}>
        <span class="eyebrow">{t("Private notes")}</span>{@booking.private_notes}
      </div>
      <div :if={@booking.feedback != ""}>
        <span class="eyebrow">{t("Feedback")}</span>{@booking.feedback}
        <p :if={@booking.follow_up}>{t("Follow up on %{date}", date: date(@booking.follow_up))}</p>
      </div>
      <div class="actions">
        <.link navigate={"/inbox?record=booking&id=#{@booking.id}"}>{t("Team notes")}</.link>
        <.link
          id="return-to-enquiry"
          class={!Viewings.open?(@booking) && "button primary"}
          navigate={"/enquiries/#{@booking.enquiry_id}"}
        >{if Viewings.open?(@booking), do: t("Open enquiry"), else: t("Continue enquiry")}</.link>
        <.link
          :if={!Viewings.open?(@booking)}
          navigate={"/calendar/new?enquiry_id=#{@booking.enquiry_id}"}
        >{t("Book another viewing")}</.link>
      </div>
      <p :if={@error} role="alert" class="error">{@error}</p>
    </section>
    <div class="grid">
      <.form
        :if={@booking.status == "confirmed"}
        for={@outcome_form}
        id="outcome-form"
        phx-submit="outcome"
        class="panel stack"
      >
        <h2>{t("After the viewing")}</h2>
        <.input
          field={@outcome_form[:status]}
          label={t("Outcome")}
          type="select"
          options={[{t("Completed"), "completed"}, {t("No-show"), "no_show"}]}
        />
        <.input
          field={@outcome_form[:feedback]}
          label={t("Feedback and next action")}
          type="textarea"
          rows="3"
          maxlength="1500"
          required
        />
        <.input
          field={@outcome_form[:follow_up]}
          label={t("Follow-up date")}
          type="date"
          min={@today}
        />
        <small class="muted">{t(
          "Leave blank to move a completed viewing to negotiation. A no-show needs a follow-up date."
        )}</small>
        <div><button id="save-outcome" class="primary">{t("Save outcome")}</button></div>
      </.form>
      <section class="panel stack vw-summary">
        <h2>{t("Viewing history")}</h2>
        <div :for={h <- @history} class="vw-note">
          <strong>{Activity.display_action(h.action)} · {@agents[h.actor_id]}</strong>
          <span>{Activity.display_detail(h)}</span>
          <small class="muted">{Viewings.display_stamp(h.at)}</small>
        </div>
        <h3>{t("Simulated WhatsApp")}</h3>
        <small :if={@notices == [] and Viewings.open?(@booking)} class="muted">{t(
          "Confirm to schedule the notice and a reminder two hours before the viewing, if time permits."
        )}</small>
        <small :if={@notices == [] and not Viewings.open?(@booking)}>{t("No notices were scheduled.")}</small>
        <div :for={n <- @notices} class="vw-note">
          <strong>{if String.ends_with?(n.key, "reminder"), do: t("Reminder"), else: t("Confirmation")} · {notice_status(
            n.status
          )}</strong>
          <small class="muted">{Viewings.display_stamp(n.due_at)} {if n.reason, do: ui_text(n.reason)}</small>
        </div>
        <.link
          :if={Scope.manager?(@current_scope) && Enum.any?(@notices, &(&1.status == "scheduled"))}
          navigate={if Scope.enabled?(), do: "/demo", else: "/operations"}
        >{t("Review scheduled notices")}</.link>
      </section>
    </div>
    """
  end
end
