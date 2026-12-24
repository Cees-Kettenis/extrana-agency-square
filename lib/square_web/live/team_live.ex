defmodule SquareWeb.TeamLive do
  use SquareWeb, :live_view
  alias Square.{Accounts, Dashboard, Scope}

  def mount(params, _, socket) do
    {:ok,
     socket
     |> assign(
       page_title: t("Team & roles"),
       editing: nil,
       invite: params["invite"] == "1",
       code: nil,
       error: nil,
       form: new_form()
     )
     |> refresh()}
  end

  defp new_form, do: to_form(%{"role" => "agent"}, as: :member)

  def refresh(socket) do
    team = Accounts.team(socket.assigns.current_scope)

    socket
    |> assign(replacements: for(m <- team, m.status == "active", do: {m.name, m.id}))
    |> stream(:team, team, reset: true)
  end

  def handle_event("invite", _, socket),
    do:
      {:noreply,
       assign(socket, invite: true, editing: nil, error: nil, code: nil, form: new_form())}

  def handle_event("close", _, socket),
    do: {:noreply, assign(socket, invite: false, editing: nil, code: nil, error: nil)}

  def handle_event("edit", %{"id" => id}, socket) do
    s = socket.assigns.current_scope
    m = Enum.find(Accounts.team(s), &(&1.id == Dashboard.id(id)))

    if m && editable?(m, s) do
      {:noreply,
       assign(socket,
         editing: m,
         invite: false,
         code: nil,
         error: nil,
         form: to_form(%{"role" => m.role, "name" => m.name, "email" => m.email}, as: :member)
       )}
    else
      {:noreply, put_flash(socket, :error, t("Team member unavailable."))}
    end
  end

  def handle_event("send", %{"member" => p}, socket) do
    respond(socket, Accounts.invite(socket.assigns.current_scope, p))
  end

  def handle_event("change", params, %{assigns: %{editing: %{id: id}}} = socket) do
    data = Map.put(params["member"] || %{}, "action", params["action"])
    respond(socket, Accounts.update(socket.assigns.current_scope, id, data))
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  defp respond(socket, {:error, %Ecto.Changeset{} = cs}),
    do: {:noreply, assign(socket, form: to_form(cs, as: :member))}

  defp respond(socket, {:error, message}) when is_binary(message),
    do: {:noreply, assign(socket, error: ui_text(message))}

  defp respond(socket, {:error, _}),
    do: {:noreply, assign(socket, error: t("You cannot make that change."))}

  defp respond(socket, {:ok, result}) do
    socket = socket |> assign(invite: false, editing: nil, error: nil) |> refresh()

    if result == :saved do
      {:noreply, put_flash(socket, :info, t("Access updated."))}
    else
      {:noreply, assign(socket, code: result)}
    end
  end

  defp editable?(m, s), do: m.id != s.actor_id and !(Scope.enabled?() and m.id == 1)
  defp state(%{status: "active", setup_until: date}) when not is_nil(date), do: t("Reset pending")
  defp state(%{status: "active"}), do: t("Active")
  defp state(%{status: "invited"}), do: t("Invited")
  defp state(%{status: "disabled"}), do: t("Disabled")

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} active="team">
      <div class="stack">
        <div class="page-head">
          <div>
            <h1>{t("Team & roles")}</h1>
          </div>
          <button :if={!@invite} id="invite-member" phx-click="invite" class="primary">{t(
            "Invite member"
          )}</button>
        </div>
        <nav class="actions" aria-label={t("Manage agency")}>
          <.link class="button" navigate="/coverage">{t("Leave cover")}</.link>
          <.link class="button" navigate="/transfer?tab=assign">{t("Reassign enquiries")}</.link>
          <.link class="button" navigate="/transfer">{t("Import & export")}</.link>
          <.link class="button" navigate="/agency">{t("Agency profile")}</.link>
        </nav>
        <section :if={@code} id="setup-result" class="panel stack">
          <div class="page-head">
            <h2>{t("Setup code for %{email}", email: @code.email)}</h2><button phx-click="close">{t(
              "Done"
            )}</button>
          </div>
          <p>
            {t("Share this code privately with the team member. No email was sent.")}
            {t("They can enter it here to set their password.")}
            <a href="/activate" target="_blank" rel="noopener">{SquareWeb.Endpoint.url()}/activate</a>
          </p>
          <code id="setup-code">{@code.code}</code>
          <div>
            <button
              type="button"
              id="copy-code"
              data-source="setup-code"
              phx-click={JS.dispatch("square:copy")}
            >{t("Copy setup code")}</button>
          </div>
          <small>{t("Shown once. Expires in 24 hours. Generating another code invalidates this one.")}</small>
        </section>
        <section :if={@invite} class="panel stack" id="invite-panel">
          <div class="page-head">
            <h2>{t("Invite a team member")}</h2><button phx-click="close">{t("Cancel")}</button>
          </div>
          <p :if={@error} class="error" role="alert">{@error}</p>
          <.form id="invite-form" for={@form} class="stack" phx-submit="send">
            <div class="grid">
              <.input
                field={@form[:name]}
                label={t("Full name")}
                autocomplete="off"
                minlength="2"
                maxlength="70"
                required
              />
              <.input
                field={@form[:email]}
                type="email"
                label={t("Work email")}
                autocomplete="off"
                maxlength="160"
                required
              />
              <.input
                field={@form[:role]}
                type="select"
                label={t("Role")}
                options={[{t("Agent"), "agent"}, {t("Manager"), "manager"}]}
              />
            </div>
            <p class="muted">
              {t("You'll get a one-time code to share directly. No invitation email will be sent.")}
            </p>
            <div><button id="create-code" class="primary">{t("Create setup code")}</button></div>
          </.form>
        </section>
        <section :if={@editing} id="manage-member" class="panel stack">
          <div class="page-head">
            <div>
              <h2>{t("Manage %{name}", name: @editing.name)}</h2><p class="muted">
                {@editing.email || t("Staff profile")}
              </p>
            </div><button phx-click="close">{t("Close")}</button>
          </div>
          <p :if={@error} class="error" role="alert">{@error}</p>
          <%= if @editing.status == "disabled" do %>
            <div>
              <button
                id="restore-member"
                phx-click="change"
                phx-value-action="restore"
                class="primary"
              >{if @editing.email, do: t("Reinvite member"), else: t("Restore access")}</button>
            </div>
          <% else %>
            <.form
              :if={@editing.email}
              id="member-profile"
              for={@form}
              class="stack"
              phx-submit="change"
            >
              <.input type="hidden" name="action" value="profile" />
              <div class="grid">
                <.input
                  field={@form[:name]}
                  label={t("Full name")}
                  minlength="2"
                  maxlength="70"
                  required
                />
                <.input
                  field={@form[:email]}
                  type="email"
                  label={t("Work email")}
                  maxlength="160"
                  required
                />
              </div>
              <p class="muted">
                {t(
                  "Changing the sign-in address revokes access and generates a replacement setup code."
                )}
              </p>
              <div>
                <button data-confirm={
                  t("Save this profile? An email change requires a new password.")
                }>{t("Save details")}</button>
              </div>
            </.form>
            <.form id="role-form" for={@form} class="actions team-actions" phx-submit="change">
              <.input type="hidden" name="action" value="role" />
              <.input
                field={@form[:role]}
                type="select"
                label={t("Role")}
                options={[{t("Agent"), "agent"}, {t("Manager"), "manager"}]}
              />
              <button
                class="primary"
                data-confirm={t("Apply this role and end their signed-in sessions?")}
              >{t("Save role")}</button>
            </.form>
            <div :if={@editing.email} class="stack">
              <p class="muted">
                {t(
                  "A new code immediately invalidates their password, any prior code and all signed-in sessions."
                )}
              </p>
              <div>
                <button
                  id="new-code"
                  phx-click="change"
                  phx-value-action="reset"
                  data-confirm={t("Revoke current access and issue a new code?")}
                >{t("Generate new code")}</button>
              </div>
            </div>
            <div :if={@editing.status == "active"} class="actions">
              <.link navigate={"/coverage?away=#{@editing.id}"}>{t("Arrange leave cover")}</.link>
              <.link navigate={"/transfer?tab=assign&from=#{@editing.id}"}>{t("Reassign enquiries")}</.link>
            </div>
            <hr />
            <.form id="disable-form" for={@form} class="stack" phx-submit="change">
              <.input type="hidden" name="action" value="disable" />
              <%= if @editing.status == "active" do %>
                <div>
                  <h3>{t("Deactivate access")}</h3><p class="muted">
                    {t(
                      "Transfer listings, contacts, deals, tenancies, open tasks, upcoming viewings and scheduled messages. The activity history stays intact."
                    )}
                  </p>
                </div>
                <div class="actions team-actions">
                  <.input
                    field={@form[:replacement_id]}
                    type="select"
                    label={t("Transfer work to")}
                    options={Enum.reject(@replacements, &(elem(&1, 1) == @editing.id))}
                    prompt={t("Choose a colleague")}
                    required
                  />
                  <button
                    class="danger"
                    data-confirm={t("Transfer their work and disable their access?")}
                  >{t("Transfer and deactivate")}</button>
                </div>
              <% else %>
                <div>
                  <button class="danger" data-confirm={t("Cancel this invitation?")}>{t(
                    "Cancel invitation"
                  )}</button>
                </div>
              <% end %>
            </.form>
          <% end %>
        </section>
        <section class="panel team-directory">
          <div class="team-row team-labels" aria-hidden="true">
            <span>{t("Team member")}</span><span>{t("Role")}</span><span>{t("Access")}</span><span>{t(
              "Last sign-in · MYT"
            )}</span><span></span>
          </div>
          <div id="members" phx-update="stream">
            <div :for={{id, m} <- @streams.team} id={id} class="team-row">
              <div class="member-name">
                <span class={"avatar av-#{m.id}"}>{Layouts.initials(m.name)}</span>
                <div>
                  <strong>{if m.id == @current_scope.actor_id,
                    do: t("%{name} · You", name: m.name),
                    else: m.name}</strong><small>{m.email ||
                    t("Staff profile")}</small>
                </div>
              </div>
              <span>{if m.role == "manager", do: t("Manager"), else: t("Agent")}</span>
              <span class={["badge", m.status != "active" && "neutral"]}>{state(m)}</span>
              <small class="last-login">{if m.last_login,
                do: local_date(Square.Clock.local(m.last_login), "%d %b %Y, %H:%M"),
                else: t("No password sign-in")}</small>
              <button
                :if={editable?(m, @current_scope)}
                id={"edit-member-#{m.id}"}
                phx-click="edit"
                phx-value-id={m.id}
                aria-label={t("Manage %{name}", name: m.name)}
              >{t("Manage")}</button>
            </div>
          </div>
        </section>
        <div class="grid role-notes">
          <div>
            <h3>{t("Manager")}</h3><p>
              {t(
                "Manage users and access, see agency records and history, reassign work and configure rent reminders."
              )}
            </p>
          </div>
          <div>
            <h3>{t("Agent")}</h3><p>
              {t(
                "Handle assigned enquiries, listings, contacts, viewings and rent. Team access and agency history stay with managers."
              )}
            </p>
          </div>
        </div>
      </div>
    </Layouts.app>
    """
  end
end
