defmodule SquareWeb.MaintenanceLive do
  use SquareWeb, :live_view
  alias Square.{Activity, Clock, CRM, Dashboard, Maintenance, Money, Scope}

  alias SquareWeb.MaintenanceUploads, as: Uploads
  import SquareWeb.MaintenanceComponents

  def mount(_, _, socket) do
    {:ok,
     socket
     |> Uploads.prepare([:issue, :completion, :invoice])
     |> assign(page_title: t("Maintenance"))}
  end

  def handle_params(params, _, socket) do
    {:noreply, socket |> assign(params: params, repair: nil, error: nil, form: nil) |> refresh()}
  end

  def refresh(socket) do
    %{current_scope: s, params: p, live_action: action} = socket.assigns
    socket = assign(socket, names: Scope.names(s), today: Clock.today(s))

    case action do
      :index ->
        properties = Maintenance.properties(s)
        id = Dashboard.id(p["property_id"])
        records = Maintenance.list(s, id)
        selected = Enum.find(properties, &(&1.id == id))
        property_id = if selected, do: id, else: Map.get(List.first(properties) || %{}, :id)

        socket
        |> assign(
          properties: Enum.map(properties, &{&1.name, &1.id}),
          selected: selected,
          filtered: id,
          empty: records == [],
          form: socket.assigns.form || to_form(%{"property_id" => property_id}, as: :repair)
        )
        |> stream(:repairs, records, reset: true)

      :show ->
        case Maintenance.get(s, p["id"]) do
          nil ->
            assign(socket, repair: nil, page_title: t("Request unavailable"), form: nil)

          r ->
            current = socket.assigns.repair
            form = if current && current.revision == r.revision, do: socket.assigns.form
            current_owner = Maintenance.current_owner?(r)
            agents = Scope.agents(s)

            socket
            |> assign(
              repair: r,
              current_owner: current_owner,
              can_share: current_owner && Maintenance.owner_access?(s, r),
              tenant: r.tenant_id && CRM.assigned_contact(s, r.tenant_id),
              owner: current_owner && CRM.assigned_contact(s, r.owner_id),
              can_assign: Scope.manager?(s) && !Maintenance.closed?(r) && length(agents) > 1,
              page_title: t("Maintenance · %{property}", property: r.property),
              agents: Enum.map(agents, &{&1.name, &1.id}),
              form: form || defaults(r, Clock.today(s))
            )
            |> stream(:events, Activity.list(s, "repair", r.id), reset: true)
        end
    end
  end

  defp defaults(r, today) do
    to_form(
      %{
        "contractor" => r.contractor,
        "quote" => Money.input(r.quote),
        "work" => r.work,
        "invoice_amount" => Money.input(r.quote),
        "scheduled_on" => Date.to_iso8601(Enum.max([r.scheduled_on || today, today], Date)),
        "agent_id" => r.agent_id
      },
      as: :repair
    )
  end

  def handle_event("draft", %{"repair" => params}, %{assigns: %{form: %{} = form}} = socket)
      when is_map(params) do
    {:noreply, assign(socket, form: to_form(Map.merge(form.params, params), as: :repair))}
  end

  def handle_event("remove-photo", %{"ref" => ref}, socket),
    do: {:noreply, Uploads.remove(socket, ref)}

  def handle_event("create", %{"repair" => p}, %{assigns: %{live_action: :index}} = socket)
      when is_map(p) do
    s = socket.assigns.current_scope

    case Uploads.submit(socket, [:issue], &Maintenance.report(s, p, &1)) do
      {:ok, r} -> {:noreply, push_navigate(socket, to: "/maintenance/#{r.id}")}
      {:error, error} -> {:noreply, assign(socket, error: error)}
    end
  end

  def handle_event(
        "save",
        %{"command" => command, "revision" => revision, "repair" => p},
        %{assigns: %{repair: %{id: id}, current_scope: s}} = socket
      )
      when is_map(p) do
    uploads = if command == "complete", do: [:completion, :invoice], else: []

    case Uploads.submit(socket, uploads, &Maintenance.change(s, id, revision, command, p, &1)) do
      {:ok, _} -> {:noreply, socket |> assign(error: nil) |> refresh()}
      {:error, error} -> {:noreply, socket |> assign(error: error) |> refresh()}
    end
  end

  def handle_event(_, _, socket), do: {:noreply, refresh(socket)}

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} active="maintenance">
      <div class="stack repairs">
        <%= cond do %>
          <% @live_action == :index -> %>
            <.index {assigns} />
          <% @repair -> %>
            <.repair_details {assigns} r={@repair} />
          <% true -> %>
            <h1>{t("Request unavailable")}</h1>
            <.link navigate="/maintenance">{t("Return to maintenance")}</.link>
        <% end %>
      </div>
    </Layouts.app>
    """
  end

  defp index(assigns) do
    ~H"""
    <div class="page-head">
      <h1>
        {if @selected,
          do: t("Repairs at %{property}", property: @selected.name),
          else: t("Maintenance")}
      </h1>
      <.link :if={@filtered} patch="/maintenance">{t("All properties")}</.link>
    </div>
    <div :if={@properties == [] && @empty} class="empty panel">
      {t("Add a property before reporting a repair.")}
      <.link navigate="/listings/new">{t("Add property")}</.link>
    </div>
    <details :if={@properties != []} id="new-repair" class="panel" open={@empty || !is_nil(@error)}>
      <summary>{t("Report a problem")}</summary>
      <.form id="repair-report" for={@form} class="stack" phx-change="draft" phx-submit="create">
        <.input
          field={@form[:property_id]}
          type="select"
          label={t("Property")}
          options={@properties}
          required
        />
        <.input
          field={@form[:issue]}
          label={t("What needs fixing?")}
          type="textarea"
          maxlength="1000"
          rows="3"
          required
        />
        <.photo_input upload={@uploads.issue} label={t("Photo of the problem")} />
        <p class="muted">{t("The owner can see the description and photo.")}</p>
        <p :if={@error} role="alert" class="error">{ui_text(@error)}</p>
        <div>
          <button class="primary" phx-disable-with={t("Saving…")}>{t("Create request")}</button>
        </div>
      </.form>
    </details>
    <p :if={@empty && @properties != []} id="no-repairs" class="empty">{t("No repairs reported.")}</p>
    <div class="panel records repair-list" id="repair-list" phx-update="stream">
      <.link :for={{id, r} <- @streams.repairs} id={id} navigate={"/maintenance/#{r.id}"}>
        <div>
          <strong>{r.property}</strong>
          <p>{String.slice(r.issue, 0, 112)}</p>
          <small class="muted">{@names[r.agent_id]} · {timestamp(r.reported_at)}</small>
        </div>
        <div class="repair-next">
          <span class="badge">{label(r.status)}</span>
          <small :if={r.status == "scheduled"}>{date(r.scheduled_on)}</small>
          <small :if={r.invoice_amount}>{Money.format(r.invoice_amount)}</small>
          <strong>{ui_text(Maintenance.action(r.status))} →</strong>
        </div>
      </.link>
    </div>
    """
  end

  defp repair_details(assigns) do
    ~H"""
    <.link navigate="/maintenance">← {t("Maintenance")}</.link>
    <div class="page-head">
      <h1>{@r.property}</h1>
      <span class="badge">{label(@r.status)}</span>
    </div>
    <div class="repair-columns">
      <section class="panel stack">
        <.details r={@r} />
        <div class="row">
          <span :if={!@can_assign}>{t("Assigned to %{agent}", agent: @names[@r.agent_id])}</span>
          <span :if={@tenant}>{t("Reported by")}
          <.link navigate={"/contacts/#{@tenant.id}"}>{@tenant.name}</.link></span>
          <span :if={@owner}>{t("Owner")} ·
          <.link navigate={"/contacts/#{@owner.id}"}>{@owner.name}</.link></span>
          <.link :if={Scope.manager?(@current_scope)} navigate={"/properties/#{@r.property_id}"}>{t(
            "Property history"
          )}</.link>
        </div>
        <.form
          :if={@can_assign}
          id="repair-assign"
          for={@form}
          phx-submit="save"
          phx-value-command="assign"
          phx-value-revision={@r.revision}
          class="actions"
        >
          <.input
            field={@form[:agent_id]}
            type="select"
            label={t("Assigned to")}
            options={@agents}
            required
          />
          <button>{t("Reassign")}</button>
        </.form>
      </section>
      <section :if={!Maintenance.closed?(@r)} class="panel stack">
        <p :if={@error} role="alert" class="error">{ui_text(@error)}</p>
        <p :if={!@current_owner} role="alert">
          {t("The property changed hands. Cancel this request and check with the new owner.")}
        </p>
        <.quote_form :if={@current_owner && @r.status in ["new", "declined"]} r={@r} form={@form} />
        <div :if={@can_share} class="stack">
          <h2>{t("Share the quote")}</h2>
          <p>{t("The owner can approve or request changes through their private link.")}</p>
          <div>
            <.link navigate={"/access/#{@r.owner_id}"} id="owner-access" class="button primary">{t(
              "Get owner link"
            )}</.link>
          </div>
        </div>
        <div :if={@current_owner && @r.status == "quoted" && !@can_share}>
          <h2>{t("Ask a manager to share the quote")}</h2>
          <p>
            {t("The owner can approve %{amount} or request changes in their private portal.",
              amount: Money.format(@r.quote)
            )}
          </p>
        </div>
        <.schedule :if={@current_owner && @r.status == "approved"} r={@r} form={@form} today={@today} />
        <%= if @current_owner && @r.status == "scheduled" do %>
          <p :if={Date.after?(@r.scheduled_on, @today)}>
            {t("Record the invoice here on or after the repair date.")}
          </p>
          <.form
            :if={!Date.after?(@r.scheduled_on, @today)}
            id="repair-complete"
            for={@form}
            phx-submit="save"
            phx-change="draft"
            phx-value-command="complete"
            phx-value-revision={@r.revision}
            class="stack"
          >
            <h2>{t("Record completion")}</h2>
            <div class="grid">
              <.input
                field={@form[:invoice_ref]}
                label={t("Invoice number")}
                required
                maxlength="120"
              />
              <.input
                field={@form[:invoice_amount]}
                type="number"
                min="0.01"
                step="0.01"
                label={t("Actual cost (RM)")}
                required
              />
            </div>
            <.photo_input upload={@uploads.completion} label={t("Finished work")} />
            <.photo_input upload={@uploads.invoice} label={t("Invoice photo")} />
            <p class="muted">{t("The owner can see both photos. Tenants only see finished work.")}</p>
            <div>
              <button class="primary" phx-disable-with={t("Saving…")}>{t(
                "Complete and record expense"
              )}</button>
            </div>
          </.form>
          <details>
            <summary>{t("Change repair date")}</summary><.schedule r={@r} form={@form} today={@today} />
          </details>
        <% end %>
        <details :if={@current_owner && @r.status in ["quoted", "approved", "scheduled"]}>
          <summary>{t("Replace quote")}</summary>
          <p>{t("A new quote cancels the current date and requires fresh owner approval.")}</p>
          <.quote_form r={@r} form={@form} />
        </details>
        <details>
          <summary>{t("Cancel request")}</summary>
          <.form
            for={@form}
            id="repair-cancel"
            phx-submit="save"
            phx-value-command="cancel"
            phx-value-revision={@r.revision}
            class="stack"
          >
            <.input
              field={@form[:cancel_reason]}
              label={t("Reason for the owner")}
              required
              maxlength="500"
            />
            <div>
              <button class="danger" data-confirm={t("Cancel this repair?")}>{t("Cancel repair")}</button>
            </div>
          </.form>
        </details>
      </section>
    </div>
    <section class="panel">
      <h2>{t("History")}</h2>
      <div class="records" id="repair-history" phx-update="stream">
        <div :for={{id, event} <- @streams.events} id={id}>
          <small>{timestamp(event.at)} · {if String.starts_with?(event.action, ["Owner ", "Tenant "]),
            do: t("Private portal"),
            else: @names[event.actor_id]}</small>
          <strong>{Activity.display_action(event.action)}</strong>
          <span>{Activity.display_detail(event)}</span>
        </div>
      </div>
    </section>
    """
  end

  defp quote_form(assigns) do
    ~H"""
    <.form
      id="repair-quote"
      for={@form}
      phx-submit="save"
      phx-change="draft"
      phx-value-command="quote"
      phx-value-revision={@r.revision}
      class="stack"
    >
      <h2>{if @r.status == "new", do: t("Contractor quote"), else: t("Revised quote")}</h2>
      <.input field={@form[:contractor]} label={t("Contractor")} maxlength="120" required />
      <.input
        field={@form[:work]}
        label={t("Work included")}
        type="textarea"
        rows="3"
        maxlength="1000"
        required
      />
      <.input
        field={@form[:quote]}
        label={t("Total (RM)")}
        type="number"
        min="0.01"
        step="0.01"
        required
      />
      <div>
        <button class="primary" phx-disable-with={t("Saving…")}>{t("Save quote for review")}</button>
      </div>
    </.form>
    """
  end

  defp schedule(assigns) do
    ~H"""
    <.form
      id="repair-schedule"
      for={@form}
      phx-submit="save"
      phx-value-command="schedule"
      phx-value-revision={@r.revision}
      class="stack"
    >
      <.input
        field={@form[:scheduled_on]}
        label={t("Repair date")}
        type="date"
        min={Date.to_iso8601(@today)}
        required
      />
      <div><button class="primary">{t("Schedule repair")}</button></div>
    </.form>
    """
  end
end
