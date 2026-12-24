defmodule SquareWeb.VisitLive do
  use SquareWeb, :live_view
  alias Square.{Appointments, Brand, Clock, Viewings}

  @impl true
  def mount(_, session, socket) do
    if connected?(socket) do
      Phoenix.PubSub.subscribe(
        Square.PubSub,
        "agency:#{Application.fetch_env!(:square, :public_agency_id)}"
      )
    end

    {:ok,
     assign(socket,
       visitor: visitor(session),
       brand: Brand.public(Application.fetch_env!(:square, :public_agency_id)),
       page_title: t("Viewing")
     )}
  end

  defp visitor(%{"discovery_key" => key}) do
    Square.Discovery.visitor(Application.fetch_env!(:square, :public_agency_id), key)
  end

  defp visitor(_), do: nil

  @impl true
  def handle_params(params, _, socket) do
    source =
      cond do
        socket.assigns.live_action == :show -> {:request, params["token"]}
        params["receipt"] -> {:receipt, params["id"], params["receipt"], socket.assigns.visitor}
        true -> {:listing, params["id"]}
      end

    {:noreply,
     socket
     |> assign(
       source: source,
       return_query: Square.Discovery.Filter.return_query(params),
       request_key: Appointments.new_token(),
       choosing: socket.assigns.live_action == :new,
       day: Date.add(Appointments.today(), 1),
       error: nil,
       form: to_form(%{}, as: :guest),
       visit: nil,
       current_link:
         if(params["token"], do: SquareWeb.Endpoint.url() <> "/appointments/" <> params["token"])
     )
     |> refresh()}
  end

  @impl true
  def handle_info(:changed, socket), do: {:noreply, refresh(socket)}

  defp refresh(socket) do
    today = Appointments.today()
    a = socket.assigns

    case Appointments.options(a.source, a.day) do
      {:ok, visit} ->
        params = a.form.params
        valid = Enum.any?(visit.choices, &(DateTime.to_iso8601(&1) == params["at"]))
        picked = if valid, do: params["at"]
        changed = a.visit && a.visit.version != visit.version

        error =
          if params["at"] not in [nil, ""] && !valid && !changed,
            do: t("That time is no longer available. Choose another."),
            else: a.error

        choices =
          for dt <- visit.choices,
              do: {Calendar.strftime(Clock.local(dt), "%H:%M"), DateTime.to_iso8601(dt)}

        assign(socket,
          visit: Map.delete(visit, :choices),
          today: today,
          last: Date.add(today, 30),
          choosing: a.choosing && !changed,
          times: choices,
          error: error,
          page_title: t("Viewing · %{title}", title: visit.home.title),
          form: to_form(Map.put(params, "at", picked), as: :guest),
          when_form: to_form(%{"day" => a.day}, as: :visit)
        )

      _ ->
        assign(socket, visit: nil)
    end
  end

  @impl true
  def handle_event("day", %{"visit" => %{"day" => raw}}, socket) when is_binary(raw) do
    today = Appointments.today()

    case Date.from_iso8601(raw) do
      {:ok, day} ->
        if Date.diff(day, today) in 0..30 do
          form = socket.assigns.form.params |> Map.delete("at") |> to_form(as: :guest)
          {:noreply, socket |> assign(day: day, form: form, error: nil) |> refresh()}
        else
          {:noreply, assign(socket, error: t("Choose a date within the next 30 days."))}
        end

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("edit", %{"guest" => p}, socket) when is_map(p) do
    {:noreply, assign(socket, form: to_form(p, as: :guest), error: nil)}
  end

  def handle_event("choose", _, socket) do
    {:noreply, socket |> assign(choosing: !socket.assigns.choosing, error: nil) |> refresh()}
  end

  def handle_event(
        "cancel",
        %{"current" => time},
        %{assigns: %{source: {:request, token}, visit: %{version: v, current: at}}} = socket
      ) do
    if DateTime.to_iso8601(at) == time do
      respond(socket, Appointments.change(token, v, :cancel))
    else
      respond(socket, {:error, :changed})
    end
  end

  def handle_event("save", %{"guest" => p}, %{assigns: %{visit: %{version: v}}} = socket)
      when is_map(p) do
    a = socket.assigns

    result =
      with true <- a.choosing,
           raw when is_binary(raw) <- p["at"],
           true <- Enum.any?(a.times, fn {_, id} -> id == raw end),
           {:ok, at, 0} <- DateTime.from_iso8601(raw) do
        case a.source do
          {:receipt, _, _, _} -> Appointments.add_to_enquiry(a.source, at, a.request_key)
          {:listing, id} -> Appointments.request(id, at, p, a.request_key)
          {:request, token} -> Appointments.change(token, v, {:move, at})
        end
      else
        _ -> {:error, :taken}
      end

    respond(assign(socket, form: to_form(p, as: :guest)), result)
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  defp respond(socket, {:ok, token}) when is_binary(token) do
    {:noreply, push_navigate(socket, to: "/appointments/" <> token)}
  end

  defp respond(socket, {:ok, _}) do
    {:noreply,
     socket |> assign(choosing: false, error: nil, form: to_form(%{}, as: :guest)) |> refresh()}
  end

  defp respond(socket, {:error, reason}) do
    message =
      case reason do
        :changed -> t("Your viewing changed. Check the current time before trying again.")
        :taken -> t("Choose an available time.")
        reason when is_binary(reason) -> ui_text(reason)
        _ -> t("We couldn't save this request. Please choose another time.")
      end

    {:noreply, socket |> assign(error: message) |> refresh()}
  end

  defp heading(:new), do: t("Request a viewing")
  defp heading(:requested), do: t("Viewing requested")
  defp heading(:confirmed), do: t("Viewing confirmed")
  defp heading(:cancelled), do: t("Viewing cancelled")
  defp heading(:ended), do: t("Viewing time has passed")

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <div class="visit-page stack">
        <header class="page-head">
          <a class="visit-brand" href="/"><img :if={@brand.logo} src={@brand.logo} alt="" />{@brand.name}</a>
          <SquareWeb.Theme.picker />
        </header>
        <section :if={!@visit} id="visit-unavailable" class="panel stack">
          <h1>{t("This viewing is unavailable")}</h1>
          <a href="/">{t("Browse available homes")}</a>
        </section>
        <div :if={@visit} class="stack">
          <div class="visit-home">
            <img alt="" src={List.first(@visit.home.photos)} />
            <div>
              <a href={~p"/homes/#{@visit.home.id}?#{@return_query}"} rel="noreferrer">{@visit.home.title}</a>
              <p class="muted">
                {@visit.home.area} · {t("%{minutes} minutes", minutes: @visit.duration)}
              </p>
            </div>
          </div>
          <section class="panel stack">
            <div>
              <h1 id="visit-title">
                {if @choosing && @visit.current,
                  do: t("Choose a new time"),
                  else: heading(@visit.state)}
              </h1>
              <h2 :if={@visit.current} id="visit-current">
                {Viewings.display_stamp(@visit.current)} MYT
              </h2>
            </div>
            <p :if={@error} role="alert" class="error">{@error}</p>
            <%= if @choosing && @visit.state in [:new, :requested, :confirmed] do %>
              <.form id="viewing-date" for={@when_form} phx-change="day" phx-submit="day">
                <.input
                  field={@when_form[:day]}
                  type="date"
                  min={@today}
                  max={@last}
                  label={t("Date")}
                  required
                />
              </.form>
              <.form
                id="request-viewing"
                for={@form}
                class="stack"
                phx-change="edit"
                phx-submit="save"
              >
                <div>
                  <p :if={@times == []} class="muted">
                    {t("No free times that day. Try another date.")}
                    <a href={~p"/homes/#{@visit.home.id}?#{@return_query}" <> "#public-enquiry"}>{t(
                      "Ask the agent"
                    )}</a>
                  </p>
                  <.input
                    :if={@times != []}
                    field={@form[:at]}
                    type="select"
                    label={t("Start time in Malaysia")}
                    options={@times}
                    prompt={t("Choose a time")}
                    required
                  />
                </div>
                <%= if @visit.state == :new and match?({:listing,_}, @source) do %>
                  <.input
                    field={@form[:name]}
                    label={t("Your name")}
                    autocomplete="name"
                    maxlength="100"
                    required
                  />
                  <div>
                    <p>{t("How can the agent reach you? Enter a phone number or email.")}</p>
                    <div class="grid">
                      <.input
                        field={@form[:phone]}
                        label={t("Phone")}
                        type="tel"
                        autocomplete="tel"
                        maxlength="40"
                      />
                      <.input
                        field={@form[:email]}
                        label={t("Email")}
                        type="email"
                        autocomplete="email"
                        maxlength="180"
                      />
                    </div>
                  </div>
                  <.input
                    field={@form[:message]}
                    label={t("Anything the agent should know? (optional)")}
                    maxlength="2000"
                    type="textarea"
                    rows="2"
                  />
                <% end %>
                <div class="actions">
                  <button
                    id="submit-viewing"
                    class="primary"
                    phx-disable-with={t("Checking time…")}
                    disabled={@times == []}
                  >{if @visit.current, do: t("Request new time"), else: t("Request viewing")}</button>
                  <button :if={@visit.current} type="button" phx-click="choose">{t(
                    "Keep current time"
                  )}</button>
                </div>
                <p class="muted">{t("The agent confirms your time after you request it.")}</p>
              </.form>
            <% else %>
              <p :if={@visit.state == :requested}>
                {t("The agent needs to confirm your request. Check this page for updates.")}
              </p>
              <%= if @visit.state in [:requested, :confirmed] do %>
                <div class="actions">
                  <button id="move-visit" class="primary" phx-click="choose">{t("Change time")}</button>
                  <button
                    id="cancel-visit"
                    class="danger"
                    phx-click="cancel"
                    phx-value-current={DateTime.to_iso8601(@visit.current)}
                    data-confirm={t("Cancel this viewing?")}
                  >{t("Cancel viewing")}</button>
                </div>
                <div>
                  <p>{t("Keep this link private. Anyone with it can change your viewing.")}</p>
                  <.input
                    id="private-visit-link"
                    name="link"
                    value={@current_link}
                    aria-label={t("Private viewing link")}
                    readonly
                  />
                  <button
                    id="copy-visit"
                    data-source="private-visit-link"
                    phx-click={JS.dispatch("square:copy")}
                  >{t("Copy private link")}</button>
                </div>
              <% end %>
              <a href="/">{t("Browse homes")}</a>
            <% end %>
          </section>
        </div>
      </div>
    </Layouts.app>
    """
  end
end
