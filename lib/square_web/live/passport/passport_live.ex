defmodule SquareWeb.PassportLive do
  use SquareWeb, :live_view
  alias Square.{Clock, Dashboard, Money, Passport, Scope}
  alias SquareWeb.PassportComponents, as: Files

  @tabs ~w(overview inspections documents history)

  @impl true
  def mount(_, _, socket) do
    {:ok,
     allow_upload(socket, :attachment,
       accept: ~w(.pdf .jpg .jpeg .webp .png),
       max_entries: 1,
       max_file_size: 8_000_000
     )}
  end

  @impl true
  def handle_params(params, _, socket) do
    tab = if params["tab"] in @tabs, do: params["tab"], else: "overview"

    {:noreply,
     socket
     |> assign(
       page_title: t("Properties"),
       tab: tab,
       key: params["id"],
       term: Dashboard.id(params["tenancy_id"]),
       data: nil,
       form: nil,
       tabs: @tabs
     )
     |> refresh()}
  end

  def refresh(%{assigns: %{live_action: :index}} = socket) do
    properties = Passport.list(socket.assigns.current_scope)

    socket |> stream(:properties, properties, reset: true) |> assign(empty: properties == [])
  end

  def refresh(socket) do
    s = socket.assigns.current_scope

    case Passport.summary(s, socket.assigns.key, socket.assigns.tab) do
      nil ->
        socket
        |> put_flash(:error, t("Property unavailable."))
        |> push_navigate(to: "/properties")

      data ->
        labels =
          Map.new(data.terms, fn r ->
            {r.tenancy.id, "#{r.tenant.name} · #{r.space} · #{date(r.tenancy.start_date)}"}
          end)

        choices = for r <- data.terms, do: {labels[r.tenancy.id], r.tenancy.id}
        document? = socket.assigns.tab == "documents"

        choices =
          if document? && data.full, do: [{t("Property only"), ""} | choices], else: choices

        term =
          if Map.has_key?(labels, socket.assigns.term),
            do: socket.assigns.term,
            else: elem(List.first(choices, {"", ""}), 1)

        rooms = Passport.rooms(data.files)
        docs = Enum.filter(data.files, &(&1.kind == "document"))

        socket = reset_invalid_upload(socket, choices)

        socket
        |> assign(
          page_title: data.property.name,
          data: Map.drop(data, [:files, :history]),
          terms: labels,
          choices: choices,
          term: term,
          room_names: Enum.uniq(Enum.map(rooms, & &1.label)),
          form: socket.assigns.form || file_form(term, document?),
          agents: Scope.names(s),
          empty:
            case socket.assigns.tab do
              "documents" -> docs == []
              "inspections" -> rooms == []
              _ -> data.history == []
            end
        )
        |> stream(:rooms, rooms, reset: true)
        |> stream(:documents, docs, reset: true)
        |> stream(:history, data.history, reset: true)
    end
  end

  # A reassignment can remove a destination while a file is being selected.
  # Never silently move that file to the first remaining tenant.
  defp reset_invalid_upload(socket, choices) do
    with form when not is_nil(form) <- socket.assigns.form,
         selected = form[:tenancy_id].value,
         false <- Enum.any?(choices, fn {_, id} -> to_string(id) == to_string(selected) end),
         false <- socket.assigns.uploads.attachment.entries == [] do
      Enum.reduce(socket.assigns.uploads.attachment.entries, socket, fn entry, acc ->
        cancel_upload(acc, :attachment, entry.ref)
      end)
      |> assign(:form, nil)
      |> put_flash(:error, t("Rental access changed. Choose the tenancy and file again."))
    else
      _ -> socket
    end
  end

  defp file_form(term, document?) do
    to_form(
      %{
        "tenancy_id" => to_string(term),
        "kind" => if(document?, do: "document", else: "arrival")
      },
      as: :file
    )
  end

  @impl true
  def handle_event("compare", %{"term" => term, "label" => label, "stage" => stage}, socket)
      when is_binary(label) and stage in ["arrival", "departure"] do
    form = to_form(%{"tenancy_id" => term, "kind" => stage, "label" => label}, as: :file)
    {:noreply, assign(socket, form: form)}
  end

  def handle_event("change", %{"file" => params}, socket) do
    {:noreply, assign(socket, form: to_form(params, as: :file))}
  end

  def handle_event("remove", %{"ref" => ref}, socket),
    do: {:noreply, cancel_upload(socket, :attachment, ref)}

  def handle_event("attach", %{"file" => params}, socket) do
    uploads =
      consume_uploaded_entries(socket, :attachment, fn %{path: path}, entry ->
        {:postpone, {path, entry.client_type}}
      end)

    case Passport.attach(
           socket.assigns.current_scope,
           socket.assigns.key,
           params,
           List.first(uploads)
         ) do
      {:ok, saved} ->
        consume_uploaded_entries(socket, :attachment, fn _, _ -> {:ok, :done} end)

        form =
          to_form(%{"kind" => saved.kind, "tenancy_id" => to_string(saved.tenancy_id)}, as: :file)

        {:noreply,
         socket
         |> assign(form: form)
         |> put_flash(:info, t("Saved for staff. Change access to share it."))
         |> refresh()}

      {:error, reason} ->
        error(socket, reason)
    end
  end

  def handle_event("share", %{"id" => id, "access" => %{"audience" => audience}}, socket) do
    case Passport.share(socket.assigns.current_scope, id, audience) do
      {:ok, _} -> {:noreply, socket |> put_flash(:info, t("File access updated.")) |> refresh()}
      {:error, reason} -> error(socket, reason)
    end
  end

  defp error(socket, reason) do
    msg = if is_binary(reason), do: reason, else: t("Check the file and your access.")
    {:noreply, put_flash(socket, :error, msg)}
  end

  defp date(day), do: local_date(day, "%-d %b %Y")

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} active="properties">
      <div class="stack pass-page">
        <%= if @live_action == :index do %>
          <div class="page-head">
            <h1>{t("Properties")}</h1>
            <.link class="button primary" navigate="/listings/new">{t("Add listing")}</.link>
          </div>
          <div :if={@empty} class="panel empty">{t("Add a property when you create a listing.")}</div>
          <div id="properties" class="stack" phx-update="stream">
            <.link
              :for={{id, p} <- @streams.properties}
              id={id}
              class="panel page-head"
              navigate={"/properties/#{p.id}"}
            >
              <div>
                <strong>{p.name}</strong><p class="muted">{p.area} · {ui_text(p.property_type)}</p>
              </div>
              <span :if={p.sold} class="badge">{t("Sold")}</span>
              <.icon name="hero-chevron-right" class="pass-icon" />
            </.link>
          </div>
        <% else %>
          <div :if={@data} class="stack">
            <.link navigate="/properties">← {t("Properties")}</.link>
            <div class="page-head">
              <div>
                <h1>{@data.property.name}</h1>
                <p class="muted">{@data.property.address || @data.property.area}</p>
              </div>
              <div class="actions">
                <.link :if={@data.full} navigate={"/inbox?record=property&id=#{@key}"}>{t(
                  "Team notes"
                )}</.link>
                <.link class="button" navigate={"/maintenance?property_id=#{@key}"}>{t("Maintenance")}</.link>
              </div>
            </div>
            <nav class="actions" aria-label={t("Property")}>
              <.link
                :for={tab <- @tabs}
                class={["button", tab == @tab && "primary"]}
                aria-current={if(@tab == tab, do: "page")}
                navigate={"/properties/#{@key}?tab=#{tab}"}
              >
                {tab_label(tab)}
              </.link>
            </nav>
            <%= case @tab do %>
              <% "overview" -> %>
                <.overview data={@data} />
              <% "history" -> %>
                <p :if={@empty} class="panel empty">{t("No activity yet.")}</p>
                <div id="property-history" class="stack" phx-update="stream">
                  <div :for={{id, item} <- @streams.history} class="panel" id={id}>
                    <div class="page-head">
                      <strong>{Square.Activity.display_action(item.action)}</strong><.link navigate={
                        item.path
                      }>{item.title}</.link>
                    </div>
                    <p :if={item.detail not in [nil, ""]}>{Square.Activity.display_detail(item)}</p>
                    <small>{@agents[item.actor_id] || t("Staff")} · {local_date(
                      Clock.local(item.at),
                      "%-d %b %Y, %H:%M"
                    )}</small>
                  </div>
                </div>
              <% _ -> %>
                <.upload
                  :if={@choices != []}
                  form={@form}
                  choices={@choices}
                  room_names={@room_names}
                  uploads={@uploads}
                  inspection={@tab == "inspections"}
                />
                <p :if={@choices == []} class="panel empty">
                  {t("Inspections and tenancy files need an assigned rental.")}
                  <.link navigate="/rentals">{t("Open rentals")}</.link>
                </p>
                <%= if @tab == "inspections" do %>
                  <div id="rooms" class="stack" phx-update="stream">
                    <section :for={{id, room} <- @streams.rooms} id={id} class="panel stack">
                      <.link navigate={"/rentals/#{room.term}"}>{@terms[room.term]}</.link>
                      <Files.room room={room} />
                    </section>
                  </div>
                <% else %>
                  <div id="documents" class="stack" phx-update="stream">
                    <section :for={{id, file} <- @streams.documents} id={id} class="panel stack">
                      <.link :if={file.tenancy_id} navigate={"/rentals/#{file.tenancy_id}"}>{@terms[
                        file.tenancy_id
                      ]}</.link>
                      <Files.document file={file} />
                    </section>
                  </div>
                <% end %>
            <% end %>
          </div>
        <% end %>
      </div>
    </Layouts.app>
    """
  end

  defp tab_label("overview"), do: t("Overview")
  defp tab_label("inspections"), do: t("Inspections")
  defp tab_label("documents"), do: t("Documents")
  defp tab_label("history"), do: t("History")
  defp period("month"), do: t("month")
  defp period("week"), do: t("week")
  defp period("year"), do: t("year")
  defp period(value), do: value || ""

  defp overview(assigns) do
    ~H"""
    <div class="stack">
      <div :if={@data.owner} class="panel page-head">
        <div>
          <small>{t("Owner")}</small>
          <.link :if={@data.contact_access} navigate={"/contacts/#{@data.owner.id}"}>{@data.owner.name}</.link>
          <span :if={!@data.contact_access}>{@data.owner.name}</span>
        </div>
        <.link :if={@data.contact_access} navigate={"/access/#{@data.owner.id}"}>{t("Owner portal")}</.link>
      </div>
      <section :if={@data.terms != []} class="panel stack">
        <h2>{t("Tenancies")}</h2>
        <.link :for={r <- @data.terms} class="page-head" navigate={"/rentals/#{r.tenancy.id}"}>
          <div>
            <strong>{r.tenant.name} · {r.space}</strong>
            <p class="muted">{date(r.tenancy.start_date)} – {date(r.tenancy.end_date)}</p>
          </div>
          <span>{t("%{amount} paid", amount: Money.format(r.totals.settled))}
          <span :if={r.totals.overdue > 0} class="danger"> · {t("%{amount} overdue",
            amount: Money.format(r.totals.overdue)
          )}</span></span>
        </.link>
      </section>
      <section :if={@data.listings != []} class="panel stack">
        <h2>{t("Listings")}</h2>
        <.link :for={l <- @data.listings} class="page-head" navigate={"/listings/#{l.id}"}>
          <span>{l.title} · {Money.format(l.price)}{if l.transaction == "rent",
            do: " / " <> period(l.period)}</span>
          <span class="badge">{Square.Inventory.status_label(l.status)}</span>
        </.link>
      </section>
      <section :if={@data.repairs != []} class="panel stack">
        <h2>{t("Repairs")}</h2>
        <.link :for={r <- @data.repairs} class="page-head" navigate={"/maintenance/#{r.id}"}>
          <span>{r.issue} {if r.invoice_amount, do: Money.format(r.invoice_amount)}</span>
          <span class="badge">{SquareWeb.MaintenanceComponents.label(r.status)}</span>
        </.link>
      </section>
    </div>
    """
  end

  defp upload(assigns) do
    ~H"""
    <.form for={@form} class="panel stack" id="passport-form" phx-change="change" phx-submit="attach">
      <div class="pass-fields">
        <.input field={@form[:tenancy_id]} type="select" label={t("File under")} options={@choices} />
        <.input
          :if={@inspection}
          field={@form[:kind]}
          type="select"
          label={t("Inspection")}
          options={[{t("Move-in"), "arrival"}, {t("Move-out"), "departure"}]}
          required
        />
        <.input :if={!@inspection} field={@form[:kind]} type="hidden" />
        <.input
          field={@form[:label]}
          label={if @inspection, do: t("Room"), else: t("Document name")}
          list={if @inspection, do: "room-names"}
          placeholder={if @inspection, do: t("Kitchen"), else: t("Signed agreement")}
          required
          maxlength="100"
        />
        <datalist :if={@inspection} id="room-names">
          <option :for={name <- @room_names} value={name}></option>
        </datalist>
      </div>
      <.input
        :if={@inspection}
        field={@form[:condition]}
        label={t("Condition")}
        type="textarea"
        maxlength="1000"
        placeholder={t("What do you see?")}
        required
      />
      <label for={@uploads.attachment.ref}>{if @inspection,
        do: t("Room photo"),
        else: t("PDF or photo")} · {t("Up to 8 MB")}</label>
      <.live_file_input
        upload={@uploads.attachment}
        accept={
          if @inspection,
            do: "image/jpeg,image/png,image/webp",
            else: "application/pdf,image/jpeg,image/png,image/webp"
        }
      />
      <div :for={entry <- @uploads.attachment.entries}>
        <button type="button" phx-click="remove" phx-value-ref={entry.ref}>{t("Remove %{filename}",
          filename: entry.client_name
        )}</button>
        <p :for={_ <- upload_errors(@uploads.attachment, entry)} role="alert" class="danger">
          {t("Check the file type and size.")}
        </p>
      </div>
      <p :for={_ <- upload_errors(@uploads.attachment)} role="alert" class="danger">
        {t("Choose one file at a time.")}
      </p>
      <div class="actions">
        <button
          class="primary"
          disabled={@uploads.attachment.entries == []}
          phx-disable-with={t("Saving…")}
        >{if @inspection, do: t("Save room photo"), else: t("Save document")}</button>
        <small>{t("Staff only until shared")}</small>
      </div>
    </.form>
    """
  end
end
