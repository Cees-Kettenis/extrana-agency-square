defmodule SquareWeb.OwnerLive do
  use SquareWeb, :live_view
  import SquareWeb.CRMComponents
  alias Square.{CRM, Activity}

  def handle_params(params, _uri, socket) do
    {:noreply,
     socket
     |> assign(
       stage: params["stage"] || "all",
       page_title: t("Owners")
     )
     |> refresh()}
  end

  def refresh(%{assigns: %{current_scope: s, stage: stage}} = socket) do
    socket = assign(socket, :agents, agents(s))

    owners =
      for c <- CRM.contacts(s), "owner" in c.roles, stage == "all" or c.owner_stage == stage do
        last = List.first(Activity.list(s, "contact", c.id))

        Map.put(
          c,
          :last,
          if(last, do: Activity.display_detail(last), else: t("No conversation yet"))
        )
      end

    socket |> stream(:owners, owners, reset: true)
  end

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} active="owners">
      <div class="crm stack">
        <div class="page-head">
          <h1>{t("Owner pipeline")}</h1>
          <div class="actions">
            <.link class="button" navigate="/messages">{t("Draft outreach")}</.link>
            <.link
              id="add-owner"
              class="button primary"
              navigate={~p"/contacts?new=1&role=owner&from=owners&stage=#{@stage}"}
            >{t("Add owner")}</.link>
          </div>
        </div>
        <div class="crm-tabs" aria-label={t("Filter owner stage")}>
          <.link
            :for={stage <- ["all" | CRM.owner_stages()]}
            patch={"/owners?stage=#{stage}"}
            aria-current={@stage == stage && "true"}
            class={@stage == stage && "selected"}
          >{label(stage)}</.link>
        </div>
        <div id="owners" class="crm-list panel" phx-update="stream">
          <div id="owners-empty" class="empty">{t("No owners at this stage.")}</div>
          <div :for={{dom_id, c} <- @streams.owners} id={dom_id} class="crm-line">
            <div>
              <.link navigate={"/contacts/#{c.id}"}>{c.name}</.link><small>{agent(@agents, c.agent_id)}</small>
            </div>
            <span class="badge">{label(c.owner_stage)}</span>
            <div>
              {CRM.display_action(c.next_action)}<small>{if c.follow_up, do: day(c.follow_up) <> " · "}{c.last}</small>
            </div>
            <div>
              <.link :if={c.owner_stage == "secured"} navigate={"/listings/new?owner_id=#{c.id}"}>{t(
                "Create draft listing"
              )}</.link>
              <.link :if={c.owner_stage != "secured"} navigate={"/contacts/#{c.id}"}>{t(
                "Record conversation"
              )}</.link>
            </div>
          </div>
        </div>
      </div>
    </Layouts.app>
    """
  end
end
