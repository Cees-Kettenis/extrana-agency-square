defmodule SquareWeb.AssistantLive do
  use SquareWeb, :live_view

  alias Square.{Assistant, Clock}
  alias Square.Assistant.{Reader, Terms, Writing}

  @tools %{
    "listing" => t_mark("Listing description"),
    "reply" => t_mark("Draft reply"),
    "note" => t_mark("Add note"),
    "summary" => t_mark("Handover"),
    "terms" => t_mark("Read tenancy terms"),
    "agreement" => t_mark("Tenancy agreement")
  }
  @languages [{"English", "en"}, {"Bahasa Melayu", "ms"}, {"简体中文", "zh"}]

  def mount(_, _, socket) do
    {:ok,
     socket
     |> assign(
       page_title: t("Writing assistant"),
       tools: @tools,
       languages: @languages,
       error: nil,
       notice: nil
     )
     |> allow_upload(:voice,
       accept: ~w(audio/* .webm),
       max_entries: 1,
       max_file_size: 8_000_000
     )
     |> allow_upload(:document,
       accept: ~w(.pdf .txt .jpg .jpeg .png),
       max_entries: 1,
       max_file_size: 5_000_000
     )}
  end

  def handle_params(params, _, socket) do
    s = socket.assigns.current_scope
    socket = assign(socket, params: params)

    case Assistant.open(s, params) do
      :index ->
        {:noreply, assign(socket, item: nil, choices: Assistant.choices(s), choice: to_form(%{}))}

      nil ->
        {:noreply, unavailable(socket)}

      item ->
        {:noreply,
         assign(socket,
           item: item,
           draft: Assistant.saved(s, item),
           form: to_form(initial(item, s), as: :draft),
           input: to_form(%{}, as: :source),
           voice: item.tool == "note" and Reader.voice?(),
           page_title: ui_text(@tools[item.tool])
         )}
    end
  end

  defp initial(%{tool: "note"} = item, s) do
    %{
      "body" => "",
      "next_action" => item.next_action,
      "follow_up" => item.follow_up || Date.add(Clock.today(s), 1)
    }
  end

  defp initial(%{tool: "terms"}, _), do: %{}
  defp initial(item, _), do: %{"body" => item.body}

  def refresh(socket) do
    %{current_scope: s, params: params} = socket.assigns

    case Assistant.open(s, params) do
      :index ->
        assign(socket, choices: Assistant.choices(s))

      nil ->
        unavailable(socket)

      item when item == socket.assigns.item ->
        socket

      _ ->
        socket
        |> put_flash(:error, t("The record changed. Review the latest details."))
        |> push_navigate(to: socket.assigns.item.back)
    end
  end

  defp unavailable(socket),
    do:
      socket
      |> put_flash(:error, t("This record is unavailable. Check its assignment."))
      |> push_navigate(to: "/assistant")

  def handle_event(_, _, %{assigns: %{item: nil}} = socket), do: {:noreply, socket}

  def handle_event("edit", %{"draft" => p}, %{assigns: %{item: %{tool: "note"} = item}} = socket) do
    # The follow-up inputs appear only after opening the checkbox. Prefill them once.
    fields =
      if p["schedule"] == "true" and not Map.has_key?(p, "next_action") do
        s = socket.assigns.current_scope
        suggestion = Assistant.suggested_action(s, p["body"] || "")
        initial(item, s) |> Map.merge(suggestion) |> Map.merge(p)
      else
        p
      end

    {:noreply, edit(socket, fields)}
  end

  def handle_event("edit", %{"draft" => p}, socket), do: {:noreply, edit(socket, p)}

  def handle_event(
        "record-reply",
        _,
        %{assigns: %{item: %{tool: "reply", first_reply: true} = item}} = socket
      ) do
    case Square.CRM.record_reply(socket.assigns.current_scope, item.id) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, t("Reply recorded. Enquiry moved to Contacted."))
         |> push_navigate(to: item.back)}

      {:error, _} ->
        {:noreply, refresh(socket)}
    end
  end

  def handle_event("input", %{"source" => p}, socket),
    do: {:noreply, assign(socket, input: to_form(Map.take(p, ["text"]), as: :source), error: nil)}

  def handle_event("restore", _, socket) do
    case Assistant.saved(socket.assigns.current_scope, socket.assigns.item) do
      nil ->
        {:noreply, failure(socket, t("That draft is no longer available."))}

      draft ->
        {:noreply,
         edit(socket, draft.fields, t("Draft loaded. Check the details before using it."))}
    end
  end

  def handle_event("discard", _, socket) do
    %{current_scope: s, item: item} = socket.assigns

    case Assistant.discard(s, item) do
      {:ok, _} ->
        {:noreply, socket |> assign(draft: nil) |> edit(initial(item, s), t("Draft deleted."))}

      {:error, reason} ->
        {:noreply, failure(socket, reason)}
    end
  end

  def handle_event("save", %{"draft" => params}, socket) do
    %{current_scope: s, item: item} = socket.assigns
    socket = edit(socket, params)

    case Assistant.save(s, item, params) do
      {:ok, id} when item.tool == "terms" ->
        {:noreply, push_navigate(socket, to: "/convert/#{item.id}?draft=#{id}")}

      {:ok, _} ->
        {:noreply,
         assign(socket, draft: Assistant.saved(s, item), notice: t("Draft saved for you."))}

      {:error, msg} ->
        {:noreply, failure(socket, msg)}
    end
  end

  def handle_event("apply", _, socket) do
    %{current_scope: s, item: item, form: form} = socket.assigns

    case Assistant.apply_review(s, item, form.params) do
      {:ok, path} ->
        {:noreply,
         socket
         |> put_flash(
           :info,
           if(item.tool == "listing", do: t("Description updated."), else: t("Note added."))
         )
         |> push_navigate(to: path)}

      {:error, msg} ->
        {:noreply, failure(socket, msg)}
    end
  end

  def handle_event("remove", _, socket) do
    key = if socket.assigns.item.tool == "note", do: :voice, else: :document

    cleared =
      Enum.reduce(socket.assigns.uploads[key].entries, socket, fn entry, acc ->
        cancel_upload(acc, key, entry.ref)
      end)

    {:noreply, assign(cleared, error: nil)}
  end

  def handle_event(
        "summarize",
        %{"source" => %{"text" => text}},
        %{assigns: %{item: %{tool: "summary"}}} = socket
      ) do
    original = socket.assigns.form.params["body"] || ""
    highlights = Writing.highlights(text)
    combined = String.trim(original <> "\n\nConversation\n" <> highlights)

    cond do
      highlights == "" ->
        {:noreply,
         failure(socket, t("Include a question, price, preference, viewing or next step."))}

      String.contains?(original, highlights) ->
        {:noreply, failure(socket, t("Those lines are already in the handover."))}

      String.length(combined) > Assistant.limit("summary") ->
        {:noreply, failure(socket, t("Shorten the conversation or the handover first."))}

      true ->
        {:noreply,
         socket
         |> assign(input: to_form(%{}, as: :source))
         |> edit(%{"body" => combined}, t("Review the selected lines in context before sharing."))}
    end
  end

  def handle_event("read", params, %{assigns: %{item: %{tool: "terms"}}} = socket) do
    source = get_in(params, ["source", "text"]) || ""

    result =
      case socket.assigns.uploads.document.entries do
        [] -> {:ok, Terms.extract(source)}
        _ -> read(socket, :document, &Reader.document/1)
      end

    case result do
      {:ok, fields} when map_size(fields) > 0 ->
        {:noreply,
         socket
         |> assign(input: to_form(%{}, as: :source))
         |> edit(
           fields,
           t(
             "Check each amount and date against your document. Missing or conflicting fields stay blank."
           )
         )}

      {:ok, _} ->
        {:noreply,
         failure(
           socket,
           t("No terms found. Use the labels below, one per line, or fill in the fields.")
         )}

      {:error, msg} ->
        {:noreply, failure(socket, msg)}
    end
  end

  def handle_event("transcribe", _, %{assigns: %{item: %{tool: "note"}, voice: true}} = socket) do
    case read(socket, :voice, &Reader.voice/1) do
      {:ok, text} ->
        original = socket.assigns.form.params
        body = String.trim(original["body"] <> "\n" <> text)
        note = Map.put(original, "body", body)

        suggestion =
          if original["schedule"] == "true",
            do: %{},
            else: Assistant.suggested_action(socket.assigns.current_scope, text)

        {:noreply,
         edit(
           socket,
           Map.merge(note, suggestion),
           t("Check the transcript and any suggested follow-up before saving.")
         )}

      {:error, msg} ->
        {:noreply, failure(socket, msg)}
    end
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  defp edit(socket, params, notice \\ nil),
    do: assign(socket, form: to_form(params, as: :draft), notice: notice, error: nil)

  defp failure(socket, msg) when is_binary(msg), do: assign(socket, error: msg, notice: nil)

  defp failure(socket, _),
    do:
      failure(socket, t("Could not save these details. Reopen the record and check your access."))

  defp read(socket, kind, fun) do
    case uploaded_entries(socket, kind) do
      {[_], []} ->
        [result] =
          consume_uploaded_entries(socket, kind, fn %{path: path}, _ -> {:ok, fun.(path)} end)

        result

      _ ->
        {:error, t("Choose one supported file and wait for it to finish uploading.")}
    end
  end

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} active="assistant">
      <div class="writer stack">
        <%= if @item do %>
          <div class="page-head no-print">
            <div>
              <.link navigate={@item.back}>← {back_label(@item.key)}</.link>
              <h1>{@item.title}</h1>
            </div>
            <.link navigate="/assistant">{t("Change record")}</.link>
          </div>
          <nav :if={length(@item.tools) > 1} class="actions" aria-label={t("Enquiry tools")}>
            <.link
              :for={tool <- @item.tools}
              id={"writer-#{tool}"}
              navigate={Assistant.path(@item, tool, @item.language)}
              class="button"
              aria-current={tool == @item.tool && "page"}
            >{ui_text(@tools[tool])}</.link>
          </nav>
          <section class="panel stack">
            <div
              :if={@item.tool in ["reply", "listing"]}
              class="actions"
              role="group"
              aria-labelledby="draft-language"
            >
              <span class="muted" id="draft-language">{t("Draft language")}</span>
              <.link
                :for={{label, code} <- @languages}
                id={"write-#{code}"}
                lang={code}
                class="button"
                navigate={Assistant.path(@item, @item.tool, code)}
                aria-current={code == @item.language && "page"}
              >{label}</.link>
            </div>

            <SquareWeb.CRMComponents.customer_request
              :if={@item.tool == "reply" && @item.existing}
              message={@item.existing}
            />
            <details :if={@item.tool == "listing" && @item.existing}>
              <summary>{t("Current description")}</summary>
              <p>{@item.existing}</p>
            </details>
            <p :if={@item.tool == "listing" && @item.language != "en"} class="muted">
              {t("Check names and custom features. Some may remain in the original language.")}
            </p>
            <p :if={@item.tool == "agreement"} class="muted no-print">
              {t(
                "Check the terms and add any agreed clauses before printing. Editing this draft leaves the ledger unchanged."
              )}
            </p>
            <details :if={@item.tool == "summary"}>
              <summary>{t("Include a conversation")}</summary>
              <.form for={@input} id="conversation-source" phx-submit="summarize" class="stack">
                <.input
                  field={@input[:text]}
                  type="textarea"
                  label={t("Paste one message per line")}
                  rows="4"
                  maxlength="12000"
                  required
                />
                <div><button id="include-highlights">{t("Add key lines")}</button></div>
              </.form>
            </details>

            <.form
              :if={@item.tool == "terms"}
              for={@input}
              id="terms-source"
              phx-submit="read"
              phx-change="input"
              class="stack"
            >
              <.input
                field={@input[:text]}
                label={t("Paste terms or upload a file")}
                type="textarea"
                rows="3"
                maxlength="24000"
                placeholder={t("Monthly rent RM…\nDeposit RM…\nFirst day DD/MM/YYYY")}
              />
              <.upload_input
                upload={@uploads.document}
                label={t("Text PDF (first five pages), TXT, JPEG or PNG · up to 5 MB")}
              />
              <div>
                <button id="read-terms" phx-disable-with={t("Reading…")}>{t("Fill from document")}</button>
              </div>
            </.form>
            <.form
              :if={@voice}
              for={@input}
              id="voice-source"
              phx-submit="transcribe"
              phx-change="input"
              class="stack"
            >
              <.upload_input
                upload={@uploads.voice}
                label={t("English voice note · MP3, M4A, WAV, WebM or OGG · 2 minutes, 8 MB")}
              />
              <div :if={@uploads.voice.entries != []}>
                <button id="transcribe" phx-disable-with={t("Transcribing…")}>{t(
                  "Transcribe on this server"
                )}</button>
              </div>
            </.form>
            <div :if={@draft} class="row no-print">
              <button
                id="restore-draft"
                type="button"
                phx-click="restore"
                data-confirm={t("Replace the current text with your saved draft?")}
              >{t("Load saved draft")}</button>
              <small class="muted">{local_date(
                Clock.local(@draft.saved_at),
                "%-d %B %Y · %H:%M"
              )}</small>
              <button
                type="button"
                id="discard-draft"
                phx-click="discard"
                data-confirm={t("Delete this private draft and reset the editor?")}
              >{t("Delete draft")}</button>
            </div>
            <p :if={@notice} id="writer-notice" role="status" class="success">{@notice}</p>
            <p :if={@error} id="writer-error" role="alert" class="error">{@error}</p>

            <.form
              for={@form}
              class="stack no-print"
              id="writing-form"
              phx-submit="save"
              phx-change="edit"
            >
              <%= if @item.tool=="terms" do %>
                <div class="grid">
                  <.input field={@form[:start_date]} type="date" label={t("First day")} required />
                  <.input field={@form[:end_date]} type="date" label={t("Last day")} required />
                  <.input
                    field={@form[:rent]}
                    type="number"
                    min="0.01"
                    step="0.01"
                    label={t("Monthly rent (RM)")}
                    required
                  />
                  <.input
                    field={@form[:deposit]}
                    type="number"
                    min="0"
                    step="0.01"
                    label={t("Deposit (RM)")}
                    required
                  />
                  <.input
                    field={@form[:billing_day]}
                    type="number"
                    min="1"
                    max="31"
                    label={t("Billing day")}
                    required
                  />
                </div>
                <div>
                  <button id="use-terms" class="primary">{t("Continue to tenancy review")}</button>
                </div>
              <% else %>
                <.input
                  field={@form[:body]}
                  lang={@item.tool in ["reply", "listing"] && @item.language}
                  label={
                    if @item.tool == "reply",
                      do: t("Reply to %{name}", name: @item.customer),
                      else: editor_label(@item.tool)
                  }
                  type="textarea"
                  rows={if @item.tool == "agreement", do: 18, else: 7}
                  maxlength={Assistant.limit(@item.tool)}
                  required
                />
                <%= if @item.tool=="note" do %>
                  <.input field={@form[:schedule]} type="checkbox" label={t("Set a follow-up")} />
                  <div :if={@form[:schedule].value == "true"} class="grid">
                    <.input
                      field={@form[:next_action]}
                      label={t("Next action")}
                      required
                      maxlength="200"
                    />
                    <.input
                      field={@form[:follow_up]}
                      type="date"
                      label={t("Follow-up date")}
                      required
                    />
                  </div>
                <% end %>
                <p :if={@item.tool == "listing" && @item.published} class="muted">
                  {t("Updating this description changes the public listing immediately.")}
                </p>
                <p :if={@item.tool == "reply"} id="reply-instructions" class="muted">
                  {t(
                    "Copy this reply into WhatsApp or email and send it there. Saving a draft keeps it private."
                  )}
                </p>
                <div class="actions">
                  <button
                    :if={@item.tool in ["note", "listing"]}
                    type="button"
                    id="apply-draft"
                    class="primary"
                    phx-click="apply"
                    data-confirm={
                      if @item.tool == "listing" && @item.published,
                        do: t("Replace this language’s public description?")
                    }
                    phx-disable-with={t("Saving…")}
                  >{if @item.tool == "listing", do: t("Update description"), else: t("Add to enquiry")}</button>
                  <button
                    :if={@item.tool != "note"}
                    type="button"
                    id="copy-draft"
                    data-source="draft_body"
                    phx-click={JS.dispatch("square:copy")}
                    class={@item.tool in ["reply", "summary"] && "primary"}
                  >{if @item.tool == "reply", do: t("Copy reply"), else: t("Copy text")}</button>
                  <button
                    :if={@item.tool == "agreement"}
                    type="button"
                    id="print-draft"
                    class="primary"
                    phx-click={JS.dispatch("square:print")}
                  >{t("Print or save PDF")}</button>
                  <button id="save-draft" phx-disable-with={t("Saving…")}>{t("Save private draft")}</button>
                  <button
                    :if={@item.tool == "reply" && @item.first_reply}
                    type="button"
                    id="record-reply"
                    phx-click="record-reply"
                    phx-disable-with={t("Saving…")}
                    data-confirm={
                      t("Have you sent the reply yourself? This will mark the enquiry as Contacted.")
                    }
                  >{t("Mark as replied")}</button>
                  <.link
                    :if={@item.tool == "reply" && @item.viewing_link}
                    id="assistant-viewing"
                    navigate={elem(@item.viewing_link, 1)}
                  >{ui_text(elem(@item.viewing_link, 0))} →</.link>
                </div>
              <% end %>
            </.form>
            <p :if={@item.tool == "agreement"} class="writer-print">{@form[:body].value}</p>
          </section>
        <% else %>
          <h1>{t("Writing assistant")}</h1>
          <section :for={{field, label, options, url} <- @choices} class="panel">
            <.form
              :if={options != []}
              for={@choice}
              id={"choose-#{field}"}
              action="/assistant"
              method="get"
              class="actions"
            >
              <.input
                field={@choice[field]}
                type="select"
                label={label}
                prompt={t("Choose a record")}
                options={options}
                required
              />
              <button class="primary">{t("Start")}</button>
            </.form>
            <div :if={options == []} class="page-head">
              <h2>{label}</h2><.link navigate={url}>{open_label(url)} →</.link>
            </div>
          </section>
        <% end %>
      </div>
    </Layouts.app>
    """
  end

  defp back_label("listing_id"), do: t("Back to listing")
  defp back_label("enquiry_id"), do: t("Back to enquiry")
  defp back_label("tenancy_id"), do: t("Back to tenancy")

  defp open_label("/listings"), do: t("Open listings")
  defp open_label("/enquiries"), do: t("Open enquiries")
  defp open_label("/rentals"), do: t("Open rentals")

  defp editor_label("note"), do: t("Note for the team")
  defp editor_label("summary"), do: t("Internal handover · may include private notes")
  defp editor_label("agreement"), do: t("Tenancy agreement")
  defp editor_label("listing"), do: t("Listing description")

  defp upload_input(assigns) do
    ~H"""
    <div>
      <label for={@upload.ref} class="muted">{@label}</label>
      <.live_file_input upload={@upload} />
      <div :if={@upload.entries != []} class="row">
        <span
          :if={
            @upload.errors != [] || Enum.any?(@upload.entries, &(upload_errors(@upload, &1) != []))
          }
          class="error"
        >{t("Choose one supported file within the size limit.")}</span>
        <button type="button" id={"remove-#{@upload.name}"} phx-click="remove">{t("Remove")}</button>
      </div>
    </div>
    """
  end
end
