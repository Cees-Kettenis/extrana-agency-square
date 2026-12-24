defmodule SquareWeb.ContactLive do
  use SquareWeb, :live_view
  import SquareWeb.CRMComponents
  alias Square.{Communications, CRM, Inventory, Rentals, Scope, Tasks, Viewings}

  def handle_params(params, _uri, socket) do
    {:noreply,
     socket
     |> assign(
       params: params,
       page_title: t("Contacts")
     )
     |> refresh()}
  end

  def refresh(%{assigns: %{live_action: :index, current_scope: s, params: p}} = socket) do
    socket = assign(socket, :agents, agents(s))
    role = if p["role"] in CRM.roles(), do: p["role"], else: "all"
    locked_roles = if p["from"] in ["owners", "listing"], do: ["owner"], else: []
    people = CRM.directory(s) |> Enum.filter(&(role == "all" or role in &1.roles))
    selected = Enum.filter(CRM.roles(), &(&1 == role or &1 in locked_roles))
    data = %{"agent_id" => s.actor_id, "roles" => selected}

    socket
    |> assign(
      person: nil,
      filter: role,
      locked_roles: locked_roles,
      page_title:
        cond do
          !p["new"] -> t("Contacts")
          locked_roles != [] -> t("Add property owner")
          true -> t("New contact")
        end,
      form: to_form(data, as: :contact)
    )
    |> stream(:people, people, reset: true)
  end

  def refresh(%{assigns: %{current_scope: s, params: p}} = socket) do
    socket = assign(socket, agents: agents(s), history_names: Scope.names(s))

    case CRM.assigned_contact(s, p["id"]) do
      nil ->
        assign(socket, person: nil, locked_roles: [])

      c ->
        can_edit = Scope.allowed?(s, c.agent_id)

        data = %{
          "agent_id" => c.agent_id,
          "name" => c.name,
          "email" => c.email,
          "phone" => c.phone,
          "roles" => c.roles
        }

        prospect = %{
          "owner_stage" => c.owner_stage,
          "follow_up" => c.follow_up,
          "next_action" => c.next_action
        }

        assign(socket,
          person: c,
          locked_roles: c.roles,
          can_edit: can_edit,
          page_title: c.name,
          form: to_form(data, as: :contact),
          prospect: to_form(prospect, as: :owner),
          deals: CRM.for_contact(s, c.id),
          bookings: Viewings.for_contact(s, c.id),
          rentals: Rentals.for_contact(s, c.id),
          listings: Inventory.for_owner(s, c.id),
          tasks: Tasks.for_contact(s, c.id),
          messages: Communications.for_contact(s, c.id),
          events: CRM.contact_history(s, c.id)
        )
    end
  end

  def handle_event("save", %{"contact" => attrs}, socket) do
    %{current_scope: s, params: p, locked_roles: locked_roles} = socket.assigns
    roles = Enum.filter(CRM.roles(), &(&1 in locked_roles or attrs["role_" <> &1] == "true"))
    attrs = Map.put(attrs, "roles", roles)

    result =
      if p["id"], do: CRM.update_contact(s, p["id"], attrs), else: CRM.create_contact(s, attrs)

    case result do
      {:ok, person} ->
        next =
          case {p["id"], p["from"]} do
            {nil, "enquiry"} ->
              push_navigate(clear_flash(socket), to: "/enquiries?new=1&contact_id=#{person.id}")

            {nil, "listing"} ->
              push_navigate(clear_flash(socket), to: "/listings/new?owner_id=#{person.id}")

            _ ->
              push_patch(clear_flash(socket), to: "/contacts/#{person.id}")
          end

        {:noreply, next}

      {:error, error} ->
        {:noreply,
         socket
         |> assign(
           :form,
           to_form(
             Map.put(
               attrs,
               "conflict",
               String.starts_with?(
                 message(error),
                 t("This phone or email already appears on another record.")
               )
             ),
             as: :contact
           )
         )
         |> put_flash(:error, message(error))}
    end
  end

  def handle_event("owner", %{"owner" => attrs}, socket) do
    case CRM.update_owner(socket.assigns.current_scope, socket.assigns.params["id"], attrs) do
      {:ok, _} ->
        {:noreply,
         socket |> clear_flash() |> put_flash(:info, t("Owner pipeline updated")) |> refresh()}

      {:error, error} ->
        {:noreply,
         socket
         |> assign(:prospect, to_form(attrs, as: :owner))
         |> put_flash(:error, message(error))}
    end
  end

  defp cancel_path(%{"from" => "enquiry"}, _), do: "/enquiries?new=1"
  defp cancel_path(%{"from" => "listing"}, _), do: "/listings/new"
  defp cancel_path(%{"from" => "owners", "stage" => stage}, _), do: ~p"/owners?stage=#{stage}"
  defp cancel_path(_, "all"), do: "/contacts"
  defp cancel_path(_, role), do: ~p"/contacts?role=#{role}"

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} active="contacts">
      <div class="crm stack">
        <%= cond do %>
          <% @live_action == :index -> %>
            <div class="page-head">
              <h1>{@page_title}</h1>
              <.link :if={@params["new"]} id="cancel-contact" navigate={cancel_path(@params, @filter)}>{t(
                "Cancel"
              )}</.link>
              <.link
                :if={!@params["new"]}
                id="new-contact"
                class="button primary"
                patch={
                  if @filter == "all",
                    do: "/contacts?new=1",
                    else: ~p"/contacts?new=1&role=#{@filter}"
                }
              >{t("New contact")}</.link>
            </div>
            <.editor
              :if={@params["new"]}
              form={@form}
              scope={@current_scope}
              agents={@agents}
              origin={@params["from"]}
              locked_roles={@locked_roles}
            />
            <div :if={!@params["new"]} class="crm-tabs" aria-label={t("Filter by role")}>
              <.link
                :for={role <- ["all" | CRM.roles()]}
                patch={"/contacts?role=#{role}"}
                aria-current={@filter == role && "true"}
                class={@filter == role && "selected"}
              >{label(role)}</.link>
            </div>
            <div
              id="contact-list"
              hidden={@params["new"] != nil}
              class="panel crm-list"
              phx-update="stream"
            >
              <div id="contact-empty" class="empty">{t("No contacts with this role.")}</div>
              <.link
                :for={{dom_id, c} <- @streams.people}
                id={dom_id}
                class="crm-line"
                navigate={"/contacts/#{c.id}"}
              >
                <strong>{c.name}</strong>
                <div><span :for={role <- c.roles} class="badge">{label(role)}</span></div>
                <span class="contact-agent">{t("Assigned to %{agent}",
                  agent: agent(@agents, c.agent_id)
                )}</span>
                <div class="contact-address">
                  <span :if={c.phone}>{c.phone}</span><small :if={c.email}>{c.email}</small>
                </div>
              </.link>
            </div>
          <% !@person -> %>
            <.not_available />
          <% @params["edit"] && @can_edit -> %>
            <div class="page-head">
              <h1>{t("Edit contact")}</h1>
              <.link id="cancel-contact" patch={"/contacts/#{@person.id}"}>{t("Cancel")}</.link>
            </div>
            <.editor
              form={@form}
              scope={@current_scope}
              agents={@agents}
              origin={nil}
              locked_roles={@locked_roles}
            />
          <% true -> %>
            <div class="page-head">
              <div>
                <.link class="eyebrow" navigate="/contacts">{t("Contacts")}</.link>
                <h1>{@person.name}</h1>
                <div class="row">
                  <span :for={role <- @person.roles} class="badge">{label(role)}</span>
                  {t("Assigned to %{agent}", agent: agent(@agents, @person.agent_id))}
                </div>
              </div>
              <div class="actions">
                <.link :if={@can_edit} class="button" patch={"/contacts/#{@person.id}?edit=1"}>{t(
                  "Edit contact"
                )}</.link>
                <.link
                  :if={@can_edit}
                  id="contact-marketing"
                  class="button"
                  navigate={"/messages?contact_id=#{@person.id}"}
                >{t("Create marketing message")}</.link>
                <.link class="button primary" navigate={"/enquiries?new=1&contact_id=#{@person.id}"}>{t(
                  "New enquiry"
                )}</.link>
              </div>
            </div>
            <div class="crm-detail">
              <div class="stack">
                <section class="panel stack">
                  <.contact_links contact={@person} />
                  <div :if={@can_edit} class="row">
                    <.link
                      :if={Enum.any?(@person.roles, &(&1 in ["owner", "tenant"]))}
                      id="portal-access"
                      class="button"
                      navigate={"/access/#{@person.id}"}
                    >{t("Portal access")}</.link>
                    <.link id="contact-notes" navigate={"/inbox?record=contact&id=#{@person.id}"}>{t(
                      "Team notes"
                    )}</.link>
                  </div>
                </section>
                <section :if={@person.owner_stage && @can_edit} class="panel">
                  <div class="page-head">
                    <h2>{t("Owner conversation")}</h2>
                    <.link
                      :if={@person.owner_stage == "secured"}
                      class="button primary"
                      id="owner-listing"
                      navigate={"/listings/new?owner_id=#{@person.id}"}
                    >{t("Create draft listing")}</.link>
                  </div>
                  <.form for={@prospect} id="owner-update" phx-submit="owner" class="stack">
                    <div class="crm-fields">
                      <.input
                        field={@prospect[:owner_stage]}
                        type="select"
                        label={t("Owner stage")}
                        options={options(CRM.owner_stages())}
                      />
                      <.input field={@prospect[:follow_up]} type="date" label={t("Follow-up date")} />
                    </div>
                    <.input field={@prospect[:next_action]} label={t("Next action")} maxlength="200" />
                    <.input
                      type="textarea"
                      field={@prospect[:note]}
                      label={t("Conversation notes")}
                      rows="2"
                      maxlength="2000"
                    />
                    <div><button class="primary">{t("Save conversation")}</button></div>
                  </.form>
                </section>
                <section :if={@listings != [] || @rentals != []} class="panel">
                  <h2>{t("Properties and tenancies")}</h2>
                  <.link
                    :if={@can_edit && "owner" in @person.roles}
                    id="statement-link"
                    navigate={"/statements/#{@person.id}"}
                  >{t("View rent statement →")}</.link>
                  <div :for={listing <- @listings} class="crm-entry">
                    <.link navigate={"/listings/#{listing.id}"}>{listing.title}</.link>
                    · {t("Listing")}
                  </div>
                  <div :for={rental <- @rentals} class="crm-entry">
                    <.link navigate={"/rentals/#{rental.id}"}>{rental.title}</.link> · {t("Tenancy")}
                  </div>
                </section>
                <section :if={@deals != []} class="panel">
                  <h2>{t("Enquiries and preferences")}</h2>
                  <div :for={e <- @deals} class="crm-entry">
                    <.link navigate={"/enquiries/#{e.id}"}>{e.listing_title}</.link>
                    <span class="badge">{label(e.status)}</span>
                    <p>
                      {CRM.display_action(e.next_action) || e.reason} {if e.follow_up,
                        do: " · " <> day(e.follow_up)}
                    </p>
                    <.needs e={e} />
                  </div>
                </section>
                <.bookings bookings={@bookings} />
              </div>
              <div class="stack">
                <section :if={@tasks != []} class="panel">
                  <h2>{t("Tasks")}</h2>
                  <div :for={task <- @tasks} class="crm-entry">
                    <.link navigate={task.path}>{Tasks.display_title(task)}</.link>
                    <span class="badge">{label(task.status)}</span>
                    <small>{agent(@agents, task.agent_id)} · {day(task.due_on)}</small>
                  </div>
                </section>
                <section :if={@messages != []} class="panel">
                  <div class="page-head">
                    <h2>{t("Simulated messages")}</h2>
                    <.link :if={@can_edit} navigate={"/messages?tab=outbox&contact_id=#{@person.id}"}>{t(
                      "Outbox"
                    )}</.link>
                  </div>
                  <div :for={m <- @messages} class="crm-entry">
                    <strong>{label(m.status)}</strong>
                    · {time(m.due_at)}
                    <p>{m.body}</p>
                    <small :if={m.reason}>{Communications.display_reason(m.reason)}</small>
                    <blockquote :if={m.reply}>{t("Simulated reply")} · {m.reply}</blockquote>
                  </div>
                </section>
                <.history items={@events} names={@history_names} />
              </div>
            </div>
        <% end %>
      </div>
    </Layouts.app>
    """
  end

  defp editor(assigns) do
    ~H"""
    <.form for={@form} id="contact-editor" phx-submit="save" class="panel stack">
      <div class="crm-fields">
        <.input field={@form[:name]} label={t("Full name")} maxlength="100" required />
        <.input
          :if={Scope.manager?(@scope)}
          field={@form[:agent_id]}
          type="select"
          label={t("Assigned to")}
          options={@agents}
        />
        <.input
          field={@form[:phone]}
          label={t("Phone")}
          type="tel"
          maxlength="40"
          aria-describedby="contact-method-help"
        />
        <.input
          field={@form[:email]}
          label={t("Email")}
          type="email"
          maxlength="180"
          aria-describedby="contact-method-help"
        />
      </div>
      <small id="contact-method-help">{t("Enter a phone number or email address.")}</small>
      <fieldset class="crm-roles">
        <legend>
          {if @locked_roles == [], do: t("Choose at least one role."), else: t("Roles")}
        </legend>
        <.input
          :for={role <- CRM.roles()}
          type="checkbox"
          name={"contact[role_#{role}]"}
          id={"role-#{role}"}
          label={label(role)}
          value={role}
          checked={role in (@form[:roles].value || [])}
          disabled={role in @locked_roles}
        />
      </fieldset>
      <.input
        :if={@form[:conflict].value}
        type="checkbox"
        field={@form[:distinct]}
        label={t("I checked the matching details and this is a different person.")}
      />
      <div>
        <button id="save-contact" class="primary" phx-disable-with={t("Saving…")}>{Map.get(
          %{"enquiry" => t("Continue to enquiry"), "listing" => t("Continue to listing")},
          @origin,
          t("Save contact")
        )}</button>
      </div>
    </.form>
    """
  end
end
