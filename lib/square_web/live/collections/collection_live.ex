defmodule SquareWeb.CollectionLive do
  use SquareWeb, :live_view
  alias Square.{Brand, Clock, Collections, Dashboard}
  alias Square.CRM.Matching

  def mount(%{"token" => token}, _, socket) do
    agency = Application.fetch_env!(:square, :public_agency_id)

    if connected?(socket), do: Phoenix.PubSub.subscribe(Square.PubSub, "agency:#{agency}")

    socket =
      socket
      |> assign(
        page_title: t("Your shortlist"),
        token: token,
        agency: agency,
        editing: nil,
        comparing: false,
        picked: [],
        expiry_timer: nil,
        feedback: to_form(%{}, as: :feedback)
      )
      |> stream_configure(:cards, dom_id: &"pick-#{&1.id}")
      |> refresh()

    {:ok, socket}
  end

  def handle_info(:changed, socket), do: {:noreply, refresh(socket)}
  def handle_info(:expired, socket), do: {:noreply, refresh(socket)}

  defp refresh(socket) do
    %{agency: agency, token: token, expiry_timer: expiry_timer} = socket.assigns
    if expiry_timer, do: Process.cancel_timer(expiry_timer)
    socket = assign(socket, brand: Brand.public(agency))

    case Collections.fetch(token) do
      {:ok, data} ->
        now = Clock.now(%{agency_id: agency})

        timer =
          if connected?(socket) do
            remaining = max(DateTime.diff(data.expires_at, now, :millisecond), 1000)
            Process.send_after(self(), :expired, remaining)
          end

        ids = Enum.map(data.cards, & &1.id)

        picked =
          if length(ids) <= 4, do: ids, else: Enum.filter(socket.assigns.picked, &(&1 in ids))

        homes = for card <- data.cards, card.id in picked, do: card.home

        socket
        |> assign(
          available: true,
          expiry_timer: timer,
          today: Clock.today(%{agency_id: agency}),
          count: length(ids),
          picked: picked,
          comparing: socket.assigns.comparing && length(ids) >= 2,
          comparison: homes
        )
        |> stream(:cards, data.cards, reset: true)

      {:error, _} ->
        socket
        |> assign(available: false, expiry_timer: nil, comparison: [], picked: [], editing: nil)
        |> stream(:cards, [], reset: true)
    end
  end

  def handle_event("compare", _, socket) do
    {:noreply, socket |> assign(comparing: !socket.assigns.comparing) |> refresh()}
  end

  def handle_event("pick", %{"id" => id}, socket) do
    key = Dashboard.id(id)
    picked = socket.assigns.picked

    selected =
      cond do
        key in picked -> List.delete(picked, key)
        length(picked) < 4 -> [key | picked]
        true -> picked
      end

    {:noreply, socket |> assign(picked: selected) |> refresh()}
  end

  def handle_event("edit", %{"id" => id, "action" => action}, socket)
      when action in ["question", "dismiss"] do
    {:noreply,
     socket
     |> clear_flash()
     |> assign(editing: {Dashboard.id(id), action}, feedback: to_form(%{}, as: :feedback))
     |> refresh()}
  end

  def handle_event("cancel", _, socket),
    do: {:noreply, socket |> assign(editing: nil) |> refresh()}

  def handle_event("react", %{"id" => id, "action" => action}, socket)
      when action in ["favourite", "clear"] do
    respond(socket, id, action, "")
  end

  def handle_event(
        "submit",
        %{"feedback" => %{"text" => text}},
        %{assigns: %{editing: {id, action}}} = socket
      )
      when is_binary(text) do
    respond(socket, id, action, text)
  end

  def handle_event(_, _, socket), do: {:noreply, refresh(socket)}

  defp respond(socket, id, action, text) do
    case Collections.respond(socket.assigns.token, id, action, text) do
      {:ok, _} ->
        message =
          case action do
            "question" -> t("The agent can now see your question.")
            "dismiss" -> t("Marked as not for you.")
            "favourite" -> t("Saved as a favourite.")
            "clear" -> t("Choice cleared.")
          end

        {:noreply, socket |> assign(editing: nil) |> refresh() |> put_flash(:info, message)}

      {:error, reason} ->
        reason = if is_binary(reason), do: reason, else: t("Could not save. Please try again.")
        {:noreply, socket |> refresh() |> put_flash(:error, reason)}
    end
  end

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <div class="shared-homes stack">
        <header class="page-head">
          <a class="row" href="/">
            <img :if={@brand.logo} src={@brand.logo} alt="" />
            {@brand.name}
          </a>
          <SquareWeb.Theme.picker />
        </header>
        <%= if @available do %>
          <div class="page-head">
            <h1>{t("Your shortlist")}</h1>
            <div class="actions">
              <button
                :if={@count > 1}
                id="compare-picks"
                phx-click="compare"
                aria-expanded={to_string(@comparing)}
              >
                {if @comparing, do: t("Close comparison"), else: t("Compare homes")}
              </button>
              <details id="share-collection">
                <summary>{t("Share link")}</summary>
                <div class="panel stack">
                  <.input
                    id="guest-url"
                    name="url"
                    value={SquareWeb.Endpoint.url() <> "/c/" <> @token}
                    label={t("Anyone with this link can change the shared favourites.")}
                    readonly
                  />
                  <button
                    id="copy-guest-url"
                    type="button"
                    data-source="guest-url"
                    phx-click={JS.dispatch("square:copy")}
                  >{t("Copy link")}</button>
                </div>
              </details>
            </div>
          </div>
          <div :if={@comparing && @count > 4} class="muted">
            {t("Choose two to four homes using the Compare buttons.")}
          </div>
          <SquareWeb.DiscoveryComponents.comparison
            :if={@comparing && length(@comparison) >= 2}
            homes={@comparison}
          />
          <div :if={@count == 0} class="panel empty">
            <p>{t("No shortlisted homes are available right now.")}</p>
            <a href="/">{t("Browse available homes")}</a>
          </div>
          <div id="guest-homes" class="guest-homes" phx-update="stream">
            <article :for={{dom_id, card} <- @streams.cards} id={dom_id} class="panel">
              <a
                href={"/homes/#{card.id}"}
                class="pick-image"
                aria-label={t("View %{title}", title: card.home.title)}
              >
                <img alt="" src={hd(card.home.photos)} loading="lazy" />
              </a>
              <div class="pick-info stack">
                <div>
                  <div class="page-head">
                    <strong class="pick-price">{Matching.display_price(card.home)}</strong>
                    <button
                      :if={@comparing && @count > 4}
                      id={"compare-#{card.id}"}
                      aria-pressed={to_string(card.id in @picked)}
                      disabled={length(@picked) >= 4 && card.id not in @picked}
                      phx-click="pick"
                      phx-value-id={card.id}
                    >
                      {if card.id in @picked, do: t("Selected"), else: t("Compare")}
                    </button>
                  </div>
                  <h2><a href={"/homes/#{card.id}"}>{card.home.title}</a></h2>
                  <p class="muted">
                    {card.home.area} ·
                    <SquareWeb.HomeComponents.availability home={card.home} today={@today} />
                  </p>
                </div>
                <div class="actions">
                  <button
                    id={"favourite-#{card.id}"}
                    aria-label={t("Favourite %{title}", title: card.home.title)}
                    phx-click="react"
                    phx-value-id={card.id}
                    phx-value-action={if card.reaction == "favourite", do: "clear", else: "favourite"}
                    aria-pressed={to_string(card.reaction == "favourite")}
                  >
                    {if card.reaction == "favourite", do: t("Favourited"), else: t("Favourite")}
                  </button>
                  <button
                    :if={card.reaction != "dismissed"}
                    aria-label={t("Not for me · %{title}", title: card.home.title)}
                    id={"dismiss-#{card.id}"}
                    phx-click="edit"
                    phx-value-action="dismiss"
                    phx-value-id={card.id}
                  >{t("Not for me")}</button>
                  <button
                    :if={card.reaction == "dismissed"}
                    id={"undo-#{card.id}"}
                    phx-click="react"
                    phx-value-action="clear"
                    phx-value-id={card.id}
                  >{t("Undo dismissal")}</button>
                </div>
                <div class="pick-next actions">
                  <button
                    id={"ask-#{card.id}"}
                    aria-label={t("Ask a question about %{title}", title: card.home.title)}
                    phx-click="edit"
                    phx-value-action="question"
                    phx-value-id={card.id}
                  >{t("Ask a question")}</button>
                  <a
                    href={"/visit/#{card.id}"}
                    aria-label={t("Request viewing for %{title}", title: card.home.title)}
                    class="button primary"
                  >{t("Request viewing")}</a>
                </div>
                <.form
                  :if={@editing && elem(@editing, 0) == card.id}
                  id={"feedback-#{card.id}"}
                  for={@feedback}
                  phx-submit="submit"
                  class="stack"
                >
                  <.input
                    field={@feedback[:text]}
                    type="textarea"
                    rows="3"
                    maxlength="500"
                    required={elem(@editing, 1) == "question"}
                    label={
                      if elem(@editing, 1) == "question",
                        do: t("Your question for the agent"),
                        else: t("What didn’t work for you? (optional)")
                    }
                  />
                  <small>{t("Only the agency sees this text.")}</small>
                  <div class="actions">
                    <button type="submit" class="primary" phx-disable-with={t("Saving…")}>
                      {if elem(@editing, 1) == "question",
                        do: t("Submit question"),
                        else: t("Mark as not for me")}
                    </button>
                    <button type="button" phx-click="cancel">{t("Cancel")}</button>
                  </div>
                </.form>
              </div>
            </article>
          </div>
        <% else %>
          <div class="empty" id="collection-unavailable">
            <h1>{t("This link is unavailable")}</h1>
            <p>{t("Ask the agent for a new link.")} <a href="/">{t("Browse available homes")}</a></p>
          </div>
        <% end %>
      </div>
    </Layouts.app>
    """
  end
end
