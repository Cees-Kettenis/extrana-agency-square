defmodule SquareWeb.EnquiryLive do
  use SquareWeb, :live_view
  import SquareWeb.CRMComponents
  import SquareWeb.MatchingComponents

  alias Square.{
    Activity,
    Appointments,
    Collections,
    CRM,
    Dashboard,
    Inventory,
    Money,
    Scope,
    Viewings
  }

  def handle_params(params, _uri, socket) do
    {:noreply,
     socket
     |> assign(
       params: params,
       draft: %{},
       new_customer: false,
       note_request: Ecto.UUID.generate(),
       page_title: t("Enquiries")
     )
     |> refresh()}
  end

  def refresh(%{assigns: %{live_action: :index, current_scope: s, params: p}} = socket) do
    socket = assign(socket, :agents, agents(s))
    filter = p["stage"] || "all"
    rows = CRM.enquiries(s) |> Enum.filter(&(filter == "all" or &1.status == filter))

    listings = Enum.map(Inventory.published(s.agency_id), &{&1.title, &1.id})

    listing_id =
      case listings do
        [{_, id}] -> id
        _ -> nil
      end

    people = Enum.map(CRM.directory(s), &{&1.name, &1.id})

    defaults = %{
      "contact_id" => p["contact_id"],
      "listing_id" => listing_id,
      "agent_id" => s.actor_id
    }

    socket
    |> assign(
      filter: filter,
      people: people,
      new_customer: socket.assigns.new_customer || people == [],
      booking: p["from"] == "calendar",
      listings: listings,
      form: to_form(Map.merge(defaults, socket.assigns.draft), as: :enquiry)
    )
    |> stream(:enquiries, rows, reset: true)
  end

  def refresh(%{assigns: %{current_scope: s, params: p}} = socket) do
    socket = assign(socket, agents: agents(s), history_names: Scope.names(s))

    case CRM.enquiry(s, p["id"]) do
      nil ->
        assign(socket, e: nil)

      e ->
        data = %{
          "status" => e.status,
          "agent_id" => e.agent_id,
          "next_action" => CRM.display_action(e.next_action),
          "follow_up" => e.follow_up,
          "move_in" => e.move_in,
          "areas" => e.areas,
          "budget" => Money.input(e.budget)
        }

        bookings = Viewings.for_enquiry(s, e.id)
        current = Enum.find(bookings, &Viewings.open?/1)

        assign(socket,
          current_booking: current,
          requested: if(!current, do: Appointments.requested_time(s, e.id)),
          collection: Collections.active(s, e.id),
          editable: !e.pending_review and e.status not in ["won", "lost"],
          e: e,
          form: to_form(data, as: :enquiry),
          page_title: e.contact.name,
          listing: Inventory.public_listing(s.agency_id, e.listing_id),
          matches: CRM.possible_matches(s, e.id),
          events: timeline(s, e),
          bookings: bookings
        )
        |> matching(s, e, p)
    end
  end

  defp timeline(s, e) do
    Activity.list(s, "enquiry", e.id)
    |> Enum.reject(&(&1.action == "handled"))
    |> Enum.dedup_by(fn
      %{action: "New", detail: "Reply to enquiry", actor_id: actor} -> {:legacy_save, actor}
      item -> item.id
    end)
    |> Enum.map(fn item ->
      cond do
        item.action == "#{e.source} enquiry" and item.detail in [e.message, e.listing_title] ->
          %{item | detail: ""}

        # Older saves appended the default task even when only a note changed.
        item.action == "New" and item.detail == "Reply to enquiry" ->
          %{item | action: "Internal update", detail: ""}

        item.action == "New" and String.ends_with?(item.detail, " · Reply to enquiry") ->
          %{
            item
            | action: "Internal update",
              detail: String.replace_suffix(item.detail, " · Reply to enquiry", "")
          }

        true ->
          item
      end
    end)
  end

  defp matching(socket, s, e, %{"matches" => "1"})
       when not e.pending_review and e.status not in ["won", "lost"] do
    case CRM.matches(s, e.id) do
      nil ->
        assign(socket, e: nil)

      %{preferences: prefs, items: items} = summary ->
        attrs = %{
          "transaction" => prefs.transaction,
          "space" => prefs.space,
          "budget" => Money.input(prefs.budget),
          "areas" => prefs.areas,
          "move_in" => prefs.move_in
        }

        feedback = Collections.responses(s, e.id)
        rows = Enum.map(items, &Map.put(&1, :response, feedback[&1.id]))

        url =
          case {socket.assigns.collection, socket.assigns[:issued]} do
            {%{id: id}, %{id: id, token: token}} -> SquareWeb.Endpoint.url() <> "/c/" <> token
            _ -> nil
          end

        socket
        |> assign(
          collection_url: url,
          match_summary:
            summary |> Map.delete(:items) |> Map.put(:selected, Enum.count(items, & &1.selected)),
          match_form: to_form(attrs, as: :preferences)
        )
        |> stream(:homes, rows, reset: true)
    end
  end

  defp matching(socket, _, _, _), do: assign(socket, match_summary: nil)

  def handle_event("share", params, socket) do
    case Collections.share(
           socket.assigns.current_scope,
           socket.assigns.params["id"],
           Dashboard.id(params["replace"])
         ) do
      {:ok, share} ->
        {:noreply, socket |> clear_flash() |> assign(:issued, share) |> refresh()}

      {:error, error} ->
        {:noreply, socket |> refresh() |> put_flash(:error, message(error))}
    end
  end

  def handle_event("revoke", %{"link" => link}, socket) do
    result =
      Collections.revoke(
        socket.assigns.current_scope,
        socket.assigns.params["id"],
        Dashboard.id(link)
      )

    finish(socket, result, t("Sharing stopped. The old link no longer works."))
  end

  def handle_event("rank", %{"preferences" => attrs}, socket) do
    case CRM.save_preferences(socket.assigns.current_scope, socket.assigns.params["id"], attrs) do
      {:ok, _} ->
        {:noreply, socket |> clear_flash() |> refresh()}

      {:error, error} ->
        {:noreply,
         socket
         |> assign(:match_form, to_form(attrs, as: :preferences))
         |> put_flash(:error, message(error))}
    end
  end

  def handle_event("shortlist", %{"listing" => id, "selected" => selected}, socket)
      when selected in ["true", "false"] do
    socket = clear_flash(socket)

    case CRM.shortlist(
           socket.assigns.current_scope,
           socket.assigns.params["id"],
           id,
           selected == "true"
         ) do
      {:ok, _} -> {:noreply, refresh(socket)}
      {:error, error} -> {:noreply, socket |> refresh() |> put_flash(:error, message(error))}
    end
  end

  def handle_event("review", %{"target" => target}, socket) do
    finish(
      socket,
      CRM.review(socket.assigns.current_scope, socket.assigns.params["id"], target),
      t("Contact reviewed")
    )
  end

  def handle_event("save", %{"enquiry" => attrs}, %{assigns: %{e: %{} = e}} = socket) do
    submitted =
      if attrs["next_action"] == CRM.display_action(e.next_action),
        do: Map.put(attrs, "next_action", e.next_action),
        else: attrs

    case CRM.update_enquiry(socket.assigns.current_scope, e.id, submitted) do
      {:ok, updated} ->
        notice =
          cond do
            String.trim(attrs["note"] || "") != "" -> t("Team note saved. No message sent.")
            updated == e -> t("No changes to save.")
            true -> t("Enquiry saved. No message sent.")
          end

        finish(assign(socket, :note_request, Ecto.UUID.generate()), {:ok, updated}, notice)

      {:error, error} ->
        {:noreply,
         socket
         |> assign(:form, to_form(attrs, as: :enquiry))
         |> put_flash(:error, message(error))}
    end
  end

  def handle_event("save", _, socket), do: {:noreply, refresh(socket)}

  def handle_event("draft", %{"enquiry" => attrs}, socket) do
    draft = Map.merge(socket.assigns.draft, attrs)
    {:noreply, assign(socket, draft: draft, form: to_form(draft, as: :enquiry))}
  end

  def handle_event("switch_customer", _, socket) do
    {:noreply, assign(socket, :new_customer, !socket.assigns.new_customer)}
  end

  def handle_event("create", %{"enquiry" => attrs}, %{assigns: %{live_action: :index}} = socket) do
    customer = if socket.assigns.new_customer, do: "new", else: attrs["contact_id"]
    draft = Map.merge(socket.assigns.draft, attrs)

    case CRM.create_enquiry(socket.assigns.current_scope, Map.put(attrs, "contact_id", customer)) do
      {:ok, e} ->
        path =
          if socket.assigns.booking and !e.pending_review,
            do: "/calendar/new?enquiry_id=#{e.id}",
            else: "/enquiries/#{e.id}"

        {:noreply, push_navigate(socket, to: path)}

      {:error, error} ->
        {:noreply,
         socket
         |> assign(draft: draft, form: to_form(draft, as: :enquiry))
         |> put_flash(:error, message(error))}
    end
  end

  defp finish(socket, {:ok, _}, text),
    do: {:noreply, socket |> clear_flash() |> put_flash(:info, text) |> refresh()}

  defp finish(socket, {:error, error}, _),
    do: {:noreply, put_flash(socket, :error, message(error))}

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} active="enquiries">
      <div class="crm stack">
        <%= cond do %>
          <% @live_action == :index -> %>
            <div class="page-head">
              <h1>{if @params["new"], do: t("New enquiry"), else: t("Enquiries")}</h1>
              <.link
                :if={@params["new"]}
                id="cancel-new-enquiry"
                navigate={if @booking, do: "/calendar/new", else: "/enquiries"}
              >{t("Cancel")}</.link>
              <.link :if={!@params["new"]} class="button primary" patch="/enquiries?new=1">{t(
                "New enquiry"
              )}</.link>
            </div>
            <section :if={@params["new"]} class="panel">
              <p :if={@listings == []}>
                {t("Publish a listing before adding an enquiry.")}
                <.link navigate="/listings">{t("Open listings")}</.link>
              </p>
              <.form
                :if={@listings != []}
                for={@form}
                id="new-enquiry"
                phx-change="draft"
                phx-submit="create"
                class="stack"
              >
                <div class="page-head">
                  <h2>{t("Customer")}</h2>
                  <button
                    :if={@people != []}
                    id="switch-customer"
                    type="button"
                    phx-click="switch_customer"
                  >
                    {if @new_customer, do: t("Choose a contact"), else: t("New contact")}
                  </button>
                </div>
                <%= if @new_customer do %>
                  <div id="new-customer" class="stack">
                    <div class="crm-fields">
                      <.input field={@form[:name]} label={t("Name")} required maxlength="100" />
                      <.input field={@form[:phone]} label={t("Phone")} type="tel" maxlength="40" />
                      <.input field={@form[:email]} label={t("Email")} type="email" maxlength="180" />
                    </div>
                    <small>{t("Enter a phone number or email address.")}</small>
                  </div>
                <% else %>
                  <.input
                    field={@form[:contact_id]}
                    type="select"
                    aria-label={t("Customer")}
                    options={@people}
                    prompt={t("Choose a contact")}
                    required
                  />
                <% end %>
                <div class="crm-fields">
                  <.input
                    field={@form[:listing_id]}
                    type="select"
                    label={t("Listing")}
                    options={@listings}
                    prompt={t("Choose a property")}
                    required
                  />
                  <.input
                    field={@form[:source]}
                    type="select"
                    label={t("Source")}
                    options={Enum.map(["Call", "Referral", "Walk-in", "WhatsApp"], &{source(&1), &1})}
                  />
                  <.input
                    :if={Scope.manager?(@current_scope)}
                    field={@form[:agent_id]}
                    type="select"
                    label={t("Assigned to")}
                    options={@agents}
                  />
                </div>
                <.preferences form={@form} />
                <.input
                  type="textarea"
                  field={@form[:message]}
                  label={t("Customer request")}
                  rows="2"
                  maxlength="2000"
                />
                <div>
                  <button class="primary" id="create-enquiry" phx-disable-with={t("Saving…")}>{if @booking,
                    do: t("Save enquiry and choose time"),
                    else: t("Create enquiry")}</button>
                </div>
              </.form>
            </section>
            <div :if={!@params["new"]} class="crm-tabs" aria-label={t("Filter by stage")}>
              <.link
                :for={status <- ["all" | CRM.stages()]}
                patch={"/enquiries?stage=#{status}"}
                aria-current={@filter == status && "true"}
                class={@filter == status && "selected"}
              >{label(status)}</.link>
            </div>
            <div
              id="enquiry-list"
              hidden={@params["new"] != nil}
              class="crm-list panel"
              phx-update="stream"
            >
              <div id="enquiry-empty" class="empty">{t("No enquiries at this stage.")}</div>
              <.link
                :for={{dom_id, e} <- @streams.enquiries}
                id={dom_id}
                class="crm-line"
                navigate={"/enquiries/#{e.id}"}
              >
                <div><strong>{e.contact.name}</strong><small>{e.listing_title}</small></div>
                <span class="badge">{if e.pending_review, do: t("Review match"), else: label(e.status)}</span>
                <span>{agent(@agents, e.agent_id)}</span>
                <div>
                  {CRM.display_action(e.next_action) || e.reason || t("No action due")}<small :if={
                    e.follow_up
                  }>{day(e.follow_up)}</small>
                </div>
              </.link>
            </div>
          <% !@e -> %>
            <.not_available />
          <% @match_summary -> %>
            <.comparison
              e={@e}
              form={@match_form}
              results={@streams.homes}
              collection={@collection}
              url={@collection_url}
              summary={@match_summary}
              preview={@params["preview"] == "1"}
            />
          <% true -> %>
            <div class="page-head">
              <div>
                <.link navigate="/enquiries" class="eyebrow">{t("Enquiries")} / {source(@e.source)}</.link>
                <h1>{@e.contact.name}</h1>
                <div class="row">
                  <span :if={@e.pending_review} class="badge">{t("Review match")}</span>
                  <span :if={!@editable || !Scope.manager?(@current_scope)}>{agent(
                    @agents,
                    @e.agent_id
                  )}</span>
                  <.link :if={!@e.pending_review} navigate={"/contacts/#{@e.contact_id}"}>{t(
                    "Contact history"
                  )}</.link>
                  <.link
                    :if={!@e.pending_review && !@editable}
                    id="enquiry-notes"
                    navigate={"/inbox?record=enquiry&id=#{@e.id}"}
                  >{t("Team notes")}</.link>
                </div>
              </div>
              <div :if={!@e.pending_review} class="actions">
                <.link
                  :if={@editable}
                  id="find-matches"
                  class={["button", !@listing && "primary"]}
                  patch={"/enquiries/#{@e.id}?matches=1"}
                >{if @collection, do: t("Shared shortlist"), else: t("Find matches")}</.link>
                <.link
                  :if={!@editable}
                  id="enquiry-handover"
                  class="button"
                  navigate={"/assistant?enquiry_id=#{@e.id}&tool=summary"}
                >{t("Handover")}</.link>
                <.link
                  :if={@editable && @listing}
                  id="book-viewing"
                  class={[
                    "button",
                    !@current_booking && (@e.status != "new" || @requested) && "primary"
                  ]}
                  navigate={"/calendar/new?enquiry_id=#{@e.id}"}
                >{cond do
                  @current_booking -> t("Book another")
                  @requested -> t("Review requested time")
                  true -> t("Book viewing")
                end}</.link>
                <.link
                  :if={@current_booking}
                  id="open-viewing"
                  class="button primary"
                  navigate={"/calendar/#{@current_booking.id}"}
                >{t("Open viewing")}</.link>
                <.link
                  :if={@e.status == "won" && @e.transaction == "rent" && !@e.tenancy_id}
                  id="convert-rental"
                  class="button primary"
                  navigate={"/convert/#{@e.id}"}
                >{t("Review tenancy")}</.link>
                <.link
                  :if={@e.tenancy_id}
                  class="button primary"
                  navigate={"/rentals/#{@e.tenancy_id}"}
                >{t("Open tenancy")}</.link>
              </div>
            </div>
            <div class="crm-detail">
              <div class="stack">
                <section class="panel" id="customer-enquiry">
                  <div class="page-head">
                    <h2>{@e.listing_title}</h2>
                    <.link :if={@listing} href={"/homes/#{@e.listing_id}"}>{t("Public listing")}</.link>
                    <span :if={!@listing} class="badge danger">{t("Off market")}</span>
                  </div>
                  <.contact_links contact={@e.contact} />
                  <.customer_request :if={@e.message} message={@e.message} />
                  <p :if={@requested && @editable}>{t("Requested viewing")} · {time(@requested)}</p>
                  <.needs :if={!@editable} e={@e} />
                  <div :if={@editable} class="row enquiry-reply">
                    <.link
                      id="enquiry-assistant"
                      class={["button", @e.status == "new" && !@requested && "primary"]}
                      navigate={"/assistant?enquiry_id=#{@e.id}&tool=reply"}
                    ><.icon name="hero-arrow-uturn-left" />{t("Draft reply")}</.link>
                    <small>{t("Copy the reply and send it from your own app.")}</small>
                  </div>
                </section>
                <section :if={@e.pending_review} class="panel" id="review-contact">
                  <h2>{t("Possible duplicate")}</h2>
                  <p>
                    {t(
                      "Compare the phone number and email before linking this request to an existing contact. Their saved details take priority."
                    )}
                  </p>
                  <p :if={@matches == []}>
                    {t("Ask a manager to check possible matches assigned to another agent.")}
                  </p>
                  <div :for={c <- @matches} class="crm-entry">
                    <strong>{c.name}</strong>
                    <p>{c.phone} {c.email}</p>
                    <button
                      phx-click="review"
                      phx-value-target={c.id}
                      class="primary"
                      data-confirm={t("Link this enquiry to the selected contact?")}
                    >{t("Merge with %{name}", name: c.name)}</button>
                  </div>
                  <button
                    phx-click="review"
                    phx-value-target="separate"
                    data-confirm={t("Confirm these are different people?")}
                  >{t("Keep separate")}</button>
                </section>
                <section :if={@editable} class="panel" id="enquiry-internal">
                  <div class="page-head">
                    <h2 id="internal-heading">
                      <.icon name="hero-lock-closed" />{t("Internal update")}
                    </h2>
                    <.link id="enquiry-notes" navigate={"/inbox?record=enquiry&id=#{@e.id}"}>{t(
                      "Team notes"
                    )}</.link>
                  </div>
                  <.form
                    for={@form}
                    id="enquiry-update"
                    class="stack"
                    phx-submit="save"
                    aria-labelledby="internal-heading"
                  >
                    <div class="crm-fields">
                      <.input
                        field={@form[:status]}
                        label={t("Stage")}
                        type="select"
                        options={options(CRM.stages())}
                      />
                      <.input
                        :if={Scope.manager?(@current_scope)}
                        field={@form[:agent_id]}
                        label={t("Assigned to")}
                        type="select"
                        options={@agents}
                      />
                    </div>
                    <div class="crm-fields">
                      <.input field={@form[:next_action]} label={t("Next task")} maxlength="200" />
                      <.input field={@form[:follow_up]} type="date" label={t("Follow-up date")} />
                    </div>
                    <.preferences form={@form} />
                    <.input
                      field={@form[:reason]}
                      label={t("Closing reason (required)")}
                      maxlength="500"
                    />
                    <.input
                      :if={@e.transaction == "sale"}
                      field={@form[:agreed_value]}
                      label={t("Agreed sale value (RM, required)")}
                      type="number"
                      step="0.01"
                      min="0.01"
                    />
                    <div id="enquiry-note">
                      <input type="hidden" name="enquiry[note_request]" value={@note_request} />
                      <.input
                        id={"enquiry-note-#{@note_request}"}
                        field={@form[:note]}
                        label={t("Team note")}
                        placeholder={t("What should a colleague know?")}
                        type="textarea"
                        maxlength="1500"
                        rows="2"
                      />
                    </div>
                    <div class="row">
                      <button id="save-enquiry" phx-disable-with={t("Saving…")}>{t(
                        "Save internal update"
                      )}</button>
                      <small>{t("Only your team can see these changes.")}</small>
                    </div>
                  </.form>
                </section>
                <section :if={@e.status in ["won", "lost"]} class="panel">
                  <h2>
                    {if @e.agreed_value,
                      do:
                        t("%{status} at %{price}",
                          status: label(@e.status),
                          price: Money.format(@e.agreed_value)
                        ),
                      else: label(@e.status)}
                  </h2>
                  <p>{@e.reason}</p>
                  <.link
                    :if={@e.status == "won" && (@e.transaction == "sale" || @e.tenancy_id)}
                    id="enquiry-commission"
                    navigate={"/commissions?enquiry_id=#{@e.id}"}
                  >{t("View commission")}</.link>
                </section>
              </div>
              <div class="stack">
                <.bookings bookings={@bookings} />
                <.history items={@events} names={@history_names} />
              </div>
            </div>
        <% end %>
      </div>
    </Layouts.app>
    """
  end
end
