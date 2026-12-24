defmodule SquareWeb.LoginLive do
  use SquareWeb, :live_view
  alias Square.{Scope, Accounts}

  def mount(_, _, socket) do
    if Accounts.unconfigured?() and Application.get_env(:square, :browser_setup, false) do
      {:ok, redirect(socket, to: "/setup")}
    else
      login(socket)
    end
  end

  defp login(socket) do
    setup = socket.assigns.live_action == :activate

    {:ok,
     assign(socket,
       setup: setup,
       page_title: if(setup, do: t("Set password"), else: t("Staff sign in")),
       agency: Square.Accounts.agency_name(),
       demo: Scope.enabled?(),
       roles: Accounts.demo_roles(),
       form: to_form(%{}, as: :staff)
     )}
  end

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <div class="auth-page">
        <header class="page-head">
          <a href="/" class="auth-brand"><img src="/images/mark.svg" width="32" height="32" alt="" />Agency Square</a>
          <SquareWeb.Theme.picker />
        </header>
        <div class={["auth-box", @demo && !@setup && "with-demo"]}>
          <section class="stack">
            <div>
              <p :if={@agency != "Agency Square"} class="eyebrow">{@agency}</p>
              <h1>{if @setup, do: t("Set your password"), else: t("Staff sign in")}</h1>
              <p :if={@setup} class="muted">
                {t("Enter the one-time code from your manager. It expires after 24 hours.")}
              </p>
            </div>
            <.form
              id="staff-login"
              for={@form}
              method="post"
              action={if @setup, do: "/activate", else: "/login"}
              class="stack"
            >
              <.input
                :if={!@setup}
                field={@form[:email]}
                label={t("Work email")}
                type="email"
                autocomplete="username"
                required
                maxlength="160"
              />
              <.input
                :if={@setup}
                field={@form[:setup_code]}
                label={t("Setup code")}
                autocomplete="one-time-code"
                required
                maxlength="50"
              />
              <.input
                field={@form[:password]}
                type="password"
                label={if @setup, do: t("New password · 12 or more characters"), else: t("Password")}
                autocomplete={if @setup, do: "new-password", else: "current-password"}
                required
                minlength={if @setup, do: 12}
                maxlength="128"
              />
              <.input
                :if={@setup}
                field={@form[:password_confirmation]}
                label={t("Confirm password")}
                type="password"
                autocomplete="new-password"
                required
                maxlength="128"
              />
              <button id="submit-login" class="primary">{if @setup,
                do: t("Save password"),
                else: t("Sign in")}</button>
            </.form>
            <a :if={@setup} href="/login">{t("Back to sign in")}</a>
            <div :if={!@setup}>
              <a href="/activate">{t("Use a setup or reset code")}</a>
              <p class="muted">{t("Forgot your password? Ask your manager for a new code.")}</p>
            </div>
          </section>
          <section :if={@demo && !@setup} class="auth-demo stack">
            <div>
              <h2>{t("Test identities")}</h2>
            </div>
            <.form :for={m <- @roles} id={"demo-role-#{m.id}"} for={%{}} method="post" action="/role">
              <button name="actor_id" value={m.id} class="role-option">
                <span class={"avatar av-#{m.id}"}>{Layouts.initials(m.name)}</span>
                <span>{m.name}<small>{if m.role == "manager", do: t("Manager"), else: t("Agent")}</small></span>
              </button>
            </.form>
          </section>
        </div>
        <a class="auth-home" href="/">{t("Return to public listings")}</a>
      </div>
    </Layouts.app>
    """
  end
end
