defmodule SquareWeb.ConversionLive do
  use SquareWeb, :live_view
  alias Square.{Clock, Conversion, Dashboard, Money, Scope}

  def mount(%{"id" => raw} = params, _, socket) do
    s = socket.assigns.current_scope
    id = Dashboard.id(raw) || 0
    review = Conversion.review(s, id)

    case review do
      nil ->
        {:ok,
         socket
         |> put_flash(:error, t("Choose an assigned, won rental enquiry."))
         |> redirect(to: "/enquiries")}

      %{enquiry: %{tenancy_id: tid}} when not is_nil(tid) ->
        {:ok, redirect(socket, to: "/rentals/#{tid}")}

      %{listing: nil} ->
        {:ok,
         socket
         |> put_flash(:error, t("The listing is no longer available."))
         |> redirect(to: "/enquiries/#{id}")}

      r ->
        start =
          Enum.max(
            [r.enquiry.move_in || Clock.today(s), Clock.today(s), r.listing.available_from],
            Date
          )

        form = %{
          "start_date" => Date.to_iso8601(start),
          "end_date" => Date.shift(start, year: 1, day: -1) |> Date.to_iso8601(),
          "rent" => if(r.listing.period == "month", do: Money.input(r.listing.price), else: ""),
          "deposit" => "0",
          "billing_day" => "1"
        }

        form =
          if params["draft"],
            do: Map.merge(form, Square.Assistant.terms(s, id, params["draft"])),
            else: form

        {:ok,
         assign(socket,
           page_title: t("Review tenancy"),
           review: r,
           co_tenants: Conversion.co_tenants(s, r),
           id: id,
           request_id: Ecto.UUID.generate(),
           form: to_form(form, as: :terms),
           error: nil,
           agent: Scope.fetch(s.agency_id, r.enquiry.agent_id)
         )}
    end
  end

  def refresh(socket) do
    %{current_scope: s, id: id, review: original} = socket.assigns

    case Conversion.review(s, id) do
      %{enquiry: %{tenancy_id: tid}} when not is_nil(tid) ->
        push_navigate(socket, to: "/rentals/#{tid}")

      ^original ->
        socket

      _ ->
        socket
        |> put_flash(:error, t("The enquiry or listing changed. Review it before continuing."))
        |> push_navigate(to: "/enquiries/#{id}")
    end
  end

  def handle_event("activate", %{"terms" => params}, socket) do
    a = socket.assigns

    result =
      with {:ok, start} <- Date.from_iso8601(params["start_date"] || ""),
           {:ok, last} <- Date.from_iso8601(params["end_date"] || ""),
           {:ok, rent} <- Money.parse(params["rent"]),
           {:ok, deposit} <- Money.parse(params["deposit"]) do
        Conversion.activate(a.current_scope, a.id, %{
          request_id: a.request_id,
          co_tenant_ids: Enum.map(List.wrap(params["co_tenant_ids"]), &Dashboard.id/1),
          start_date: start,
          end_date: last,
          rent: rent,
          deposit: deposit,
          billing_day: Dashboard.id(params["billing_day"])
        })
      end

    case result do
      {:ok, t} ->
        {:noreply,
         socket
         |> put_flash(:info, t("Tenancy activated and first rent charge issued."))
         |> push_navigate(to: "/rentals/#{t.id}")}

      {:error, reason} ->
        {:noreply, assign(socket, error: message(reason), form: to_form(params, as: :terms))}
    end
  end

  defp message(reason) when is_binary(reason), do: reason
  defp message(:too_early), do: t("Choose a date on or after the advertised availability.")

  defp message(:unavailable),
    do:
      t("This space is no longer available for those dates. Check the listing and tenancy dates.")

  defp message(:already_converted),
    do: t("This enquiry already has a tenancy. Return to the enquiry to open it.")

  defp message(_), do: t("Check the dates, amounts and assignment. Nothing was changed.")

  defp unit("month"), do: t("month")
  defp unit("week"), do: t("week")
  defp unit("year"), do: t("year")

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} active="enquiries">
      <div class="stack">
        <a href={"/enquiries/#{@id}"}>{t("← Back to enquiry")}</a>
        <h1>{t("Review tenancy")}</h1>
        <section class="panel grid">
          <div>
            <p class="eyebrow">{t("Rental space")}</p><h3>{@review.enquiry.listing_title}</h3><p>
              {t("%{price} per %{period} · Available from %{date}",
                price: Money.format(@review.listing.price),
                period: unit(@review.listing.period),
                date: local_date(@review.listing.available_from, "%-d %B %Y")
              )}
            </p>
          </div>
          <div>
            <p class="eyebrow">{t("Tenant")}</p><h3>{@review.tenant.name}</h3><p>
              {t("Assigned to %{agent}", agent: @agent.name)}
            </p>
          </div>
          <div>
            <p class="eyebrow">{t("Owner")}</p><h3>{@review.owner.name}</h3>
          </div>
        </section>
        <.form for={@form} id="conversion" phx-submit="activate" class="stack panel">
          <div class="page-head">
            <h2>{t("Rental terms")}</h2>
            <.link navigate={"/assistant?enquiry_id=#{@id}&tool=terms"}>{t("Read from document")}</.link>
          </div>
          <details :if={@co_tenants != []}>
            <summary>{t("Add existing co-tenants")}</summary>
            <p class="muted">
              {t("Simulated rent notices go to %{name} as the primary tenant.",
                name: @review.tenant.name
              )}
            </p>
            <label :for={person <- @co_tenants}>
              <input
                type="checkbox"
                name="terms[co_tenant_ids][]"
                value={person.id}
                checked={to_string(person.id) in List.wrap(@form[:co_tenant_ids].value)}
              />
              {person.name}
            </label>
          </details>
          <div class="grid">
            <.input field={@form[:start_date]} label={t("First day")} type="date" required />
            <.input field={@form[:end_date]} label={t("Last day (inclusive)")} type="date" required />
          </div>
          <div class="grid">
            <.input
              field={@form[:rent]}
              label={t("Monthly rent (RM)")}
              type="number"
              min="0.01"
              step="0.01"
              required
            />
            <.input
              field={@form[:deposit]}
              label={t("Separate deposit (RM)")}
              type="number"
              min="0"
              step="0.01"
              required
            />
            <.input
              field={@form[:billing_day]}
              label={t("Billing day")}
              type="number"
              min="1"
              max="31"
              required
            />
          </div>
          <p>
            {t(
              "Full rent applies to each calendar month, including partial months. The due day adjusts to month end and stays within the term."
            )}
          </p>
          <p class="muted">
            {t(
              "Activation issues the first charge, withdraws conflicting rental adverts and flags affected enquiries. The deposit stays outside the ledger."
            )}
          </p>
          <p :if={@error} role="alert" class="error">{@error}</p>
          <div class="actions">
            <button class="primary" phx-disable-with={t("Checking availability…")}>{t(
              "Activate tenancy"
            )}</button><a
              class="button"
              href={"/enquiries/#{@id}"}
            >{t("Cancel")}</a>
          </div>
        </.form>
      </div>
    </Layouts.app>
    """
  end
end
