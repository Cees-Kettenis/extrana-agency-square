defmodule SquareWeb.MaintenancePortal do
  use SquareWeb, :live_component
  alias Square.{Maintenance, Money}
  alias SquareWeb.MaintenanceUploads, as: Uploads
  import SquareWeb.MaintenanceComponents

  def mount(socket) do
    {:ok, socket |> Uploads.prepare([:issue]) |> assign(result: nil, error: nil, report: nil)}
  end

  def update(assigns, socket) do
    {:ok, socket |> assign(assigns) |> reload()}
  end

  defp reload(socket) do
    case Maintenance.portal(socket.assigns.token) do
      nil ->
        socket |> assign(role: nil, report: nil) |> stream(:repairs, [], reset: true)

      data ->
        default =
          case data.options do
            [{_, id} | _] -> %{"tenancy_id" => id}
            _ -> %{}
          end

        rows =
          Enum.map(data.repairs, fn r ->
            Map.put(r, :review, to_form(%{}, as: :decision, id: "decision-#{r.id}"))
          end)

        socket
        |> assign(
          role: data.role,
          options: data.options,
          empty: rows == [],
          report: socket.assigns.report || to_form(default, as: :report)
        )
        |> stream(:repairs, rows, reset: true)
    end
  end

  def handle_event("edit-report", %{"report" => attrs}, socket) when is_map(attrs) do
    {:noreply, assign(socket, report: to_form(attrs, as: :report), result: nil)}
  end

  def handle_event("remove-photo", %{"ref" => ref}, socket),
    do: {:noreply, Uploads.remove(socket, ref)}

  def handle_event("report", %{"report" => attrs}, socket) when is_map(attrs) do
    result =
      Uploads.submit(
        socket,
        [:issue],
        &Maintenance.tenant_report(socket.assigns.token, attrs, &1)
      )

    respond(socket, result, t("Your agent received the repair request."))
  end

  def handle_event(
        "review",
        %{"id" => id, "revision" => revision, "choice" => choice} = params,
        socket
      ) do
    note =
      case params["decision"] do
        %{"note" => value} -> value
        _ -> ""
      end

    result = Maintenance.decide(socket.assigns.token, id, revision, choice, note)

    respond(
      socket,
      result,
      if(choice == "approve",
        do: t("Quote approved. Your agent can book the repair."),
        else: t("Your agent has been asked for a revised quote.")
      )
    )
  end

  def handle_event(_, _, socket), do: {:noreply, reload(socket)}

  defp respond(socket, {:ok, _}, message) do
    send(self(), :changed)
    {:noreply, socket |> assign(error: nil, result: message, report: nil) |> reload()}
  end

  defp respond(socket, {:error, error}, _),
    do: {:noreply, socket |> assign(error: error, result: nil) |> reload()}

  def render(assigns) do
    ~H"""
    <div id="repairs">
      <section :if={@role && (!@empty || @options != [])} class="stack panel">
        <h2>{t("Maintenance")}</h2>
        <p :if={@error} role="alert" class="error">{ui_text(@error)}</p>
        <p :if={@result} role="status" class="success">{@result}</p>
        <details
          :if={@role == "tenant" && @options != []}
          open={@empty || @error != nil}
          id="report-problem"
        >
          <summary>{t("Report a problem")}</summary>
          <.form
            for={@report}
            class="stack"
            id="tenant-report"
            phx-target={@myself}
            phx-submit="report"
            phx-change="edit-report"
          >
            <.input
              field={@report[:tenancy_id]}
              type="select"
              options={@options}
              label={t("Home")}
              required
            />
            <.input
              field={@report[:issue]}
              type="textarea"
              label={t("What needs fixing?")}
              rows="3"
              required
              maxlength="1000"
            />
            <.photo_input upload={@uploads.issue} target={@myself} label={t("Photo of the problem")} />
            <p class="muted">
              {t("The agent and owner can see this report and photo. Leave out personal details.")}
            </p>
            <div>
              <button class="primary" phx-disable-with={t("Submitting…")}>{t("Submit request")}</button>
            </div>
          </.form>
        </details>
        <div id="portal-repairs" phx-update="stream">
          <article :for={{id, r} <- @streams.repairs} id={id} class="repair-item">
            <div class="page-head">
              <h3>{r.property}</h3>
              <span class="badge">{label(r.status)}</span>
            </div>
            <.details r={r} role={@role} token={@token} />
            <.form
              :if={@role == "owner" && r.status == "quoted"}
              for={r.review}
              class="stack"
              id={"review-quote-#{r.id}"}
              phx-target={@myself}
              phx-submit="review"
              phx-value-id={r.id}
              phx-value-revision={r.revision}
            >
              <.input field={r.review[:note]} label={t("Note to agent (optional)")} maxlength="500" />
              <div class="actions">
                <button
                  id={"approve-#{r.id}"}
                  class="primary"
                  name="choice"
                  value="approve"
                  data-confirm={
                    t("Approve this work for up to %{amount}?", amount: Money.format(r.quote))
                  }
                >{t("Approve quote")}</button>
                <button name="choice" value="decline" id={"decline-#{r.id}"}>{t("Request changes")}</button>
              </div>
            </.form>
          </article>
        </div>
      </section>
    </div>
    """
  end
end
