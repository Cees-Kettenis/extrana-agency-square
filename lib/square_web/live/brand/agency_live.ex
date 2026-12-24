defmodule SquareWeb.AgencyLive do
  use SquareWeb, :live_view
  alias Square.{Brand, Clock, Dashboard, Money}

  def mount(_, _, socket) do
    {:ok,
     socket
     |> assign(page_title: t("Agency"))
     |> allow_upload(:logo, accept: ~w(.png .jpg .jpeg), max_entries: 1, max_file_size: 2_000_000)}
  end

  def handle_params(params, _, socket) do
    tab = if params["tab"] in ["agents", "subscription"], do: params["tab"], else: "website"

    {:noreply,
     socket
     |> clear_upload()
     |> assign(
       tab: tab,
       member_id: Dashboard.id(params["member"]),
       invoice_id: Dashboard.id(params["invoice"])
     )
     |> reset_forms()}
  end

  defp reset_forms(socket) do
    socket |> assign(error: nil, editing: false) |> refresh()
  end

  defp clear_upload(socket) do
    Enum.reduce(socket.assigns.uploads.logo.entries, socket, fn entry, acc ->
      cancel_upload(acc, :logo, entry.ref)
    end)
  end

  def refresh(socket) do
    %{current_scope: s, member_id: member_id, invoice_id: invoice_id} = socket.assigns

    case Brand.details(s) do
      nil ->
        redirect(socket, to: "/today")

      data ->
        today = Clock.today(s)
        member = Enum.find(data.staff, &(&1.id == member_id))
        invoice = Enum.find(data.invoices, &(&1.id == invoice_id))
        trial = data.subscription.trial_until
        current_trial = trial && !Date.after?(today, trial)

        socket
        |> assign(
          profile: data.profile,
          logo: Brand.logo_path(data.profile),
          configured_host: URI.parse(SquareWeb.Endpoint.url()).host,
          member: member,
          invoice: invoice,
          sub: data.subscription,
          today: today,
          current_trial: current_trial,
          invoices_empty: data.invoices == [],
          first_on: Brand.next_start(s, data.subscription, List.first(data.invoices)),
          unpaid: Enum.sum_by(data.invoices, fn i -> if i.paid_on, do: 0, else: i.amount end)
        )
        |> forms()
        |> stream(:staff, data.staff, reset: true)
        |> stream(:invoices, data.invoices, reset: true)
    end
  end

  defp forms(%{assigns: %{editing: true}} = socket), do: socket

  defp forms(socket) do
    a = socket.assigns

    assign(socket,
      site_form: to_form(Ecto.Changeset.change(a.profile), as: :site),
      agent_form: if(a.member, do: to_form(Ecto.Changeset.change(a.member), as: :agent)),
      subscription_form: to_form(%{}, as: :subscription),
      correction_form: to_form(%{}, as: :correction),
      payment_form: to_form(%{"paid_on" => a.today}, as: :payment)
    )
  end

  def handle_event("preview", %{"site" => params}, socket) when is_map(params) do
    preview = Map.filter(params, fn {_, value} -> is_binary(value) end)
    {:noreply, assign(socket, editing: true, site_form: to_form(preview, as: :site), error: nil)}
  end

  def handle_event("remove-pending", _, socket), do: {:noreply, clear_upload(socket)}

  def handle_event("site", %{"site" => attrs}, socket) when is_map(attrs) do
    s = socket.assigns.current_scope

    case uploaded_entries(socket, :logo) do
      {[], []} ->
        result(socket, Brand.update_site(s, attrs), t("Website saved."))

      {[_], []} ->
        [path] =
          consume_uploaded_entries(socket, :logo, fn %{path: path}, _ -> {:postpone, path} end)

        case Brand.update_site(s, attrs, path) do
          {:ok, _} = saved ->
            consume_uploaded_entries(socket, :logo, fn _, _ -> {:ok, :saved} end)
            result(socket, saved, t("Website saved."))

          error ->
            result(socket, error, "")
        end

      _ ->
        {:noreply, assign(socket, error: t("Check the logo or wait for the upload to finish."))}
    end
  end

  def handle_event("remove-logo", _, socket) do
    case Brand.update_site(socket.assigns.current_scope, %{}, :remove) do
      {:ok, _} -> {:noreply, socket |> refresh() |> put_flash(:info, t("Logo removed."))}
      error -> result(socket, error, "")
    end
  end

  def handle_event("publish", %{"agent" => params}, socket) when is_map(params),
    do: set_agent(socket, params)

  def handle_event("hide", _, socket), do: set_agent(socket, :hide)

  def handle_event("trial", _, socket),
    do: result(socket, Brand.start_trial(socket.assigns.current_scope), t("Trial started."))

  def handle_event("start", %{"subscription" => params}, socket) when is_map(params),
    do:
      result(
        socket,
        Brand.start_subscription(socket.assigns.current_scope, params["fee"]),
        t("Monthly tracking started.")
      )

  def handle_event("cancel", _, socket),
    do:
      result(
        socket,
        Brand.cancel_subscription(socket.assigns.current_scope),
        t("Future invoices stopped.")
      )

  def handle_event("payment", %{"payment" => params}, socket) when is_map(params),
    do:
      result(
        socket,
        Brand.record_payment(socket.assigns.current_scope, socket.assigns.invoice_id, params),
        t("Payment recorded.")
      )

  def handle_event(
        "undo-payment",
        %{"correction" => %{"reference" => reference, "reason" => reason}},
        socket
      ) do
    result(
      socket,
      Brand.undo_payment(
        socket.assigns.current_scope,
        socket.assigns.invoice_id,
        reference,
        reason
      ),
      t("Invoice reopened. You can now enter the correct payment.")
    )
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  defp set_agent(socket, params) do
    response = Brand.save_agent(socket.assigns.current_scope, socket.assigns.member_id, params)

    case response do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, t("Public profile updated."))
         |> push_patch(to: "/agency?tab=agents")}

      _ ->
        result(socket, response, "")
    end
  end

  defp result(socket, {:ok, _}, text),
    do: {:noreply, socket |> reset_forms() |> put_flash(:info, text)}

  defp result(socket, {:error, %Ecto.Changeset{data: data} = cs}, _) do
    {field, name} =
      case data do
        %Brand.Profile{} -> {:site_form, :site}
        %Brand.Agent{} -> {:agent_form, :agent}
        %Brand.Invoice{} -> {:payment_form, :payment}
      end

    {:noreply,
     socket |> assign(field, to_form(cs, as: name)) |> assign(error: nil, editing: true)}
  end

  defp result(socket, {:error, :forbidden}, _), do: {:noreply, redirect(socket, to: "/today")}
  defp result(socket, {:error, reason}, _), do: {:noreply, assign(socket, error: reason)}

  defp date(d), do: local_date(d, "%-d %B %Y")
  defp invoice_path(id), do: "/agency?tab=subscription&invoice=#{id}"

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} active="agency">
      <div class="brand-admin stack">
        <div class="page-head no-print">
          <h1>{t("Agency")}</h1>
          <.link :if={@tab == "agents"} navigate="/team">{t("Team & roles")}</.link>
          <a :if={@tab == "website"} href="/" target="_blank" rel="noopener">{t("View website")}</a>
        </div>
        <nav class="brand-tabs no-print" aria-label={t("Agency")}>
          <.link
            :for={
              {key, title} <- [
                {"website", t("Website")},
                {"agents", t("Agent profiles")},
                {"subscription", t("Subscription")}
              ]
            }
            patch={"/agency?tab=#{key}"}
            aria-current={key == @tab && "page"}
          >{title}</.link>
        </nav>
        <p :if={@error} role="alert" class="error">{@error}</p>
        <%= case @tab do %>
          <% "website" -> %>
            <.website {assigns} />
          <% "agents" -> %>
            <.agents {assigns} />
          <% "subscription" -> %>
            <%= if @invoice do %>
              <.invoice {assigns} />
            <% else %>
              <.subscription {assigns} />
            <% end %>
        <% end %>
      </div>
    </Layouts.app>
    """
  end

  defp website(assigns) do
    ~H"""
    <.form
      for={@site_form}
      id="agency-site"
      phx-change="preview"
      phx-submit="site"
      class="panel stack"
    >
      <div class="brand-sample row">
        <img :if={@logo && @uploads.logo.entries == []} src={@logo} alt="" />
        <.live_img_preview
          :for={entry <- @uploads.logo.entries}
          :if={entry.valid?}
          entry={entry}
          alt=""
        />
        <div>
          <h2>{@site_form[:name].value}</h2>
          <p :if={@site_form[:tagline].value not in [nil, ""]}>{@site_form[:tagline].value}</p>
        </div>
      </div>
      <div class="grid">
        <.input
          field={@site_form[:name]}
          label={t("Public agency name")}
          required
          minlength="2"
          maxlength="70"
        />
        <.input field={@site_form[:public_phone]} label={t("Public phone")} type="tel" maxlength="30" />
      </div>
      <.input field={@site_form[:tagline]} label={t("Short introduction")} maxlength="100" />
      <div class="stack">
        <label for={@uploads.logo.ref}>{t("Logo · PNG or JPEG up to 2 MB")}</label>
        <.live_file_input upload={@uploads.logo} />
        <div :if={@uploads.logo.entries != []}>
          <p
            :if={
              upload_errors(@uploads.logo) != [] || Enum.any?(@uploads.logo.entries, &(!&1.valid?))
            }
            class="error"
            role="alert"
          >
            {t("Choose one PNG or JPEG up to 2 MB.")}
          </p>
          <button type="button" id="clear-logo" phx-click="remove-pending">{t("Discard upload")}</button>
        </div>
        <div :if={@logo && @uploads.logo.entries == []}>
          <button
            type="button"
            id="remove-logo"
            phx-click="remove-logo"
            data-confirm={t("Remove the published logo?")}
          >{t("Remove logo")}</button>
        </div>
      </div>
      <div>
        <.input
          field={@site_form[:custom_domain]}
          label={t("Custom domain (optional)")}
          maxlength="253"
          placeholder="homes.example.com"
        />
        <small :if={!@profile.custom_domain}>{t("Leave blank to keep your current website address.")}</small>
        <small :if={@profile.custom_domain && @profile.custom_domain != @configured_host}>{t(
          "Saved for setup. Ask your host to connect %{domain} and enable HTTPS.",
          domain: @profile.custom_domain
        )}</small>
        <small :if={@profile.custom_domain && @profile.custom_domain == @configured_host}>{t(
          "This matches the configured website address."
        )}</small>
      </div>
      <div>
        <button id="save-site" class="primary" phx-disable-with={t("Saving…")}>{t("Save website")}</button>
      </div>
    </.form>
    """
  end

  defp agents(assigns) do
    ~H"""
    <section :if={@member} class="panel stack">
      <div class="page-head">
        <h2>{@member.name}</h2><.link patch="/agency?tab=agents">{t("Cancel")}</.link>
      </div>
      <.form for={@agent_form} id="agent-profile" phx-submit="publish" class="stack">
        <div class="grid">
          <.input
            field={@agent_form[:ren]}
            label={t("REN number")}
            required
            maxlength="12"
            placeholder="REN 12345"
          />
          <.input
            field={@agent_form[:public_phone]}
            label={t("Public phone (optional)")}
            type="tel"
            maxlength="30"
          />
        </div>
        <p class="muted">
          {t(
            "These details will appear on this agent's published listings. Check the REN number before publishing."
          )}
        </p>
        <div class="actions">
          <button id="publish-agent" class="primary">{t("Publish profile")}</button>
          <button
            :if={@member.ren}
            id="hide-agent"
            type="button"
            phx-click="hide"
            data-confirm={t("Remove this profile from all public listings?")}
          >{t("Remove profile")}</button>
        </div>
      </.form>
    </section>
    <div id="agent-profiles" class="panel records" phx-update="stream">
      <.link
        :for={{id, person} <- @streams.staff}
        id={id}
        patch={"/agency?tab=agents&member=#{person.id}"}
      >
        <div class="page-head">
          <div>
            <strong>{person.name}</strong>
            <small :if={person.ren}>{person.ren} {person.public_phone}</small>
          </div>
          <span>{if person.ren, do: t("Edit profile"), else: t("Add REN")}</span>
        </div>
      </.link>
    </div>
    """
  end

  defp subscription(assigns) do
    ~H"""
    <section class="panel stack">
      <div>
        <h2>
          {if @sub.monthly_fee,
            do: t("%{amount} per month", amount: Money.format(@sub.monthly_fee)),
            else: t("Monthly subscription")}
        </h2>
        <p class="muted">
          {t("Keep a local record of your agency's service fees. No money is collected here.")}
        </p>
        <p :if={@current_trial}>{t("Trial runs through %{date}.", date: date(@sub.trial_until))}</p>
        <p :if={@sub.trial_until && !@current_trial && !@sub.monthly_fee && @invoices_empty}>
          {t("Trial ended on %{date}.", date: date(@sub.trial_until))}
        </p>
      </div>
      <%= if @sub.monthly_fee do %>
        <div class="page-head">
          <p>{t("Next invoice on %{date}", date: date(@sub.next_on))}</p>
          <button
            id="stop-renewal"
            phx-click="cancel"
            data-confirm={t("Stop future invoices? Existing records will stay available.")}
          >{t("Stop renewal")}</button>
        </div>
      <% else %>
        <div :if={!@sub.trial_until && @invoices_empty}>
          <button id="start-trial" phx-click="trial">{t("Start 14-day trial")}</button>
          <p class="muted">{t("The trial ends automatically. No renewal or payment.")}</p>
        </div>
        <.form id="subscription-fee" for={@subscription_form} phx-submit="start" class="stack">
          <.input
            type="number"
            label={
              t("Agreed monthly fee (%{currency})",
                currency: Application.get_env(:square, :currency, "RM")
              )
            }
            field={@subscription_form[:fee]}
            required
            min="0.01"
            step="0.01"
          />
          <p>{t("First invoice on %{date}. Stop renewal at any time.", date: date(@first_on))}</p>
          <div>
            <button
              id="start-tracking"
              class="primary"
              data-confirm={t("Create local monthly invoices at this fee?")}
            >{t("Start monthly tracking")}</button>
          </div>
        </.form>
      <% end %>
    </section>
    <section :if={!@invoices_empty} class="panel stack">
      <div class="page-head">
        <h2>{t("Invoices")}</h2><strong>{t("%{amount} outstanding", amount: Money.format(@unpaid))}</strong>
      </div>
      <div class="records" id="subscription-invoices" phx-update="stream">
        <.link :for={{id, inv} <- @streams.invoices} id={id} patch={invoice_path(inv.id)}>
          <div class="page-head">
            <div><strong>{date(inv.starts_on)}</strong><small>AS-{inv.id}</small></div>
            <span>{Money.format(inv.amount)} · {if inv.paid_on, do: t("Paid"), else: t("Unpaid")}</span>
          </div>
        </.link>
      </div>
    </section>
    """
  end

  defp invoice(assigns) do
    ~H"""
    <div class="page-head no-print">
      <.link patch="/agency?tab=subscription">{t("All invoices")}</.link>
      <button id="print-invoice" phx-click={JS.dispatch("square:print")}>{t("Print or save PDF")}</button>
    </div>
    <section class="panel stack" id="subscription-invoice">
      <div class="page-head">
        <h2>{t("Invoice AS-%{id}", id: @invoice.id)}</h2>
        <strong>{if @invoice.paid_on, do: t("Paid"), else: t("Unpaid")}</strong>
      </div>
      <div>
        <p class="muted">{t("Billed to")}</p><h3>{@invoice.bill_to}</h3>
      </div>
      <div class="page-head">
        <div>
          <strong>{t("Agency Square monthly service")}</strong>
          <p>
            {t("%{start} to %{end}", start: date(@invoice.starts_on), end: date(@invoice.ends_on))}
          </p>
        </div>
        <h2>{Money.format(@invoice.amount)}</h2>
      </div>
      <p :if={@invoice.paid_on}>
        {t("Paid on %{date}", date: date(@invoice.paid_on))} · {@invoice.reference}
      </p>
      <small>{t("Local subscription record. No payment was processed by Agency Square.")}</small>
    </section>
    <details :if={@invoice.paid_on} class="no-print">
      <summary>{t("Correct a payment")}</summary>
      <.form
        id="payment-correction"
        class="panel stack"
        for={@correction_form}
        phx-submit="undo-payment"
      >
        <.input type="hidden" field={@correction_form[:reference]} value={@invoice.reference} />
        <.input
          field={@correction_form[:reason]}
          label={t("Why are you reopening this invoice?")}
          required
          maxlength="200"
        />
        <p>
          {t("Reopening marks the invoice unpaid and keeps a record in Activity. No money moves.")}
        </p>
        <div>
          <button id="reopen-invoice" data-confirm={t("Mark this invoice as unpaid?")}>{t(
            "Reopen invoice"
          )}</button>
        </div>
      </.form>
    </details>
    <.form
      :if={!@invoice.paid_on}
      id="invoice-payment"
      class="panel stack no-print"
      for={@payment_form}
      phx-submit="payment"
    >
      <h2>{t("Record a payment made elsewhere")}</h2>
      <div class="grid">
        <.input
          field={@payment_form[:paid_on]}
          label={t("Date paid")}
          type="date"
          required
          min={@invoice.starts_on}
          max={@today}
        />
        <.input
          field={@payment_form[:reference]}
          label={t("Payment reference")}
          required
          maxlength="80"
        />
      </div>
      <div>
        <button class="primary" id="mark-paid">{t("Record %{amount} paid",
          amount: Money.format(@invoice.amount)
        )}</button>
      </div>
    </.form>
    """
  end
end
