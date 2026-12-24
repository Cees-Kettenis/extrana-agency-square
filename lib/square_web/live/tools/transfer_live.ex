defmodule SquareWeb.TransferLive do
  use SquareWeb, :live_view
  alias Square.{Dashboard, Inventory, Scope, Tools}

  @tabs [
    {t_mark("Import contacts"), "import"},
    {t_mark("Import listings"), "listings"},
    {t_mark("Export CSV"), "export"},
    {t_mark("Reassign enquiries"), "assign"}
  ]

  def mount(_, _, socket) do
    {:ok,
     socket
     |> assign(
       page_title: t("Team tools"),
       tabs: @tabs,
       tab: "import",
       selected: %{},
       target: nil
     )
     |> allow_upload(:contacts,
       accept: ~w(.csv),
       max_entries: 1,
       max_file_size: Tools.CSV.max_bytes()
     )}
  end

  def handle_params(params, _, socket) do
    tab = if params["tab"] in ~w(assign export listings), do: params["tab"], else: "import"

    socket =
      Enum.reduce(socket.assigns.uploads.contacts.entries, socket, fn entry, acc ->
        cancel_upload(acc, :contacts, entry.ref)
      end)

    {:noreply,
     socket
     |> assign(
       tab: tab,
       source: Dashboard.id(params["from"]),
       listings: tab == "listings",
       types: Inventory.types(),
       error: nil,
       review: nil,
       selected: %{},
       target: nil
     )
     |> reset_import()
     |> refresh()}
  end

  defp reset_import(socket) do
    socket
    |> assign(
      upload_form: to_form(%{"agent_id" => socket.assigns.current_scope.actor_id}, as: :sheet),
      review: nil,
      error: nil
    )
    |> stream(:rows, [], reset: true)
  end

  def refresh(socket) do
    s = socket.assigns.current_scope
    agents = Enum.map(Scope.agents(s), &{&1.name, &1.id})

    owner_options =
      if socket.assigns.listings do
        Enum.map(Inventory.owners(s), &{&1.name, &1.id})
      else
        []
      end

    socket = assign(socket, agents: agents, names: Scope.names(s), owner_options: owner_options)

    if socket.assigns.tab == "assign" do
      source = socket.assigns.source
      open = Enum.filter(Tools.open_enquiries(s), &(is_nil(source) or &1.agent_id == source))
      owners = Map.new(open, &{&1.id, &1.agent_id})
      selected = Map.filter(socket.assigns.selected, fn {id, owner} -> owners[id] == owner end)

      socket
      |> assign(
        owners: owners,
        source_form: to_form(%{"agent_id" => source}, as: :source),
        selected: selected,
        empty: open == [],
        move_form: to_form(%{"agent_id" => socket.assigns.target}, as: :move)
      )
      |> stream(:open, Enum.map(open, &Map.put(&1, :selected, Map.has_key?(selected, &1.id))),
        reset: true
      )
    else
      socket
    end
  end

  def handle_event("choose", %{"sheet" => data}, socket) do
    {:noreply, assign(socket, upload_form: to_form(data, as: :sheet), error: nil)}
  end

  def handle_event("remove", %{"ref" => ref}, socket) do
    {:noreply, cancel_upload(socket, :contacts, ref)}
  end

  def handle_event("preview", %{"sheet" => params}, socket) when is_map(params) do
    case consume_uploaded_entries(socket, :contacts, fn file, _ -> {:ok, File.read(file.path)} end) do
      [{:ok, csv}] ->
        preview(socket, csv, params["agent_id"], params["owner_id"], nil)

      _ ->
        fail(socket, t("Choose a CSV file to review."))
    end
  end

  def handle_event("reset", _, socket), do: {:noreply, reset_import(socket)}

  def handle_event("import", _, %{assigns: %{review: review}} = socket) when is_map(review) do
    s = socket.assigns.current_scope
    listings = socket.assigns.listings

    result =
      if listings, do: Tools.import_listings(s, review), else: Tools.import_contacts(s, review)

    case result do
      {:ok, n} ->
        msg =
          if listings do
            tn(
              "%{count} draft added. Add photos before publishing.",
              "%{count} drafts added. Add photos before publishing.",
              n
            )
          else
            tn("%{count} contact added.", "%{count} contacts added.", n)
          end

        {:noreply,
         socket
         |> put_flash(:info, msg)
         |> push_navigate(to: if(listings, do: "/listings", else: "/contacts"))}

      {:error, message} when is_binary(message) ->
        preview(socket, review.csv, review.agent_id, Map.get(review, :owner_id), message)

      {:error, message} ->
        fail(socket, message)
    end
  end

  def handle_event("source", %{"source" => data}, socket) when is_map(data) do
    agent_id = Dashboard.id(data["agent_id"])

    destination =
      if agent_id, do: "/transfer?tab=assign&from=#{agent_id}", else: "/transfer?tab=assign"

    {:noreply, push_patch(socket, to: destination)}
  end

  def handle_event("select", %{"move" => data}, %{assigns: %{tab: "assign"}} = socket)
      when is_map(data) do
    {:noreply, socket |> read_selection(data) |> refresh()}
  end

  def handle_event("all", _, %{assigns: %{tab: "assign"}} = socket) do
    %{selected: selected, owners: owners} = socket.assigns

    {:noreply,
     socket |> assign(:selected, if(selected == owners, do: %{}, else: owners)) |> refresh()}
  end

  def handle_event("reassign", %{"move" => data}, %{assigns: %{tab: "assign"}} = socket)
      when is_map(data) do
    socket = read_selection(socket, data)

    case Tools.reassign(socket.assigns.current_scope, socket.assigns.selected, data["agent_id"]) do
      {:ok, n} ->
        msg = tn("%{count} enquiry moved.", "%{count} enquiries moved.", n)

        {:noreply,
         socket
         |> assign(selected: %{}, target: nil, error: nil)
         |> put_flash(:info, msg)
         |> refresh()}

      {:error, reason} ->
        fail(socket, reason)
    end
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  defp preview(socket, csv, agent, owner, error) do
    s = socket.assigns.current_scope

    result =
      if socket.assigns.listings do
        Tools.preview_listings(s, csv, agent, owner)
      else
        Tools.preview(s, csv, agent)
      end

    case result do
      {:ok, review} ->
        {:noreply,
         socket
         |> assign(review: review, error: error)
         |> stream(:rows, review.rows, reset: true)}

      {:error, reason} ->
        fail(reset_import(socket), reason)
    end
  end

  defp read_selection(socket, data) do
    selected = Map.filter(socket.assigns.owners, fn {id, _} -> data[to_string(id)] == "true" end)
    assign(socket, selected: selected, target: Dashboard.id(data["agent_id"]), error: nil)
  end

  defp invalid_file?(config),
    do: upload_errors(config) != [] or Enum.any?(config.entries, &(!&1.valid?))

  defp fail(socket, message) when is_binary(message),
    do: {:noreply, assign(socket, :error, message)}

  defp fail(socket, _), do: fail(socket, t("Check the team and selected records and try again."))

  defp commit_label(true, count), do: tn("Create %{count} draft", "Create %{count} drafts", count)
  defp commit_label(false, count), do: tn("Add %{count} contact", "Add %{count} contacts", count)

  # Keep the exact accepted CSV values visible alongside their local labels.
  defp type_examples(types) do
    Enum.map_join(types, ", ", fn type ->
      case ui_text(type) do
        ^type -> type
        label -> "#{type} (#{label})"
      end
    end)
  end

  defp row_summary(%{"roles" => roles}) do
    Enum.map_join(roles, " · ", fn
      "owner" -> t("Owner")
      "tenant" -> t("Tenant")
      "renter" -> t("Prospective renter")
      "buyer" -> t("Buyer")
    end)
  end

  defp row_summary(attrs) do
    {:ok, price} = Square.Money.parse(attrs["price_rm"])
    date = attrs["available_from"] |> Date.from_iso8601!() |> local_date("%-d %b %Y")
    bindings = [price: Square.Money.format(price), date: date]

    case {attrs["transaction"], attrs["period"]} do
      {"sale", _} -> t("%{price} for sale · %{date}", bindings)
      {"rent", "month"} -> t("%{price} per month · %{date}", bindings)
      {"rent", "week"} -> t("%{price} per week · %{date}", bindings)
      {"rent", "year"} -> t("%{price} per year · %{date}", bindings)
    end
  end

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} active="team">
      <div class="tools stack">
        <div>
          <.link navigate="/team">{t("Team & roles")}</.link>
          <h1>{t("Team tools")}</h1>
        </div>
        <nav aria-label={t("Team tools")} class="actions">
          <.link
            :for={{label, tab} <- @tabs}
            id={"tools-#{tab}"}
            class={["button", tab == @tab && "tools-active"]}
            aria-current={if tab == @tab, do: "page"}
            patch={"/transfer?tab=#{tab}"}
          >{ui_text(label)}</.link>
        </nav>
        <p :if={@error} role="alert" class="error">{@error}</p>
        <%= case @tab do %>
          <% tab when tab in ["import", "listings"] -> %>
            <section :if={@listings and @owner_options == []} class="panel stack">
              <p>{t("Add the property owner before importing listings.")}</p>
              <div>
                <.link navigate="/contacts?new=1&role=owner" class="button primary">{t("Add owner")}</.link>
              </div>
            </section>
            <.form
              :if={!@review and (!@listings or @owner_options != [])}
              for={@upload_form}
              id="upload-csv"
              phx-change="choose"
              phx-submit="preview"
              class="panel stack"
            >
              <div class="page-head">
                <label for={@uploads.contacts.ref}><strong>{if @listings,
                  do: t("Listings spreadsheet"),
                  else: t("Contacts spreadsheet")}</strong></label>
                <a
                  href={if @listings, do: "/export/listing-template", else: "/export/template"}
                  download
                >{t("Download template")}</a>
              </div>
              <.live_file_input upload={@uploads.contacts} aria-label={t("Choose CSV file")} />
              <p :for={entry <- @uploads.contacts.entries}>
                {entry.client_name}
                <button type="button" phx-click="remove" phx-value-ref={entry.ref}>{t("Remove")}</button>
              </p>
              <p :if={invalid_file?(@uploads.contacts)} role="alert" class="error">
                {t("Choose one CSV file under 250 KB.")}
              </p>
              <div :if={@listings} class="stack">
                <p>
                  {t(
                    "Use one file per owner, up to 250 new whole properties. Drafts stay private until you add photos and publish."
                  )}
                </p>
                <details>
                  <summary>{t("What goes in each column?")}</summary>
                  <p>
                    {t(
                      "Use the building name, private street address, area and a public title without the street address."
                    )}
                  </p>
                  <p>{t("Property types include %{types}.", types: type_examples(@types))}</p>
                  <p>
                    {t(
                      "Choose rent or sale. Enter the amount in RM without commas. Rent uses month by default, or enter week or year. Use YYYY-MM-DD for dates and | between features."
                    )}
                  </p>
                  <p>
                    {t(
                      "Viewing hours start at 9 am and end at 6 pm. Change them when editing a draft."
                    )}
                  </p>
                </details>
                <.input
                  field={@upload_form[:owner_id]}
                  type="select"
                  options={@owner_options}
                  label={t("Property owner")}
                  prompt={t("Choose an owner")}
                  required
                />
              </div>
              <p :if={!@listings} class="muted">
                {t(
                  "Include a name and a phone number or email for each person. Use owner, renter, buyer or tenant in the roles column. Separate multiple roles with |. Up to 250 rows."
                )}
              </p>
              <.input
                field={@upload_form[:agent_id]}
                type="select"
                label={if @listings, do: t("Assign drafts to"), else: t("Assign new contacts to")}
                options={@agents}
                required
              />
              <div>
                <button
                  class="primary"
                  id="review-csv"
                  disabled={@uploads.contacts.entries == [] || invalid_file?(@uploads.contacts)}
                  phx-disable-with={t("Checking…")}
                >{if @listings, do: t("Review listings"), else: t("Review contacts")}</button>
              </div>
            </.form>
            <section :if={@review} class="panel stack" id="import-review">
              <div class="page-head">
                <div>
                  <h2>
                    {t("%{ready} ready · %{skipped} skipped",
                      ready: @review.count,
                      skipped: length(@review.rows) - @review.count
                    )}
                  </h2>
                  <p class="muted">
                    {t("Assigned to %{agent}.", agent: @names[@review.agent_id])} {if @listings,
                      do:
                        t("Owner · %{owner}. All listings will be private drafts.",
                          owner: @review.owner_name
                        ),
                      else: t("Existing contacts stay unchanged.")}
                  </p>
                </div>
                <button id="cancel-import" phx-click="reset">{t("Choose another file")}</button>
              </div>
              <div phx-update="stream" id="review-rows">
                <div :for={{id, row} <- @streams.rows} id={id} class="tools-line tools-review">
                  <small>{t("Row %{row}", row: row.id)}</small>
                  <div>
                    <strong>{row.attrs["title"] || row.attrs["name"]}</strong>
                    <p :if={!@listings}>{row.attrs["email"]} {row.attrs["phone"]}</p>
                    <p :if={@listings}>{row.attrs["address"]} · {row.attrs["area"]}</p>
                  </div>
                  <div>
                    <span class={if row.reason, do: "muted", else: "success"}>{row.reason ||
                      row_summary(row.attrs)}</span>
                    <.link
                      :if={row.existing_id}
                      href={
                        if @listings,
                          do: "/properties/#{row.existing_id}",
                          else: "/contacts/#{row.existing_id}"
                      }
                      target="_blank"
                      rel="noopener"
                    >{if @listings, do: t("Check property ↗"), else: t("Check contact ↗")}</.link>
                  </div>
                </div>
              </div>
              <div :if={@review.count > 0}>
                <button
                  class="primary"
                  id="commit-import"
                  phx-click="import"
                  phx-disable-with={t("Adding…")}
                >{commit_label(@listings, @review.count)}</button>
              </div>
            </section>
          <% "export" -> %>
            <section class="panel stack">
              <div
                :for={
                  {kind, title, detail, download} <- [
                    {"contacts", t("Contacts"), t("Names, email addresses, phones and roles."),
                     t("Download contacts")},
                    {"enquiries", t("Enquiries"),
                     t("Customers, listings, agents, budgets and next actions."),
                     t("Download enquiries")},
                    {"listings", t("Public listings"),
                     t("Published homes with prices, photos and links for property portals."),
                     t("Download listings")}
                  ]
                }
                class="tools-line page-head"
              >
                <div>
                  <h2>{title}</h2><p class="muted">{detail}</p>
                </div>
                <a id={"export-#{kind}"} class="button" download href={"/export/#{kind}"}>{download}</a>
              </div>
            </section>
          <% "assign" -> %>
            <.form id="assignment-source" for={@source_form} phx-change="source" phx-submit="source">
              <.input
                field={@source_form[:agent_id]}
                label={t("Currently assigned to")}
                type="select"
                prompt={t("Everyone")}
                options={@agents}
              />
            </.form>
            <section :if={@empty} class="panel empty">
              {t("No open enquiries ready to assign.")}
              <.link navigate="/enquiries">{t("Review enquiries")}</.link>
            </section>
            <.form
              :if={!@empty}
              id="assign-enquiries"
              for={@move_form}
              class="panel stack"
              phx-change="select"
              phx-submit="reassign"
            >
              <div class="page-head">
                <div>
                  <h2>
                    {t("%{selected} of %{total} selected",
                      selected: map_size(@selected),
                      total: map_size(@owners)
                    )}
                  </h2>
                  <p class="muted">{t("Related viewings and follow-ups move with the enquiry.")}</p>
                </div>
                <button type="button" phx-click="all" id="choose-all">{if @selected == @owners,
                  do: t("Clear selection"),
                  else: t("Select all")}</button>
              </div>
              <div id="assignments" phx-update="stream">
                <div :for={{id, row} <- @streams.open} id={id} class="tools-line page-head">
                  <.input
                    type="checkbox"
                    id={"move-#{row.id}"}
                    name={"move[#{row.id}]"}
                    checked={row.selected}
                    value={row.selected}
                    label={"#{row.contact.name} · #{row.listing_title}"}
                  />
                  <.link
                    href={"/enquiries/#{row.id}"}
                    target="_blank"
                    rel="noopener"
                    aria-label={t("Open %{name}’s enquiry in a new tab", name: row.contact.name)}
                  >{@names[row.agent_id]} ↗</.link>
                </div>
              </div>
              <div class="tools-move">
                <.input
                  field={@move_form[:agent_id]}
                  label={t("Assign to")}
                  type="select"
                  options={@agents}
                  prompt={t("Choose a colleague")}
                  required
                />
                <button
                  id="assign-selected"
                  data-confirm={
                    if map_size(@selected) > 1 and not is_nil(@target),
                      do:
                        t("Transfer these enquiries and their viewings to %{agent}?",
                          agent: @names[@target]
                        )
                  }
                  class="primary"
                  phx-disable-with={t("Checking calendars…")}
                  disabled={map_size(@selected) == 0}
                >{t("Reassign selected")}</button>
              </div>
            </.form>
        <% end %>
      </div>
    </Layouts.app>
    """
  end
end
