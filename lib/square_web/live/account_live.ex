defmodule SquareWeb.AccountLive do
  use SquareWeb, :live_view

  def mount(_, _, socket) do
    m = Square.Accounts.member(socket.assigns.current_scope)

    {:ok,
     assign(socket,
       page_title: t("My account"),
       form: to_form(%{}, as: :staff),
       email: m.email,
       last_login: m.last_login
     )}
  end

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} active="account">
      <div class="stack account">
        <div class="page-head">
          <h1>{t("My account")}</h1>
          <.form for={%{}} id="logout" method="post" action="/logout">
            <button>{t("Sign out")}</button>
          </.form>
        </div>
        <section class="panel stack">
          <div class="row">
            <span class="avatar">{Layouts.initials(@current_scope.name)}</span>
            <div>
              <h2>{@current_scope.name}</h2><p :if={@email} class="muted">{@email}</p>
            </div>
            <span class="badge">{if Square.Scope.manager?(@current_scope),
              do: t("Manager"),
              else: t("Agent")}</span>
          </div>
          <p :if={@last_login} class="muted">
            {t("Last sign-in · %{time} · Kuala Lumpur",
              time: local_date(Square.Clock.local(@last_login), "%d %b %Y, %H:%M")
            )}
          </p>
          <div class="actions">
            <button id="install-app" hidden>{t("Install Agency Square")}</button>
            <a :if={Square.Scope.manager?(@current_scope)} href="/team" class="button">{t(
              "Manage team"
            )}</a>
          </div>
        </section>
        <section :if={@email} class="panel stack">
          <div>
            <h2>{t("Change password")}</h2><p class="muted">
              {t("Saving signs you out on all devices.")}
            </p>
          </div>
          <.form for={@form} id="change-password" class="stack" method="post" action="/password">
            <.input
              field={@form[:current_password]}
              type="password"
              label={t("Current password")}
              autocomplete="current-password"
              required
              maxlength="128"
            />
            <.input
              field={@form[:password]}
              type="password"
              label={t("New password · 12 or more characters")}
              autocomplete="new-password"
              required
              minlength="12"
              maxlength="128"
            />
            <.input
              field={@form[:password_confirmation]}
              type="password"
              label={t("Confirm new password")}
              autocomplete="new-password"
              required
              maxlength="128"
            />
            <div><button class="primary">{t("Change password")}</button></div>
          </.form>
        </section>
      </div>
    </Layouts.app>
    """
  end
end
