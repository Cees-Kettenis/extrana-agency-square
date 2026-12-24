defmodule SquareWeb.ListingLive do
  use SquareWeb, :live_view
  alias Square.{Activity, Clock, CRM, Inventory, Money, Scope}
  alias Square.Inventory.Photos
  alias Square.Stock.{Autosave, Details, Geocoder}
  alias SquareWeb.StockComponents
  import SquareWeb.HomeComponents

  def mount(_, _, socket) do
    {:ok,
     allow_upload(socket, :photos,
       accept: ~w(.jpg .jpeg .png .webp),
       max_entries: Photos.max_entries(),
       max_file_size: Photos.max_bytes()
     )}
  end

  def handle_params(params, _, socket) do
    {:noreply,
     socket
     |> assign(
       params: params,
       error: nil,
       form: nil,
       order: [],
       recovery: nil,
       saved_at: nil,
       location: nil,
       bulk: params["select"] == "1",
       batch: to_form(%{"action" => "date"}, as: :batch),
       selected: []
     )
     |> refresh()}
  end

  def refresh(socket) do
    %{current_scope: s, live_action: action, params: params} = socket.assigns
    agents = Scope.agents(s)

    socket =
      assign(socket,
        agents: agents,
        agent_names: Scope.names(s),
        today: Clock.today(s),
        page_title: t("Listings")
      )

    cond do
      action == :index ->
        listings = Inventory.list(s)

        socket
        |> assign(empty: listings == [], pending: Autosave.get(s, nil))
        |> stream(:listings, listings, reset: true)

      action == :new ->
        defaults = %{
          "owner_id" => params["owner_id"],
          "space" => "new",
          "space_type" => "whole",
          "agent_id" => s.actor_id,
          "transaction" => "rent",
          "available_from" => Date.to_iso8601(Clock.today(s)),
          "period" => "month",
          "access_start" => "09:00",
          "access_end" => "18:00",
          "photos" => []
        }

        setup_form(assign(socket, listing: nil), defaults)

      listing = Inventory.get(s, params["id"]) ->
        owner = CRM.contact(s, listing.space.property.owner_id)

        socket =
          assign(socket,
            listing: listing,
            owner: owner,
            page_title: listing.title,
            history: Activity.list(s, "listing", listing.id),
            home: Inventory.public_fields(Inventory.summary(listing))
          )

        if action == :edit do
          setup_form(socket, edit_values(listing))
        else
          socket
        end

      true ->
        assign(socket, listing: nil)
    end
  end

  defp edit_values(l) do
    p = l.space.property

    %{
      "owner_id" => p.owner_id,
      "name" => p.name,
      "area" => p.area,
      "address" => p.address,
      "access_start" => p.access_start,
      "access_end" => p.access_end,
      "access_notes" => p.access_notes,
      "property_type" => p.property_type,
      "agent_id" => l.agent_id,
      "transaction" => l.transaction,
      "period" => l.period,
      "available_from" => l.available_from,
      "price" => Money.input(l.price),
      "title" => l.title,
      "features" => Enum.join(l.features, ", "),
      "photos" => l.photos,
      "notes" => l.notes
    }
    |> Map.merge(Details.inputs(l))
  end

  defp setup_form(socket, defaults) do
    s = socket.assigns.current_scope
    spaces = Inventory.stock(s)

    existing =
      Enum.map(spaces, &{"#{&1.property.name} · #{Inventory.space_name(&1)}", to_string(&1.id)})

    room_options =
      spaces
      |> Enum.uniq_by(& &1.property_id)
      |> Enum.map(
        &{t("New room at %{property}", property: &1.property.name), "room:#{&1.property_id}"}
      )

    owners = Inventory.owners(s)

    owners =
      if socket.assigns.listing && socket.assigns.owner,
        do: Enum.uniq_by([socket.assigns.owner | owners], & &1.id),
        else: owners

    defaults =
      case owners do
        [owner] -> Map.update(defaults, "owner_id", owner.id, &(&1 || owner.id))
        _ -> defaults
      end

    recovery =
      if socket.assigns.form,
        do: socket.assigns.recovery,
        else: Autosave.get(s, record_id(socket))

    resume = recovery && socket.assigns.params["resume"] == "1"
    values = if resume, do: restored(socket, defaults, recovery), else: defaults

    assign(socket,
      recovery: if(!resume, do: recovery),
      saved_at: if(resume, do: recovery.saved_at, else: socket.assigns.saved_at),
      form: socket.assigns.form || to_form(values, as: :listing),
      space_options: [{t("Add a new property"), "new"}] ++ existing ++ room_options,
      owner_options: Enum.map(owners, &{&1.name, &1.id}),
      photo_options: Enum.uniq(defaults["photos"] ++ Inventory.photo_library())
    )
  end

  defp record_id(socket), do: socket.assigns.listing && socket.assigns.listing.id

  defp restored(socket, defaults, draft) do
    values = Map.merge(defaults, draft.fields)

    if !socket.assigns.listing && socket.assigns.params["owner_id"],
      do: Map.put(values, "owner_id", socket.assigns.params["owner_id"]),
      else: values
  end

  def handle_event("change", %{"listing" => attrs} = params, socket) do
    values = Map.merge(socket.assigns.form.params, attrs)
    manual? = params["_target"] in [["listing", "latitude"], ["listing", "longitude"]]
    {socket, values} = locate(socket, values, manual?)
    update_draft(socket, values)
  end

  def handle_event("use_location", _, socket) do
    case socket.assigns.location do
      {:suggested, point} ->
        values = put_pin(socket.assigns.form.params, point)
        update_draft(assign(socket, location: {:matched, point}), values)

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("restore_draft", _, socket) do
    case Autosave.get(socket.assigns.current_scope, record_id(socket)) do
      nil ->
        {:noreply, assign(socket, recovery: nil)}

      draft ->
        values = restored(socket, socket.assigns.form.params, draft)

        {:noreply,
         assign(socket,
           form: to_form(values, as: :listing),
           recovery: nil,
           location: nil,
           saved_at: draft.saved_at
         )}
    end
  end

  def handle_event("discard_draft", _, socket) do
    Autosave.discard(socket.assigns.current_scope, record_id(socket))
    {:noreply, assign(socket, recovery: nil, saved_at: nil)}
  end

  def handle_event("move_photo", %{"from" => from, "to" => to}, socket) when is_binary(to) do
    selected =
      Enum.filter(
        List.wrap(socket.assigns.form[:photos].value),
        &(&1 in socket.assigns.photo_options)
      )

    order =
      StockComponents.ordered(
        socket.assigns.order,
        selected,
        socket.assigns.uploads.photos.entries
      )

    with {index, ""} <- Integer.parse(to),
         true <- index >= 0 and index < length(order) and from in order do
      order = order |> List.delete(from) |> List.insert_at(index, from)
      {:noreply, assign(socket, order: order)}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("duplicate", _, %{assigns: %{listing: %{id: id}}} = socket) do
    case Inventory.duplicate(socket.assigns.current_scope, id) do
      {:ok, copy} ->
        {:noreply,
         socket
         |> put_flash(:info, t("Draft copied. Review the details before publishing."))
         |> push_navigate(to: ~p"/listings/#{copy.id}/edit")}

      {:error, message} ->
        {:noreply, assign(socket, error: error_text(message))}
    end
  end

  def handle_event("batch", %{"batch" => params}, socket) do
    {:noreply,
     assign(socket,
       batch: to_form(params, as: :batch),
       selected: List.wrap(params["ids"]),
       error: nil
     )}
  end

  def handle_event("apply_batch", %{"batch" => params}, socket) do
    case Inventory.bulk_update(socket.assigns.current_scope, params["ids"], params) do
      {:ok, count} ->
        {:noreply,
         socket
         |> put_flash(
           :info,
           tn("Updated 1 listing.", "Updated %{count} listings.", count)
         )
         |> push_patch(to: ~p"/listings")}

      {:error, message} ->
        {:noreply,
         assign(socket, error: t("No changes saved. %{reason}", reason: error_text(message)))}
    end
  end

  def handle_event("remove_upload", %{"ref" => ref}, socket) do
    {:noreply, socket |> cancel_upload(:photos, ref) |> assign(error: nil)}
  end

  def handle_event("save", %{"listing" => attrs}, socket) do
    %{current_scope: s, listing: listing, live_action: action} = socket.assigns

    if action == :new or (action == :edit and not is_nil(listing)) do
      {socket, attrs} = locate(socket, attrs, false)

      case save_with_photos(socket, s, listing && listing.id, attrs) do
        {:ok, l} ->
          target =
            if Scope.allowed?(s, l.agent_id), do: ~p"/listings/#{l.id}", else: ~p"/listings"

          {:noreply, socket |> put_flash(:info, t("Listing saved.")) |> push_navigate(to: target)}

        {:error, message} ->
          {:noreply,
           assign(socket, error: error_text(message), form: to_form(attrs, as: :listing))}
      end
    else
      {:noreply, refresh(socket)}
    end
  end

  def handle_event(
        "transition",
        %{"status" => status},
        %{assigns: %{listing: %{id: id}}} = socket
      ) do
    case Inventory.transition(socket.assigns.current_scope, id, status) do
      {:ok, _} ->
        {:noreply,
         socket |> assign(error: nil) |> refresh() |> put_flash(:info, transition_message(status))}

      {:error, msg} ->
        {:noreply, assign(socket, error: error_text(msg))}
    end
  end

  defp update_draft(socket, values) do
    form = to_form(values, as: :listing)

    socket =
      if socket.assigns.recovery do
        socket
      else
        case Autosave.save(socket.assigns.current_scope, record_id(socket), values) do
          {:ok, time} -> assign(socket, saved_at: time)
          _ -> assign(socket, saved_at: nil)
        end
      end

    {:noreply, assign(socket, form: form, error: nil)}
  end

  # Run the same decision on submit if the user saves before the debounce finishes.
  defp locate(socket, values, manual?) do
    a = socket.assigns
    previous = a.form.params
    changed? = Enum.any?(~w(address area), &(values[&1] != previous[&1]))
    automatic? = match?({:matched, _}, a.location)
    pinned? = Enum.any?(~w(latitude longitude), &(values[&1] not in ["", nil]))

    coords_changed? =
      Enum.any?(~w(latitude longitude), &(to_string(values[&1]) != to_string(previous[&1])))

    cond do
      not edit_property?(a.listing, to_form(values, as: :listing), a.current_scope) ->
        {assign(socket, location: nil), values}

      manual? or coords_changed? ->
        {assign(socket, location: :manual), values}

      not changed? ->
        {socket, values}

      true ->
        case Geocoder.locate(values["address"], values["area"]) do
          {:ok, point} when (pinned? and not automatic?) or a.location == :manual ->
            {assign(socket, location: {:suggested, point}), values}

          {:ok, point} ->
            {assign(socket, location: {:matched, point}), put_pin(values, point)}

          reason ->
            values =
              if automatic?,
                do: Map.merge(values, %{"latitude" => "", "longitude" => ""}),
                else: values

            {assign(socket, location: if(values["address"] not in ["", nil], do: reason)), values}
        end
    end
  end

  defp put_pin(values, point) do
    Map.merge(values, %{
      "latitude" => to_string(point.latitude),
      "longitude" => to_string(point.longitude)
    })
  end

  defp save_with_photos(socket, scope, id, attrs) do
    case uploaded_entries(socket, :photos) do
      {_, []} ->
        uploads =
          consume_uploaded_entries(socket, :photos, fn %{path: path}, entry ->
            {:postpone, {entry.ref, path, entry.client_type}}
          end)

        files = Enum.map(uploads, fn {_, path, type} -> {path, type} end)

        refs =
          Map.new(Enum.with_index(uploads), fn {{ref, _, _}, index} ->
            {"file:" <> ref, "upload:#{index}"}
          end)

        resolve = fn key -> Map.get(refs, key, key) end

        attrs =
          attrs
          |> Map.put("photo_order", Enum.map(socket.assigns.order, resolve))
          |> Map.update("panorama", nil, resolve)

        Inventory.save(scope, id, attrs, files)

      _ ->
        {:error, t("Wait for the photos to finish uploading or remove invalid files.")}
    end
  end

  defp transition_message("published"), do: t("Listing published.")
  defp transition_message("withdrawn"), do: t("Listing withdrawn.")
  defp transition_message("archived"), do: t("Listing archived.")

  defp draft_name(%{"title" => title}) when title != "", do: title
  defp draft_name(_), do: t("Untitled")

  defp batch_actions(s) do
    actions = [
      {t("Set availability"), "date"},
      {t("Publish"), "published"},
      {t("Withdraw"), "withdrawn"}
    ]

    if Scope.manager?(s), do: actions ++ [{t("Reassign"), "assign"}], else: actions
  end

  defp error_text(msg) when is_binary(msg), do: msg
  defp error_text(_), do: t("This listing is unavailable. Check your assignment.")
  defp action_name("published"), do: t("Publish")
  defp action_name("withdrawn"), do: t("Withdraw")
  defp action_name("archived"), do: t("Archive")
  defp edit_property?(nil, form, _s), do: form[:space].value == "new"
  defp edit_property?(l, _form, s), do: Scope.allowed?(s, l.space.property.agent_id)

  defp new_room?(form),
    do:
      String.starts_with?(form[:space].value || "", "room:") or
        (form[:space].value == "new" and form[:space_type].value == "room")

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} active="listings">
      <div class="sq-staff stack">
        <%= cond do %>
          <% @live_action == :index -> %>
            <div class="page-head">
              <h1>{t("Listings")}</h1>
              <div class="actions">
                <a href="/">{t("Public portfolio ↗")}</a>
                <.link
                  :if={Scope.manager?(@current_scope)}
                  id="import-listings"
                  navigate="/transfer?tab=listings"
                >{t("Import CSV")}</.link>
                <.link
                  :if={!@bulk && !@empty}
                  id="edit-multiple"
                  class="button"
                  patch={~p"/listings?select=1"}
                >{t("Edit multiple")}</.link>
                <.link navigate={~p"/listings/new"} id="new-listing" class="button primary">{t(
                  "New listing"
                )}</.link>
              </div>
            </div>
            <p :if={@empty} class="empty">
              {t("No listings assigned. Create a draft to get started.")}
            </p>
            <.link :if={@pending} id="resume-new" navigate={~p"/listings/new?resume=1"}>{t(
              "Continue draft · %{name}",
              name: draft_name(@pending.fields)
            )}</.link>
            <.form
              for={@batch}
              phx-change="batch"
              phx-submit="apply_batch"
              id="bulk-listings"
              class="stack"
            >
              <div :if={@bulk} class="panel stack">
                <div class="actions stock-batch">
                  <.input
                    field={@batch[:action]}
                    type="select"
                    label={t("Action")}
                    options={batch_actions(@current_scope)}
                  />
                  <.input
                    :if={@batch[:action].value == "date"}
                    field={@batch[:available_from]}
                    label={t("Available from")}
                    type="date"
                    required
                  />
                  <.input
                    :if={@batch[:action].value == "assign"}
                    field={@batch[:agent_id]}
                    label={t("Assign to")}
                    type="select"
                    options={Enum.map(@agents, &{&1.name, &1.id})}
                    prompt={t("Choose agent")}
                    required
                  />
                  <button
                    id="apply-to-selected"
                    type="submit"
                    class="primary"
                    disabled={@selected == []}
                    data-confirm={t("Apply this change to all selected listings?")}
                  >{t("Apply to %{count} selected", count: length(@selected))}</button>
                  <.link patch={~p"/listings"}>{t("Cancel")}</.link>
                </div>
                <p :if={@error} role="alert" class="error">{@error}</p>
              </div>
              <div id="listings" phx-update="stream" class="sq-stock">
                <div :for={{dom_id, l} <- @streams.listings} id={dom_id} class="stock-item">
                  <input
                    :if={@bulk}
                    name="batch[ids][]"
                    type="checkbox"
                    value={l.id}
                    aria-label={t("Select %{title}", title: l.title)}
                    checked={to_string(l.id) in @selected}
                    disabled={l.status == "archived"}
                  />
                  <.link
                    navigate={~p"/listings/#{l.id}"}
                    class="sq-stock-row"
                  >
                    <img :if={l.photos != []} src={List.first(l.photos)} alt="" />
                    <span :if={l.photos == []} class="stock-no-photo">{t("No photo")}</span>
                    <div>
                      <strong>{l.title}</strong><small>{l.space.property.area} · {Inventory.space_name(
                        l.space
                      )}</small>
                    </div>
                    <div>
                      <strong>{Money.format(l.price)} {unit(l)}</strong><small>{t("From %{date}",
                        date: format_date(l.available_from)
                      )}</small>
                    </div>
                    <div>{@agent_names[l.agent_id]}</div>
                    <span class={["badge", l.status == "published" && "success"]}>{Inventory.status_label(
                      l.status
                    )}</span>
                  </.link>
                </div>
              </div>
            </.form>
          <% @live_action != :new && !@listing -> %>
            <div class="panel">
              <h1>{t("Listing unavailable")}</h1><a href="/listings">{t("View assigned listings")}</a>
            </div>
          <% @live_action == :preview -> %>
            <div class="page-head">
              <a href={~p"/listings/#{@listing.id}"}>← {t("Listing details")}</a><span class="badge">{t(
                "Staff preview · %{status}",
                status: Inventory.status_label(@listing.status)
              )}</span>
            </div>
            <.link
              :if={@home.photos == [] && @listing.status == "draft"}
              navigate={~p"/listings/#{@listing.id}/edit#listing-photos"}
            >{t("Add photos to complete this preview")}</.link>
            <div class="panel"><.home_details home={@home} today={@today} /></div>
          <% @live_action == :show -> %>
            <a href="/listings">← {t("Listings")}</a>
            <div class="page-head">
              <div>
                <h1>{@listing.title}</h1><span class="badge">{Inventory.status_label(@listing.status)}</span>
              </div>
              <div class="actions">
                <.link navigate={~p"/listings/#{@listing.id}/preview"} class="button">{t("Preview")}</.link>
                <.link
                  :if={@listing.status != "archived" && !@listing.space.property.sold}
                  navigate={~p"/listings/#{@listing.id}/edit"}
                  class="button"
                >{t("Edit")}</.link>
                <a
                  :if={@listing.status == "published"}
                  href={~p"/homes/#{@listing.id}"}
                  class="button"
                >{t("Public link ↗")}</a>
                <button
                  :for={target <- Inventory.transitions(@listing.status)}
                  :if={
                    target != "published" || (@listing.photos != [] && !@listing.space.property.sold)
                  }
                  id={"mark-#{target}"}
                  class={if target == "published", do: "primary", else: "danger"}
                  phx-click="transition"
                  phx-value-status={target}
                  data-confirm={
                    if target == "archived", do: t("Archive this listing? It will become read-only.")
                  }
                >{action_name(target)}</button>
              </div>
            </div>
            <p :if={@error} class="error" role="alert">{@error}</p>
            <div class="grid">
              <div class="panel stack">
                <img
                  :if={@listing.photos != []}
                  src={List.first(@listing.photos)}
                  class="sq-staff-photo"
                  alt={@listing.title}
                />
                <.link
                  :if={@listing.photos == [] && @listing.status == "draft"}
                  id="attach-photo"
                  class="button primary"
                  navigate={~p"/listings/#{@listing.id}/edit#listing-photos"}
                >{t("Add photos to publish")}</.link>
                <h2>{Money.format(@listing.price)} {unit(@listing)}</h2>
                <div>
                  {@home.area} · {ui_text(@home.property_type)} · {t("From %{date}",
                    date: format_date(@home.available_from)
                  )}
                </div>
                <div>{Enum.join(SquareWeb.HomeComponents.facts(@home), " · ")}</div>
                <div class="actions">
                  <a
                    :if={@listing.status == "published"}
                    id="brochure-link"
                    class="button"
                    href={~p"/brochure/#{@listing.id}"}
                  >{t("QR code and brochure")}</a>
                  <button
                    :if={!@listing.space.property.sold}
                    id="duplicate-listing"
                    type="button"
                    phx-click="duplicate"
                    phx-disable-with={t("Copying…")}
                  >{t("Copy as draft")}</button>
                  <.link
                    :if={@listing.status != "archived" && !@listing.space.property.sold}
                    navigate={"/assistant?listing_id=#{@listing.id}"}
                  >{t("Write description")}</.link>
                </div>
              </div>
              <div class="panel">
                <h2>{t("Private details")}</h2>
                <dl class="sq-info">
                  <dt>{t("Agent")}</dt><dd>{@agent_names[@listing.agent_id]}</dd>
                  <dt>{t("Owner")}</dt><dd>{@owner && @owner.name}</dd>
                  <dt>{t("Space")}</dt><dd>
                    {@listing.space.property.name} · {Inventory.space_name(@listing.space)}
                  </dd>
                  <dt>{t("Address")}</dt><dd>{@listing.space.property.address}</dd>
                  <dt>{t("Daily access")}</dt><dd>
                    {t("%{start} to %{finish}",
                      start: local_date(@listing.space.property.access_start, "%H:%M"),
                      finish: local_date(@listing.space.property.access_end, "%H:%M")
                    )}<br />{@listing.space.property.access_notes}
                  </dd>
                  <dt>{t("Notes")}</dt><dd>{@listing.notes || t("None")}</dd>
                </dl>
                <div class="actions">
                  <.link navigate={"/properties/#{@listing.space.property_id}"}>{t("Property history")}</.link>
                  <.link navigate={"/inbox?record=listing&id=#{@listing.id}"}>{t("Team notes")}</.link>
                </div>
              </div>
            </div>
            <div :if={@history != []} class="panel">
              <h2>{t("Listing history")}</h2>
              <p :for={event <- @history}>
                {local_date(Clock.local(event.at), "%d %b %Y %H:%M")} · {@agent_names[
                  event.actor_id
                ]} · {Activity.display_action(event.action)} · {Activity.display_detail(event)}
              </p>
            </div>
          <% true -> %>
            <a href={if @listing, do: ~p"/listings/#{@listing.id}", else: ~p"/listings"}>← {t(
              "Cancel"
            )}</a>
            <div class="page-head">
              <h1>{if @listing, do: t("Edit listing"), else: t("New listing")}</h1>
              <small :if={@saved_at} id="listing-saved">{t(
                "Text saved automatically. Reattach new photos if you leave."
              )}</small>
            </div>
            <div :if={@recovery} class="panel page-head" id="recover-listing">
              <strong>{t("Continue your changes from %{date}?",
                date: local_date(Clock.local(@recovery.saved_at), "%d %b %Y, %H:%M")
              )}</strong>
              <div class="actions">
                <button type="button" id="resume-listing" class="primary" phx-click="restore_draft">{t(
                  "Restore text"
                )}</button>
                <button type="button" id="discard-listing" phx-click="discard_draft">{t("Discard")}</button>
              </div>
            </div>
            <section
              :if={!@listing && @owner_options == [] && length(@space_options) == 1}
              class="panel stack"
            >
              <p>{t("Add the property owner first. Their details stay private.")}</p>
              <div>
                <.link
                  id="add-listing-owner"
                  class="button primary"
                  navigate={~p"/contacts?new=1&role=owner&from=listing"}
                >{t("Add an owner")}</.link>
              </div>
            </section>
            <.form
              :if={@listing || @owner_options != [] || length(@space_options) > 1}
              for={@form}
              id="listing-editor"
              phx-change="change"
              phx-submit="save"
              class="stack"
            >
              <section class="panel stack">
                <h2>{t("Property and space")}</h2>
                <p :if={@listing}>
                  {@listing.space.property.name} · {Inventory.space_name(@listing.space)}
                </p>
                <.input
                  :if={!@listing}
                  field={@form[:space]}
                  type="select"
                  options={@space_options}
                  label={t("Space")}
                />
                <div :if={edit_property?(@listing, @form, @current_scope)} class="stack">
                  <.link
                    :if={!@listing}
                    id="other-listing-owner"
                    class="row"
                    navigate={~p"/contacts?new=1&role=owner&from=listing"}
                  >{if @owner_options == [], do: t("Add an owner"), else: t("Add a different owner")}</.link>
                  <p :if={@listing} class="muted">
                    {t("Changes apply to all rooms and listings at this address.")}
                  </p>
                  <div class="grid">
                    <.input
                      field={@form[:name]}
                      phx-debounce="350"
                      label={t("Property name")}
                      required
                    />
                    <.input
                      field={@form[:owner_id]}
                      type="select"
                      label={t("Owner")}
                      options={@owner_options}
                      prompt={t("Select an owner")}
                      required
                    />
                    <.input
                      field={@form[:address]}
                      phx-debounce="350"
                      label={t("Private street address and unit")}
                      required
                    />
                    <.input field={@form[:area]} phx-debounce="350" label={t("Public area")} required />
                  </div>
                  <StockComponents.location form={@form} location={@location} />
                  <div class="grid">
                    <.input
                      field={@form[:property_type]}
                      type="select"
                      label={t("Property type")}
                      options={Enum.map(Inventory.types(), &{ui_text(&1), &1})}
                      required
                    />
                    <.input
                      :if={!@listing}
                      field={@form[:space_type]}
                      type="select"
                      label={t("Offer")}
                      options={[{t("Whole property"), "whole"}, {t("Room"), "room"}]}
                    />
                    <.input
                      field={@form[:access_start]}
                      type="time"
                      label={t("Daily access from")}
                      required
                    />
                    <.input
                      field={@form[:access_end]}
                      type="time"
                      label={t("Daily access until")}
                      required
                    />
                  </div>
                  <.input
                    field={@form[:access_notes]}
                    phx-debounce="350"
                    label={t("Private access instructions")}
                  />
                </div>
                <.input
                  :if={!@listing && new_room?(@form)}
                  field={@form[:room_name]}
                  phx-debounce="350"
                  label={t("Room name")}
                  required
                />
              </section>
              <section class="panel stack">
                <h2>{t("Advertisement")}</h2>
                <div class="grid">
                  <.input field={@form[:title]} phx-debounce="350" label={t("Public title")} required />
                  <.input
                    :if={Scope.manager?(@current_scope)}
                    field={@form[:agent_id]}
                    type="select"
                    label={t("Assigned to")}
                    options={Enum.map(@agents, &{&1.name, &1.id})}
                    required
                  />
                  <.input
                    :if={!@listing}
                    field={@form[:transaction]}
                    type="select"
                    label={t("Transaction")}
                    options={[{t("For rent"), "rent"}, {t("For sale"), "sale"}]}
                  />
                  <.input :if={@listing} field={@form[:transaction]} type="hidden" />
                  <.input
                    field={@form[:price]}
                    phx-debounce="350"
                    type="number"
                    min="0.01"
                    step="0.01"
                    label={t("Asking price (RM)")}
                    required
                  />
                  <.input
                    :if={@form[:transaction].value == "rent"}
                    field={@form[:period]}
                    type="select"
                    label={t("Rent per")}
                    options={[{t("month"), "month"}, {t("week"), "week"}, {t("year"), "year"}]}
                  />
                  <.input
                    :if={@form[:transaction].value == "sale"}
                    field={@form[:period]}
                    type="hidden"
                    value="month"
                  />
                  <.input
                    field={@form[:available_from]}
                    type="date"
                    label={t("Available from")}
                    required
                  />
                </div>
                <StockComponents.measurements form={@form} />
                <.input
                  field={@form[:features]}
                  phx-debounce="350"
                  label={t("Public features, separated by commas")}
                  placeholder={t("Balcony, gym, pool")}
                />
                <StockComponents.copy_fields form={@form} />
                <StockComponents.gallery
                  form={@form}
                  photos={@uploads.photos}
                  order={@order}
                  options={@photo_options}
                />
                <.input
                  field={@form[:notes]}
                  phx-debounce="350"
                  label={t("Private notes")}
                  type="textarea"
                  rows="2"
                />
              </section>
              <p :if={@error} class="error" role="alert">{@error}</p>
              <div class="actions">
                <button class="primary" type="submit" phx-disable-with={t("Saving…")}>{if @listing,
                  do: t("Save changes"),
                  else: t("Create draft")}</button>
                <span :if={@listing && @listing.status == "published"} class="muted">{t(
                  "Changes appear immediately on the public site."
                )}</span>
              </div>
            </.form>
        <% end %>
      </div>
    </Layouts.app>
    """
  end
end
